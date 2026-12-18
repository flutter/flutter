// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert' show jsonDecode;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'text_input_utils.dart';

void main() {
  final TestWidgetsFlutterBinding binding = TestWidgetsFlutterBinding.ensureInitialized();

  group('TextSelection', () {
    test('The invalid selection is a singleton', () {
      const invalidSelection1 = TextSelection(baseOffset: -1, extentOffset: 0, isDirectional: true);
      const invalidSelection2 = TextSelection(
        baseOffset: 123,
        extentOffset: -1,
        affinity: TextAffinity.upstream,
      );
      expect(invalidSelection1, invalidSelection2);
      expect(invalidSelection1.hashCode, invalidSelection2.hashCode);
    });

    test('TextAffinity does not affect equivalence when the selection is not collapsed', () {
      const selection1 = TextSelection(baseOffset: 1, extentOffset: 2);
      const selection2 = TextSelection(
        baseOffset: 1,
        extentOffset: 2,
        affinity: TextAffinity.upstream,
      );
      expect(selection1, selection2);
      expect(selection1.hashCode, selection2.hashCode);
    });
  });

  group('TextEditingValue', () {
    group('replaced', () {
      const testText = 'From a false proposition, anything follows.';

      test('selection deletion', () {
        const selection = TextSelection(baseOffset: 5, extentOffset: 13);
        expect(
          const TextEditingValue(text: testText, selection: selection).replaced(selection, ''),
          const TextEditingValue(
            text: 'From proposition, anything follows.',
            selection: TextSelection.collapsed(offset: 5),
          ),
        );
      });

      test('reversed selection deletion', () {
        const selection = TextSelection(baseOffset: 13, extentOffset: 5);
        expect(
          const TextEditingValue(text: testText, selection: selection).replaced(selection, ''),
          const TextEditingValue(
            text: 'From proposition, anything follows.',
            selection: TextSelection.collapsed(offset: 5),
          ),
        );
      });

      test('insert', () {
        const selection = TextSelection.collapsed(offset: 5);
        expect(
          const TextEditingValue(text: testText, selection: selection).replaced(selection, 'AA'),
          const TextEditingValue(
            text: 'From AAa false proposition, anything follows.',
            // The caret moves to the end of the text inserted.
            selection: TextSelection.collapsed(offset: 7),
          ),
        );
      });

      test('replace before selection', () {
        const selection = TextSelection(baseOffset: 13, extentOffset: 5);
        expect(
          // From |a false |proposition, anything follows.
          // Replace the first whitespace with "AA".
          const TextEditingValue(
            text: testText,
            selection: selection,
          ).replaced(const TextRange(start: 4, end: 5), 'AA'),
          const TextEditingValue(
            text: 'FromAAa false proposition, anything follows.',
            selection: TextSelection(baseOffset: 14, extentOffset: 6),
          ),
        );
      });

      test('replace after selection', () {
        const selection = TextSelection(baseOffset: 13, extentOffset: 5);
        expect(
          // From |a false |proposition, anything follows.
          // replace the first "p" with "AA".
          const TextEditingValue(
            text: testText,
            selection: selection,
          ).replaced(const TextRange(start: 13, end: 14), 'AA'),
          const TextEditingValue(
            text: 'From a false AAroposition, anything follows.',
            selection: selection,
          ),
        );
      });

      test('replace inside selection - start boundary', () {
        const selection = TextSelection(baseOffset: 13, extentOffset: 5);
        expect(
          // From |a false |proposition, anything follows.
          // replace the first "a" with "AA".
          const TextEditingValue(
            text: testText,
            selection: selection,
          ).replaced(const TextRange(start: 5, end: 6), 'AA'),
          const TextEditingValue(
            text: 'From AA false proposition, anything follows.',
            selection: TextSelection(baseOffset: 14, extentOffset: 5),
          ),
        );
      });

      test('replace inside selection - end boundary', () {
        const selection = TextSelection(baseOffset: 13, extentOffset: 5);
        expect(
          // From |a false |proposition, anything follows.
          // replace the second whitespace with "AA".
          const TextEditingValue(
            text: testText,
            selection: selection,
          ).replaced(const TextRange(start: 12, end: 13), 'AA'),
          const TextEditingValue(
            text: 'From a falseAAproposition, anything follows.',
            selection: TextSelection(baseOffset: 14, extentOffset: 5),
          ),
        );
      });

      test('delete after selection', () {
        const selection = TextSelection(baseOffset: 13, extentOffset: 5);
        expect(
          // From |a false |proposition, anything follows.
          // Delete the first "p".
          const TextEditingValue(
            text: testText,
            selection: selection,
          ).replaced(const TextRange(start: 13, end: 14), ''),
          const TextEditingValue(
            text: 'From a false roposition, anything follows.',
            selection: selection,
          ),
        );
      });

      test('delete inside selection - start boundary', () {
        const selection = TextSelection(baseOffset: 13, extentOffset: 5);
        expect(
          // From |a false |proposition, anything follows.
          // Delete the first "a".
          const TextEditingValue(
            text: testText,
            selection: selection,
          ).replaced(const TextRange(start: 5, end: 6), ''),
          const TextEditingValue(
            text: 'From  false proposition, anything follows.',
            selection: TextSelection(baseOffset: 12, extentOffset: 5),
          ),
        );
      });

      test('delete inside selection - end boundary', () {
        const selection = TextSelection(baseOffset: 13, extentOffset: 5);
        expect(
          // From |a false |proposition, anything follows.
          // Delete the second whitespace.
          const TextEditingValue(
            text: testText,
            selection: selection,
          ).replaced(const TextRange(start: 12, end: 13), ''),
          const TextEditingValue(
            text: 'From a falseproposition, anything follows.',
            selection: TextSelection(baseOffset: 12, extentOffset: 5),
          ),
        );
      });
    });
  });

  group('TextInput message channels', () {
    late FakeTextChannel fakeTextChannel;

    setUp(() {
      fakeTextChannel = FakeTextChannel((MethodCall call) async {});
      TextInput.setChannel(fakeTextChannel);
    });

    tearDown(() {
      TextInputConnection.debugResetId();
      TextInput.setChannel(SystemChannels.textInput);
    });

    test('text input client handler responds to reattach with setClient', () async {
      final client = FakeTextInputClient(const TextEditingValue(text: 'test1'));
      TextInput.attach(client, client.configuration);
      fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
        MethodCall('TextInput.setClient', <dynamic>[1, client.configuration.toJson()]),
      ]);

      await fakeTextChannel.incoming!(
        const MethodCall('TextInputClient.requestExistingInputState'),
      );

      expect(fakeTextChannel.outgoingCalls.length, 3);
      fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
        // From original attach
        MethodCall('TextInput.setClient', <dynamic>[1, client.configuration.toJson()]),
        // From requestExistingInputState
        MethodCall('TextInput.setClient', <dynamic>[1, client.configuration.toJson()]),
        MethodCall('TextInput.setEditingState', client.currentTextEditingValue.toJSON()),
      ]);
    });

    test(
      'text input client handler responds to reattach with setClient (null TextEditingValue)',
      () async {
        final client = FakeTextInputClient(TextEditingValue.empty);
        TextInput.attach(client, client.configuration);
        fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
          MethodCall('TextInput.setClient', <dynamic>[1, client.configuration.toJson()]),
        ]);

        await fakeTextChannel.incoming!(
          const MethodCall('TextInputClient.requestExistingInputState'),
        );

        expect(fakeTextChannel.outgoingCalls.length, 3);
        fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
          // From original attach
          MethodCall('TextInput.setClient', <dynamic>[1, client.configuration.toJson()]),
          // From original attach
          MethodCall('TextInput.setClient', <dynamic>[1, client.configuration.toJson()]),
          // From requestExistingInputState
          const MethodCall('TextInput.setEditingState', <String, dynamic>{
            'text': '',
            'selectionBase': -1,
            'selectionExtent': -1,
            'selectionAffinity': 'TextAffinity.downstream',
            'selectionIsDirectional': false,
            'composingBase': -1,
            'composingExtent': -1,
          }),
        ]);
      },
    );

    test('Invalid TextRange fails loudly when being converted to JSON', () async {
      final record = <FlutterErrorDetails>[];
      FlutterError.onError = (FlutterErrorDetails details) {
        record.add(details);
      };

      final client = FakeTextInputClient(const TextEditingValue(text: 'test3'));
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'method': 'TextInputClient.updateEditingState',
        'args': <dynamic>[
          -1,
          <String, dynamic>{'text': '1', 'selectionBase': 2, 'selectionExtent': 3},
        ],
      });

      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );
      expect(record.length, 1);
      // Verify the error message in parts because Web formats the message
      // differently from others.
      expect(
        record[0].exception.toString(),
        matches(RegExp(r'\brange.start >= 0 && range.start <= text.length\b')),
      );
      expect(
        record[0].exception.toString(),
        matches(RegExp(r'\bRange start 2 is out of text of length 1\b')),
      );
    });

    test('FloatingCursor coordinates type-casting', () async {
      // Regression test for https://github.com/flutter/flutter/issues/109632.
      final errors = <FlutterErrorDetails>[];
      FlutterError.onError = errors.add;

      final client = FakeTextInputClient(const TextEditingValue(text: 'test3'));
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'method': 'TextInputClient.updateFloatingCursor',
        'args': <dynamic>[
          -1,
          'FloatingCursorDragState.update',
          <String, dynamic>{'X': 2, 'Y': 3},
        ],
      });

      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(errors, isEmpty);
    });
  });

  group('TextInputConfiguration', () {
    late TextInputConfiguration fakeTextInputConfiguration;
    late TextInputConfiguration fakeTextInputConfiguration2;

    setUp(() {
      // If you create two objects with `const` with the same values, the second object will be equal to the first one by reference.
      // This means that even without overriding the `equals` method, the test will pass.
      // ignore: prefer_const_constructors
      fakeTextInputConfiguration = TextInputConfiguration(
        viewId: 1,
        actionLabel: 'label1',
        smartDashesType: SmartDashesType.enabled,
        smartQuotesType: SmartQuotesType.enabled,
        // ignore: prefer_const_literals_to_create_immutables
        allowedMimeTypes: <String>['text/plain', 'application/pdf'],
      );
      fakeTextInputConfiguration2 = fakeTextInputConfiguration.copyWith();
    });

    tearDown(() {
      TextInputConnection.debugResetId();
    });

    test('equality operator works correctly', () {
      expect(fakeTextInputConfiguration, equals(fakeTextInputConfiguration2));
      expect(fakeTextInputConfiguration.viewId, equals(fakeTextInputConfiguration2.viewId));
      expect(fakeTextInputConfiguration.inputType, equals(fakeTextInputConfiguration2.inputType));
      expect(
        fakeTextInputConfiguration.inputAction,
        equals(fakeTextInputConfiguration2.inputAction),
      );
      expect(
        fakeTextInputConfiguration.autocorrect,
        equals(fakeTextInputConfiguration2.autocorrect),
      );
      expect(
        fakeTextInputConfiguration.enableSuggestions,
        equals(fakeTextInputConfiguration2.enableSuggestions),
      );
      expect(
        fakeTextInputConfiguration.obscureText,
        equals(fakeTextInputConfiguration2.obscureText),
      );
      expect(fakeTextInputConfiguration.readOnly, equals(fakeTextInputConfiguration2.readOnly));
      expect(
        fakeTextInputConfiguration.smartDashesType,
        equals(fakeTextInputConfiguration2.smartDashesType),
      );
      expect(
        fakeTextInputConfiguration.smartQuotesType,
        equals(fakeTextInputConfiguration2.smartQuotesType),
      );
      expect(
        fakeTextInputConfiguration.enableInteractiveSelection,
        equals(fakeTextInputConfiguration2.enableInteractiveSelection),
      );
      expect(
        fakeTextInputConfiguration.actionLabel,
        equals(fakeTextInputConfiguration2.actionLabel),
      );
      expect(
        fakeTextInputConfiguration.keyboardAppearance,
        equals(fakeTextInputConfiguration2.keyboardAppearance),
      );
      expect(
        fakeTextInputConfiguration.textCapitalization,
        equals(fakeTextInputConfiguration2.textCapitalization),
      );
      expect(
        fakeTextInputConfiguration.autofillConfiguration,
        equals(fakeTextInputConfiguration2.autofillConfiguration),
      );
      expect(
        fakeTextInputConfiguration.enableIMEPersonalizedLearning,
        equals(fakeTextInputConfiguration2.enableIMEPersonalizedLearning),
      );
      expect(
        fakeTextInputConfiguration.allowedMimeTypes,
        equals(fakeTextInputConfiguration2.allowedMimeTypes),
      );
      expect(
        fakeTextInputConfiguration.enableDeltaModel,
        equals(fakeTextInputConfiguration2.enableDeltaModel),
      );
      expect(
        fakeTextInputConfiguration.enableInlinePrediction,
        equals(fakeTextInputConfiguration2.enableInlinePrediction),
      );
    });

    test('copyWith method works correctly', () {
      fakeTextInputConfiguration2 = fakeTextInputConfiguration.copyWith();

      expect(fakeTextInputConfiguration, equals(fakeTextInputConfiguration2));
      expect(fakeTextInputConfiguration.viewId, equals(fakeTextInputConfiguration2.viewId));
      expect(fakeTextInputConfiguration.inputType, equals(fakeTextInputConfiguration2.inputType));
      expect(
        fakeTextInputConfiguration.inputAction,
        equals(fakeTextInputConfiguration2.inputAction),
      );
      expect(
        fakeTextInputConfiguration.autocorrect,
        equals(fakeTextInputConfiguration2.autocorrect),
      );
      expect(
        fakeTextInputConfiguration.enableSuggestions,
        equals(fakeTextInputConfiguration2.enableSuggestions),
      );
      expect(
        fakeTextInputConfiguration.obscureText,
        equals(fakeTextInputConfiguration2.obscureText),
      );
      expect(fakeTextInputConfiguration.readOnly, equals(fakeTextInputConfiguration2.readOnly));
      expect(
        fakeTextInputConfiguration.smartDashesType,
        equals(fakeTextInputConfiguration2.smartDashesType),
      );
      expect(
        fakeTextInputConfiguration.smartQuotesType,
        equals(fakeTextInputConfiguration2.smartQuotesType),
      );
      expect(
        fakeTextInputConfiguration.enableInteractiveSelection,
        equals(fakeTextInputConfiguration2.enableInteractiveSelection),
      );
      expect(
        fakeTextInputConfiguration.actionLabel,
        equals(fakeTextInputConfiguration2.actionLabel),
      );
      expect(
        fakeTextInputConfiguration.keyboardAppearance,
        equals(fakeTextInputConfiguration2.keyboardAppearance),
      );
      expect(
        fakeTextInputConfiguration.textCapitalization,
        equals(fakeTextInputConfiguration2.textCapitalization),
      );
      expect(
        fakeTextInputConfiguration.autofillConfiguration,
        equals(fakeTextInputConfiguration2.autofillConfiguration),
      );
      expect(
        fakeTextInputConfiguration.enableIMEPersonalizedLearning,
        equals(fakeTextInputConfiguration2.enableIMEPersonalizedLearning),
      );
      expect(
        fakeTextInputConfiguration.allowedMimeTypes,
        equals(fakeTextInputConfiguration2.allowedMimeTypes),
      );
      expect(
        fakeTextInputConfiguration.enableDeltaModel,
        equals(fakeTextInputConfiguration2.enableDeltaModel),
      );
      expect(
        fakeTextInputConfiguration.enableInlinePrediction,
        equals(fakeTextInputConfiguration2.enableInlinePrediction),
      );
    });

    test('hashCode works correctly', () {
      expect(fakeTextInputConfiguration.hashCode, equals(fakeTextInputConfiguration2.hashCode));

      expect(
        fakeTextInputConfiguration.viewId.hashCode,
        equals(fakeTextInputConfiguration2.viewId.hashCode),
      );
      expect(
        fakeTextInputConfiguration.inputType.hashCode,
        equals(fakeTextInputConfiguration2.inputType.hashCode),
      );
      expect(
        fakeTextInputConfiguration.inputAction.hashCode,
        equals(fakeTextInputConfiguration2.inputAction.hashCode),
      );
      expect(
        fakeTextInputConfiguration.autocorrect.hashCode,
        equals(fakeTextInputConfiguration2.autocorrect.hashCode),
      );
      expect(
        fakeTextInputConfiguration.enableSuggestions.hashCode,
        equals(fakeTextInputConfiguration2.enableSuggestions.hashCode),
      );
      expect(
        fakeTextInputConfiguration.obscureText.hashCode,
        equals(fakeTextInputConfiguration2.obscureText.hashCode),
      );
      expect(
        fakeTextInputConfiguration.readOnly.hashCode,
        equals(fakeTextInputConfiguration2.readOnly.hashCode),
      );
      expect(
        fakeTextInputConfiguration.smartDashesType.hashCode,
        equals(fakeTextInputConfiguration2.smartDashesType.hashCode),
      );
      expect(
        fakeTextInputConfiguration.smartQuotesType.hashCode,
        equals(fakeTextInputConfiguration2.smartQuotesType.hashCode),
      );
      expect(
        fakeTextInputConfiguration.enableInteractiveSelection.hashCode,
        equals(fakeTextInputConfiguration2.enableInteractiveSelection.hashCode),
      );
      expect(
        fakeTextInputConfiguration.actionLabel.hashCode,
        equals(fakeTextInputConfiguration2.actionLabel.hashCode),
      );
      expect(
        fakeTextInputConfiguration.keyboardAppearance.hashCode,
        equals(fakeTextInputConfiguration2.keyboardAppearance.hashCode),
      );
      expect(
        fakeTextInputConfiguration.textCapitalization.hashCode,
        equals(fakeTextInputConfiguration2.textCapitalization.hashCode),
      );
      expect(
        fakeTextInputConfiguration.autofillConfiguration.hashCode,
        equals(fakeTextInputConfiguration2.autofillConfiguration.hashCode),
      );
      expect(
        fakeTextInputConfiguration.enableIMEPersonalizedLearning.hashCode,
        equals(fakeTextInputConfiguration2.enableIMEPersonalizedLearning.hashCode),
      );
      expect(
        Object.hashAll(fakeTextInputConfiguration.allowedMimeTypes),
        equals(Object.hashAll(fakeTextInputConfiguration2.allowedMimeTypes)),
      );
      expect(
        fakeTextInputConfiguration.enableDeltaModel.hashCode,
        equals(fakeTextInputConfiguration2.enableDeltaModel.hashCode),
      );
      expect(
        fakeTextInputConfiguration.enableInlinePrediction.hashCode,
        equals(fakeTextInputConfiguration2.enableInlinePrediction.hashCode),
      );
    });

    test('sets expected defaults', () {
      const configuration = TextInputConfiguration();
      expect(configuration.inputType, TextInputType.text);
      expect(configuration.readOnly, false);
      expect(configuration.obscureText, false);
      expect(configuration.enableDeltaModel, false);
      expect(configuration.autocorrect, true);
      expect(configuration.actionLabel, null);
      expect(configuration.textCapitalization, TextCapitalization.none);
      expect(configuration.keyboardAppearance, Brightness.light);
      expect(configuration.enableInlinePrediction, null);
    });

    test('text serializes to JSON', () async {
      const configuration = TextInputConfiguration(
        readOnly: true,
        obscureText: true,
        autocorrect: false,
        actionLabel: 'xyzzy',
      );
      final Map<String, dynamic> json = configuration.toJson();
      expect(json['inputType'], <String, dynamic>{
        'name': 'TextInputType.text',
        'signed': null,
        'decimal': null,
        'password': null,
      });
      expect(json['readOnly'], true);
      expect(json['obscureText'], true);
      expect(json['autocorrect'], false);
      expect(json['actionLabel'], 'xyzzy');
      expect(json['enableInlinePrediction'], null);
    });

    test('enableInlinePrediction serializes to JSON', () {
      const configuration = TextInputConfiguration(enableInlinePrediction: true);
      final Map<String, dynamic> json = configuration.toJson();
      expect(json['enableInlinePrediction'], true);

      const configuration2 = TextInputConfiguration(enableInlinePrediction: false);
      final Map<String, dynamic> json2 = configuration2.toJson();
      expect(json2['enableInlinePrediction'], false);

      const configuration3 = TextInputConfiguration();
      final Map<String, dynamic> json3 = configuration3.toJson();
      expect(json3['enableInlinePrediction'], null);
    });

    test('number serializes to JSON', () async {
      const configuration = TextInputConfiguration(
        inputType: TextInputType.numberWithOptions(decimal: true),
        obscureText: true,
        autocorrect: false,
        actionLabel: 'xyzzy',
      );
      final Map<String, dynamic> json = configuration.toJson();
      expect(json['inputType'], <String, dynamic>{
        'name': 'TextInputType.number',
        'signed': false,
        'decimal': true,
        'password': false,
      });
      expect(json['readOnly'], false);
      expect(json['obscureText'], true);
      expect(json['autocorrect'], false);
      expect(json['actionLabel'], 'xyzzy');
    });

    test('numeric password serializes to JSON', () {
      const configuration = TextInputConfiguration(
        inputType: TextInputType.numberWithOptions(password: true),
      );
      final Map<String, dynamic> json = configuration.toJson();
      expect(json['inputType'], <String, dynamic>{
        'name': 'TextInputType.number',
        'signed': false,
        'decimal': false,
        'password': true,
      });
    });

    test('basic structure', () async {
      const TextInputType text = TextInputType.text;
      const TextInputType number = TextInputType.number;
      const TextInputType number2 = TextInputType.number;
      const signed = TextInputType.numberWithOptions(signed: true);
      const signed2 = TextInputType.numberWithOptions(signed: true);
      const decimal = TextInputType.numberWithOptions(decimal: true);
      const signedDecimal = TextInputType.numberWithOptions(signed: true, decimal: true);
      const password = TextInputType.numberWithOptions(password: true);
      const password2 = TextInputType.numberWithOptions(password: true);
      const signedDecimalPassword = TextInputType.numberWithOptions(
        signed: true,
        decimal: true,
        password: true,
      );

      expect(
        text.toString(),
        'TextInputType(name: TextInputType.text, signed: null, decimal: null, password: null)',
      );
      expect(
        number.toString(),
        'TextInputType(name: TextInputType.number, signed: false, decimal: false, password: false)',
      );
      expect(
        signed.toString(),
        'TextInputType(name: TextInputType.number, signed: true, decimal: false, password: false)',
      );
      expect(
        decimal.toString(),
        'TextInputType(name: TextInputType.number, signed: false, decimal: true, password: false)',
      );
      expect(
        signedDecimal.toString(),
        'TextInputType(name: TextInputType.number, signed: true, decimal: true, password: false)',
      );
      expect(
        password.toString(),
        'TextInputType(name: TextInputType.number, signed: false, decimal: false, password: true)',
      );
      expect(
        signedDecimalPassword.toString(),
        'TextInputType(name: TextInputType.number, signed: true, decimal: true, password: true)',
      );
      expect(
        TextInputType.multiline.toString(),
        'TextInputType(name: TextInputType.multiline, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.phone.toString(),
        'TextInputType(name: TextInputType.phone, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.datetime.toString(),
        'TextInputType(name: TextInputType.datetime, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.emailAddress.toString(),
        'TextInputType(name: TextInputType.emailAddress, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.url.toString(),
        'TextInputType(name: TextInputType.url, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.visiblePassword.toString(),
        'TextInputType(name: TextInputType.visiblePassword, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.name.toString(),
        'TextInputType(name: TextInputType.name, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.streetAddress.toString(),
        'TextInputType(name: TextInputType.address, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.none.toString(),
        'TextInputType(name: TextInputType.none, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.webSearch.toString(),
        'TextInputType(name: TextInputType.webSearch, signed: null, decimal: null, password: null)',
      );
      expect(
        TextInputType.twitter.toString(),
        'TextInputType(name: TextInputType.twitter, signed: null, decimal: null, password: null)',
      );

      expect(text == number, false);
      expect(number == number2, true);
      expect(number == signed, false);
      expect(number == password, false);
      expect(signed == signed2, true);
      expect(signed == decimal, false);
      expect(signed == signedDecimal, false);
      expect(decimal == signedDecimal, false);
      expect(password == password2, true);
      expect(password == signedDecimalPassword, false);
      expect(signedDecimal == signedDecimalPassword, false);

      expect(text.hashCode == number.hashCode, false);
      expect(number.hashCode == number2.hashCode, true);
      expect(number.hashCode == signed.hashCode, false);
      expect(number.hashCode == password.hashCode, false);
      expect(signed.hashCode == signed2.hashCode, true);
      expect(signed.hashCode == decimal.hashCode, false);
      expect(signed.hashCode == signedDecimal.hashCode, false);
      expect(decimal.hashCode == signedDecimal.hashCode, false);
      expect(password.hashCode == password2.hashCode, true);
      expect(password.hashCode == signedDecimalPassword.hashCode, false);
      expect(signedDecimal.hashCode == signedDecimalPassword.hashCode, false);

      expect(TextInputType.text.index, 0);
      expect(TextInputType.multiline.index, 1);
      expect(TextInputType.number.index, 2);
      expect(TextInputType.phone.index, 3);
      expect(TextInputType.datetime.index, 4);
      expect(TextInputType.emailAddress.index, 5);
      expect(TextInputType.url.index, 6);
      expect(TextInputType.visiblePassword.index, 7);
      expect(TextInputType.name.index, 8);
      expect(TextInputType.streetAddress.index, 9);
      expect(TextInputType.none.index, 10);
      expect(TextInputType.webSearch.index, 11);
      expect(TextInputType.twitter.index, 12);

      expect(
        TextEditingValue.empty.toString(),
        'TextEditingValue(text: \u2524\u251C, selection: ${const TextSelection.collapsed(offset: -1)}, composing: ${TextRange.empty})',
      );
      expect(
        const TextEditingValue(text: 'Sample Text').toString(),
        'TextEditingValue(text: \u2524Sample Text\u251C, selection: ${const TextSelection.collapsed(offset: -1)}, composing: ${TextRange.empty})',
      );
    });

    test('TextInputClient onConnectionClosed method is called', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(const TextEditingValue(text: 'test3'));
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.latestMethodCall, isEmpty);

      // Send onConnectionClosed message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[1],
        'method': 'TextInputClient.onConnectionClosed',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'connectionClosed');
    });

    test('TextInputClient onFocusReceived method is called', () async {
      final client = FakeTextInputClient(const TextEditingValue(text: 'test3'));
      const configuration = TextInputConfiguration();
      final TextInputConnection connection = TextInput.attach(client, configuration);

      expect(connection.attached, isTrue);
      expect(client.latestMethodCall, isEmpty);

      connection.connectionClosedReceived();

      expect(connection.attached, isFalse);
      expect(client.latestMethodCall, isEmpty);

      // Send refocu message to re-establish the connection.
      final ByteData? messageBytes2 = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[1],
        'method': 'TextInputClient.onFocusReceived',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes2,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'onFocusReceived');
    });

    test('TextInputClient onFocusReceived method is called even if already connected', () async {
      final client = FakeTextInputClient(const TextEditingValue(text: 'test3'));
      const configuration = TextInputConfiguration();
      final TextInputConnection connection = TextInput.attach(client, configuration);

      expect(connection.attached, isTrue);
      expect(client.latestMethodCall, isEmpty);

      // Send onFocusReceived message to re-establish the connection.
      final ByteData? messageBytes2 = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[1],
        'method': 'TextInputClient.onFocusReceived',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes2,
        (ByteData? _) {},
      );

      expect(connection.attached, isTrue);
      expect(client.latestMethodCall, 'onFocusReceived');
    });

    test('TextInputClient insertContent method is called', () async {
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.latestMethodCall, isEmpty);

      // Send commitContent message with fake GIF data.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[
          1,
          'TextInputAction.commitContent',
          jsonDecode(
            '{"mimeType": "image/gif", "data": [0,1,0,1,0,1,0,0,0], "uri": "content://com.google.android.inputmethod.latin.fileprovider/test.gif"}',
          ),
        ],
        'method': 'TextInputClient.performAction',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'commitContent');
    });

    test('TextInputClient performSelectors method is called', () async {
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.performedSelectors, isEmpty);
      expect(client.latestMethodCall, isEmpty);

      // Send performSelectors message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[
          1,
          <dynamic>['selector1', 'selector2'],
        ],
        'method': 'TextInputClient.performSelectors',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'performSelector');
      expect(client.performedSelectors, <String>['selector1', 'selector2']);
    });

    test('TextInputClient performPrivateCommand method is called', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.latestMethodCall, isEmpty);

      // Send performPrivateCommand message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[
          1,
          jsonDecode('{"action": "actionCommand", "data": {"input_context" : "abcdefg"}}'),
        ],
        'method': 'TextInputClient.performPrivateCommand',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'performPrivateCommand');
    });

    test('TextInputClient performPrivateCommand method is called with float', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.latestMethodCall, isEmpty);

      // Send performPrivateCommand message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[
          1,
          jsonDecode('{"action": "actionCommand", "data": {"input_context" : 0.5}}'),
        ],
        'method': 'TextInputClient.performPrivateCommand',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'performPrivateCommand');
    });

    test(
      'TextInputClient performPrivateCommand method is called with CharSequence array',
      () async {
        // Assemble a TextInputConnection so we can verify its change in state.
        final client = FakeTextInputClient(TextEditingValue.empty);
        const configuration = TextInputConfiguration();
        TextInput.attach(client, configuration);

        expect(client.latestMethodCall, isEmpty);

        // Send performPrivateCommand message.
        final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
          'args': <dynamic>[
            1,
            jsonDecode('{"action": "actionCommand", "data": {"input_context" : ["abc", "efg"]}}'),
          ],
          'method': 'TextInputClient.performPrivateCommand',
        });
        await binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/textinput',
          messageBytes,
          (ByteData? _) {},
        );

        expect(client.latestMethodCall, 'performPrivateCommand');
      },
    );

    test('TextInputClient performPrivateCommand method is called with CharSequence', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.latestMethodCall, isEmpty);

      // Send performPrivateCommand message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[
          1,
          jsonDecode('{"action": "actionCommand", "data": {"input_context" : "abc"}}'),
        ],
        'method': 'TextInputClient.performPrivateCommand',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'performPrivateCommand');
    });

    test('TextInputClient performPrivateCommand method is called with float array', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.latestMethodCall, isEmpty);

      // Send performPrivateCommand message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[
          1,
          jsonDecode('{"action": "actionCommand", "data": {"input_context" : [0.5, 0.8]}}'),
        ],
        'method': 'TextInputClient.performPrivateCommand',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'performPrivateCommand');
    });

    test('TextInputClient performPrivateCommand method is called with no data at all', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.latestMethodCall, isEmpty);

      // Send performPrivateCommand message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[
          1,
          jsonDecode('{"action": "actionCommand"}'), // No `data` parameter.
        ],
        'method': 'TextInputClient.performPrivateCommand',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'performPrivateCommand');
      expect(client.latestPrivateCommandData, <String, dynamic>{});
    });

    test('TextInputClient showAutocorrectionPromptRect method is called', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.latestMethodCall, isEmpty);

      // Send onConnectionClosed message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[1, 0, 1],
        'method': 'TextInputClient.showAutocorrectionPromptRect',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'showAutocorrectionPromptRect');
    });

    test('TextInputClient showToolbar method is called', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      expect(client.latestMethodCall, isEmpty);

      // Send showToolbar message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[1, 0, 1],
        'method': 'TextInputClient.showToolbar',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(client.latestMethodCall, 'showToolbar');
    });
  });

  group('Scribble interactions', () {
    tearDown(() {
      TextInputConnection.debugResetId();
    });

    test('TextInputClient scribbleInteractionBegan and scribbleInteractionFinished', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      final TextInputConnection connection = TextInput.attach(client, configuration);

      expect(connection.scribbleInProgress, false);

      // Send scribbleInteractionBegan message.
      ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[1, 0, 1],
        'method': 'TextInputClient.scribbleInteractionBegan',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(connection.scribbleInProgress, true);

      // Send scribbleInteractionFinished message.
      messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[1, 0, 1],
        'method': 'TextInputClient.scribbleInteractionFinished',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      expect(connection.scribbleInProgress, false);
    });

    test('TextInputClient focusElement', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      final targetElement = FakeScribbleElement(elementIdentifier: 'target');
      TextInput.registerScribbleElement(targetElement.elementIdentifier, targetElement);
      final otherElement = FakeScribbleElement(elementIdentifier: 'other');
      TextInput.registerScribbleElement(otherElement.elementIdentifier, otherElement);

      expect(targetElement.latestMethodCall, isEmpty);
      expect(otherElement.latestMethodCall, isEmpty);

      // Send focusElement message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[targetElement.elementIdentifier, 0.0, 0.0],
        'method': 'TextInputClient.focusElement',
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? _) {},
      );

      TextInput.unregisterScribbleElement(targetElement.elementIdentifier);
      TextInput.unregisterScribbleElement(otherElement.elementIdentifier);

      expect(targetElement.latestMethodCall, 'onScribbleFocus');
      expect(otherElement.latestMethodCall, isEmpty);
    });

    test('TextInputClient requestElementsInRect', () async {
      // Assemble a TextInputConnection so we can verify its change in state.
      final client = FakeTextInputClient(TextEditingValue.empty);
      const configuration = TextInputConfiguration();
      TextInput.attach(client, configuration);

      final targetElements = <FakeScribbleElement>[
        FakeScribbleElement(
          elementIdentifier: 'target1',
          bounds: const Rect.fromLTWH(0.0, 0.0, 100.0, 100.0),
        ),
        FakeScribbleElement(
          elementIdentifier: 'target2',
          bounds: const Rect.fromLTWH(0.0, 100.0, 100.0, 100.0),
        ),
      ];
      final otherElements = <FakeScribbleElement>[
        FakeScribbleElement(
          elementIdentifier: 'other1',
          bounds: const Rect.fromLTWH(100.0, 0.0, 100.0, 100.0),
        ),
        FakeScribbleElement(
          elementIdentifier: 'other2',
          bounds: const Rect.fromLTWH(100.0, 100.0, 100.0, 100.0),
        ),
      ];

      void registerElements(FakeScribbleElement element) =>
          TextInput.registerScribbleElement(element.elementIdentifier, element);
      void unregisterElements(FakeScribbleElement element) =>
          TextInput.unregisterScribbleElement(element.elementIdentifier);

      <FakeScribbleElement>[...targetElements, ...otherElements].forEach(registerElements);

      // Send requestElementsInRect message.
      final ByteData? messageBytes = const JSONMessageCodec().encodeMessage(<String, dynamic>{
        'args': <dynamic>[0.0, 50.0, 50.0, 100.0],
        'method': 'TextInputClient.requestElementsInRect',
      });
      ByteData? responseBytes;
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/textinput',
        messageBytes,
        (ByteData? response) {
          responseBytes = response;
        },
      );

      <FakeScribbleElement>[...targetElements, ...otherElements].forEach(unregisterElements);

      final List<List<dynamic>> responses = (const JSONMessageCodec().decodeMessage(
        responseBytes,
      ) as List<dynamic>).cast<List<dynamic>>();
      expect(responses.first.length, 2);
      expect(
        responses.first.first,
        containsAllInOrder(<dynamic>[
          targetElements.first.elementIdentifier,
          0.0,
          0.0,
          100.0,
          100.0,
        ]),
      );
      expect(
        responses.first.last,
        containsAllInOrder(<dynamic>[
          targetElements.last.elementIdentifier,
          0.0,
          100.0,
          100.0,
          100.0,
        ]),
      );
    });
  });

  test('TextEditingValue.isComposingRangeValid', () async {
    // The composing range is empty.
    expect(TextEditingValue.empty.isComposingRangeValid, isFalse);

    expect(
      const TextEditingValue(
        text: 'test',
        composing: TextRange(start: 1, end: 0),
      ).isComposingRangeValid,
      isFalse,
    );

    // The composing range is out of range for the text.
    expect(
      const TextEditingValue(
        text: 'test',
        composing: TextRange(start: 1, end: 5),
      ).isComposingRangeValid,
      isFalse,
    );

    // The composing range is out of range for the text.
    expect(
      const TextEditingValue(
        text: 'test',
        composing: TextRange(start: -1, end: 4),
      ).isComposingRangeValid,
      isFalse,
    );

    expect(
      const TextEditingValue(
        text: 'test',
        composing: TextRange(start: 1, end: 4),
      ).isComposingRangeValid,
      isTrue,
    );
  });

  group('TextInputControl', () {
    late FakeTextChannel fakeTextChannel;

    setUp(() {
      fakeTextChannel = FakeTextChannel((MethodCall call) async {});
      TextInput.setChannel(fakeTextChannel);
    });

    tearDown(() {
      TextInput.restorePlatformInputControl();
      TextInputConnection.debugResetId();
      TextInput.setChannel(SystemChannels.textInput);
    });

    test('gets attached and detached', () {
      final control = FakeTextInputControl();
      TextInput.setInputControl(control);

      final client = FakeTextInputClient(TextEditingValue.empty);
      final TextInputConnection connection = TextInput.attach(
        client,
        const TextInputConfiguration(),
      );

      final expectedMethodCalls = <String>['attach'];
      expect(control.methodCalls, expectedMethodCalls);

      connection.close();
      expectedMethodCalls.add('detach');
      expect(control.methodCalls, expectedMethodCalls);
    });

    test('receives text input state changes', () {
      final control = FakeTextInputControl();
      TextInput.setInputControl(control);

      final client = FakeTextInputClient(TextEditingValue.empty);
      final TextInputConnection connection = TextInput.attach(
        client,
        const TextInputConfiguration(),
      );
      control.methodCalls.clear();

      final expectedMethodCalls = <String>[];

      connection.updateConfig(const TextInputConfiguration());
      expectedMethodCalls.add('updateConfig');
      expect(control.methodCalls, expectedMethodCalls);

      connection.setEditingState(TextEditingValue.empty);
      expectedMethodCalls.add('setEditingState');
      expect(control.methodCalls, expectedMethodCalls);

      connection.close();
      expectedMethodCalls.add('detach');
      expect(control.methodCalls, expectedMethodCalls);
    });

    test('does not interfere with platform text input', () {
      final control = FakeTextInputControl();
      TextInput.setInputControl(control);

      final client = FakeTextInputClient(TextEditingValue.empty);
      TextInput.attach(client, const TextInputConfiguration());

      fakeTextChannel.outgoingCalls.clear();

      fakeTextChannel.incoming!(
        MethodCall('TextInputClient.updateEditingState', <dynamic>[
          1,
          TextEditingValue.empty.toJSON(),
        ]),
      );

      expect(client.latestMethodCall, 'updateEditingValue');
      expect(control.methodCalls, <String>['attach', 'setEditingState']);
      expect(fakeTextChannel.outgoingCalls, isEmpty);
    });

    test('both input controls receive requests', () async {
      final control = FakeTextInputControl();
      TextInput.setInputControl(control);

      const textConfig = TextInputConfiguration();
      const numberConfig = TextInputConfiguration(inputType: TextInputType.number);
      const multilineConfig = TextInputConfiguration(inputType: TextInputType.multiline);
      const noneConfig = TextInputConfiguration(inputType: TextInputType.none);

      // Test for https://github.com/flutter/flutter/issues/125875.
      // When there's a custom text input control installed on Web, the platform text
      // input control receives TextInputType.none and isMultiline flag.
      // isMultiline flag is set to true when the input type is multiline.
      // isMultiline flag is set to false when the input type is not multiline.
      final Map<String, dynamic> noneIsMultilineFalseJson = noneConfig.toJson();
      final noneInputType = noneIsMultilineFalseJson['inputType'] as Map<String, dynamic>;
      if (kIsWeb) {
        noneInputType['isMultiline'] = false;
      }
      final Map<String, dynamic> noneIsMultilineTrueJson = noneConfig.toJson();
      final noneInputType1 = noneIsMultilineTrueJson['inputType'] as Map<String, dynamic>;
      if (kIsWeb) {
        noneInputType1['isMultiline'] = true;
      }

      final client = FakeTextInputClient(TextEditingValue.empty);
      final TextInputConnection connection = TextInput.attach(client, textConfig);

      final expectedMethodCalls = <String>['attach'];
      expect(control.methodCalls, expectedMethodCalls);
      expect(control.inputType, TextInputType.text);
      fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
        // When there's a custom text input control installed, the platform text
        // input control receives TextInputType.none with isMultiline flag
        MethodCall('TextInput.setClient', <dynamic>[1, noneIsMultilineFalseJson]),
      ]);

      connection.show();
      expectedMethodCalls.add('show');
      expect(control.methodCalls, expectedMethodCalls);
      expect(fakeTextChannel.outgoingCalls.length, 2);
      expect(fakeTextChannel.outgoingCalls.last.method, 'TextInput.show');

      connection.updateConfig(numberConfig);
      expectedMethodCalls.add('updateConfig');
      expect(control.methodCalls, expectedMethodCalls);
      expect(control.inputType, TextInputType.number);
      expect(fakeTextChannel.outgoingCalls.length, 3);
      fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
        // When there's a custom text input control installed, the platform text
        // input control receives TextInputType.none with isMultiline flag
        MethodCall('TextInput.setClient', <dynamic>[1, noneIsMultilineFalseJson]),
        const MethodCall('TextInput.show'),
        MethodCall('TextInput.updateConfig', noneIsMultilineFalseJson),
      ]);

      connection.updateConfig(multilineConfig);
      expectedMethodCalls.add('updateConfig');
      expect(control.methodCalls, expectedMethodCalls);
      expect(control.inputType, TextInputType.multiline);
      expect(fakeTextChannel.outgoingCalls.length, 4);

      fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
        // When there's a custom text input control installed, the platform text
        // input control receives TextInputType.none with isMultiline flag
        MethodCall('TextInput.setClient', <dynamic>[1, noneIsMultilineFalseJson]),
        const MethodCall('TextInput.show'),
        MethodCall('TextInput.updateConfig', noneIsMultilineFalseJson),
        MethodCall('TextInput.updateConfig', noneIsMultilineTrueJson),
      ]);

      connection.setComposingRect(Rect.zero);
      expectedMethodCalls.add('setComposingRect');
      expect(control.methodCalls, expectedMethodCalls);
      expect(fakeTextChannel.outgoingCalls.length, 5);
      expect(fakeTextChannel.outgoingCalls.last.method, 'TextInput.setMarkedTextRect');

      connection.setCaretRect(Rect.zero);
      expectedMethodCalls.add('setCaretRect');
      expect(control.methodCalls, expectedMethodCalls);
      expect(fakeTextChannel.outgoingCalls.length, 6);
      expect(fakeTextChannel.outgoingCalls.last.method, 'TextInput.setCaretRect');

      connection.setEditableSizeAndTransform(Size.zero, Matrix4.identity());
      expectedMethodCalls.add('setEditableSizeAndTransform');
      expect(control.methodCalls, expectedMethodCalls);
      expect(fakeTextChannel.outgoingCalls.length, 7);
      expect(fakeTextChannel.outgoingCalls.last.method, 'TextInput.setEditableSizeAndTransform');

      connection.setSelectionRects(const <SelectionRect>[
        SelectionRect(position: 1, bounds: Rect.fromLTWH(2, 3, 4, 5), direction: TextDirection.rtl),
      ]);
      expectedMethodCalls.add('setSelectionRects');
      expect(control.methodCalls, expectedMethodCalls);
      expect(fakeTextChannel.outgoingCalls.length, 8);
      expect(fakeTextChannel.outgoingCalls.last.arguments, const TypeMatcher<List<List<num>>>());
      final sentList = fakeTextChannel.outgoingCalls.last.arguments as List<List<num>>;
      expect(sentList.length, 1);
      expect(sentList[0].length, 6);
      expect(sentList[0][0], 2); // left
      expect(sentList[0][1], 3); // top
      expect(sentList[0][2], 4); // width
      expect(sentList[0][3], 5); // height
      expect(sentList[0][4], 1); // position
      expect(sentList[0][5], TextDirection.rtl.index); // direction
      expect(fakeTextChannel.outgoingCalls.last.method, 'TextInput.setSelectionRects');

      connection.updateStyle(
        const TextInputStyle(textDirection: TextDirection.ltr, textAlign: TextAlign.left),
      );
      expectedMethodCalls.add('updateStyle');
      expect(control.methodCalls, expectedMethodCalls);
      expect(fakeTextChannel.outgoingCalls.length, 9);
      expect(fakeTextChannel.outgoingCalls.last.method, 'TextInput.setStyle');

      connection.close();
      expectedMethodCalls.add('detach');
      expect(control.methodCalls, expectedMethodCalls);
      expect(fakeTextChannel.outgoingCalls.length, 10);
      expect(fakeTextChannel.outgoingCalls.last.method, 'TextInput.clearClient');

      expectedMethodCalls.add('hide');
      final TestWidgetsFlutterBinding binding = TestWidgetsFlutterBinding.ensureInitialized();
      await binding.runAsync(() async {});
      await expectLater(control.methodCalls, expectedMethodCalls);
      expect(fakeTextChannel.outgoingCalls.length, 11);
      expect(fakeTextChannel.outgoingCalls.last.method, 'TextInput.hide');
    });

    test('the platform input control receives isMultiline true on attach', () async {
      final control = FakeTextInputControl();
      TextInput.setInputControl(control);

      const multilineConfig = TextInputConfiguration(inputType: TextInputType.multiline);
      const noneConfig = TextInputConfiguration(inputType: TextInputType.none);

      // Test for https://github.com/flutter/flutter/issues/125875.
      // When there's a custom text input control installed, the platform text
      // input control receives TextInputType.none and isMultiline flag.
      // isMultiline flag is set to true when the input type is multiline.
      // isMultiline flag is set to false when the input type is not multiline.
      final Map<String, dynamic> noneIsMultilineTrueJson = noneConfig.toJson();
      final noneInputType = noneIsMultilineTrueJson['inputType'] as Map<String, dynamic>;
      noneInputType['isMultiline'] = true;

      final client = FakeTextInputClient(TextEditingValue.empty);
      TextInput.attach(client, multilineConfig);

      final expectedMethodCalls = <String>['attach'];
      expect(control.methodCalls, expectedMethodCalls);
      expect(control.inputType, TextInputType.multiline);
      fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
        // When there's a custom text input control installed, the platform text
        // input control receives TextInputType.none with isMultiline flag
        MethodCall('TextInput.setClient', <dynamic>[1, noneIsMultilineTrueJson]),
      ]);
    }, skip: !kIsWeb); // https://github.com/flutter/flutter/issues/125875

    test('notifies changes to the attached client', () async {
      final control = FakeTextInputControl();
      TextInput.setInputControl(control);

      final client = FakeTextInputClient(TextEditingValue.empty);
      final TextInputConnection connection = TextInput.attach(
        client,
        const TextInputConfiguration(),
      );

      TextInput.setInputControl(null);
      expect(client.latestMethodCall, 'didChangeInputControl');

      connection.show();
      expect(client.latestMethodCall, 'didChangeInputControl');
    });
  });

  group('TextInputPlatform', () {
    setUp(() {
      TextInputPlatform.debugResetInstance();
    });

    tearDown(() {
      TextInputPlatform.debugResetInstance();
      // Re-initialize default platform channel handler for subsequent tests.
      TextInputPlatform.instance;
      TextInput.restorePlatformInputControl();
    });

    test('lazily creates MethodChannelTextInputPlatform on first access', () {
      expect(TextInputPlatform.instance, isA<MethodChannelTextInputPlatform>());
    });

    test('cannot be set more than once', () {
      final first = FakeTextInputPlatform();
      final second = FakeTextInputPlatform();
      TextInputPlatform.instance = first;
      expect(TextInputPlatform.instance, same(first));
      expect(() => TextInputPlatform.instance = second, throwsStateError);
    });

    test('cannot be set after default instance has been accessed', () {
      expect(TextInputPlatform.instance, isA<MethodChannelTextInputPlatform>());
      expect(() => TextInputPlatform.instance = FakeTextInputPlatform(), throwsStateError);
    });

    test('overriding TextInputPlatform bypasses SystemChannels.textInput', () async {
      final fakePlatform = FakeTextInputPlatform();
      final channelCalls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        (MethodCall call) async {
          channelCalls.add(call);
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.textInput, null),
      );

      TextInputPlatform.instance = fakePlatform;
      expect(fakePlatform.initialized, isTrue);
      expect(fakePlatform.disposed, isFalse);

      final client = FakeTextInputClient(TextEditingValue.empty);
      final TextInputConnection connection = TextInput.attach(
        client,
        const TextInputConfiguration(),
      );
      connection.show();
      connection.setEditingState(const TextEditingValue(text: 'hello'));
      connection.close();

      expect(fakePlatform.methodCalls, <String>['attach', 'show', 'setEditingState', 'detach']);
      expect(channelCalls, isEmpty);

      TextInputPlatform.debugResetInstance();
      expect(fakePlatform.disposed, isTrue);
    });

    test('incoming events via TextInputPlatformDelegate reach TextInputClient', () {
      final fakePlatform = FakeTextInputPlatform();
      TextInputPlatform.instance = fakePlatform;

      final client = FakeTextInputClient(TextEditingValue.empty);
      final TextInputConnection connection = TextInput.attach(
        client,
        const TextInputConfiguration(),
      );
      addTearDown(connection.close);

      final TextInputPlatformDelegate delegate = fakePlatform.delegate!;
      expect(delegate.hasCustomInputControl, isFalse);

      delegate.updateEditingValue(const TextEditingValue(text: 'typed'));
      expect(client.latestMethodCall, 'updateEditingValue');

      delegate.performAction(TextInputAction.done);
      expect(client.latestMethodCall, 'performAction');

      delegate.performSelector('insertNewline:');
      expect(client.latestMethodCall, 'performSelector');

      delegate.showToolbar();
      expect(client.latestMethodCall, 'showToolbar');

      delegate.setScribbleInProgress(true);
      expect(connection.scribbleInProgress, isTrue);
      delegate.setScribbleInProgress(false);
      expect(connection.scribbleInProgress, isFalse);

      delegate.connectionClosed();
      expect(client.latestMethodCall, 'connectionClosed');
    });

    test('hasCustomInputControl reflects TextInput.setInputControl', () {
      final fakePlatform = FakeTextInputPlatform();
      TextInputPlatform.instance = fakePlatform;
      final TextInputPlatformDelegate delegate = fakePlatform.delegate!;

      expect(delegate.hasCustomInputControl, isFalse);

      final customControl = FakeTextInputControl();
      TextInput.setInputControl(customControl);
      expect(delegate.hasCustomInputControl, isTrue);

      TextInput.restorePlatformInputControl();
      expect(delegate.hasCustomInputControl, isFalse);
    });
  });

  test('SystemContextMenuController debugFillProperties', () {
    final controller = SystemContextMenuController(onSystemHide: () {});
    final List<DiagnosticsNode> diagnosticsNodes = controller.toDiagnosticsNode().getProperties();
    expect(diagnosticsNodes, hasLength(4));
    expect(diagnosticsNodes[0].name, 'isVisible');
    expect(diagnosticsNodes[0].value, false);
    expect(diagnosticsNodes[1].name, 'onSystemHide');
    expect(diagnosticsNodes[1].value, true);
    expect(diagnosticsNodes[2].name, '_hiddenBySystem');
    expect(diagnosticsNodes[2].value, false);
    expect(diagnosticsNodes[3].name, '_isDisposed');
    expect(diagnosticsNodes[3].value, false);
  });

  test('IOSSystemContextMenuItemDataLookUp debugFillProperties', () {
    const title = 'my title';
    const item = IOSSystemContextMenuItemDataLookUp(title: title);
    final List<DiagnosticsNode> diagnosticsNodes = item.toDiagnosticsNode().getProperties();
    expect(diagnosticsNodes, hasLength(1));
    expect(diagnosticsNodes.first.name, 'title');
    expect(diagnosticsNodes.first.value, title);
  });

  test('IOSSystemContextMenuItemDataSearchWeb debugFillProperties', () {
    const title = 'my title';
    const item = IOSSystemContextMenuItemDataSearchWeb(title: title);
    final List<DiagnosticsNode> diagnosticsNodes = item.toDiagnosticsNode().getProperties();
    expect(diagnosticsNodes, hasLength(1));
    expect(diagnosticsNodes.first.name, 'title');
    expect(diagnosticsNodes.first.value, title);
  });

  test('IOSSystemContextMenuItemDataShare debugFillProperties', () {
    const title = 'my title';
    const item = IOSSystemContextMenuItemDataShare(title: title);
    final List<DiagnosticsNode> diagnosticsNodes = item.toDiagnosticsNode().getProperties();
    expect(diagnosticsNodes, hasLength(1));
    expect(diagnosticsNodes.first.name, 'title');
    expect(diagnosticsNodes.first.value, title);
  });

  group('TextInputStyle', () {
    const style1 = TextInputStyle(
      fontFamily: 'Roboto',
      fontSize: 16.0,
      fontWeight: FontWeight.bold,
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
      letterSpacing: 1.2,
      wordSpacing: 2.0,
      lineHeight: 24.0,
    );
    const style2 = TextInputStyle(
      fontFamily: 'Roboto',
      fontSize: 16.0,
      fontWeight: FontWeight.bold,
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
      letterSpacing: 1.2,
      wordSpacing: 2.0,
      lineHeight: 24.0,
    );
    const style3 = TextInputStyle(
      fontFamily: 'Other',
      fontSize: 16.0,
      fontWeight: FontWeight.bold,
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
    );

    test('equality operator works correctly', () {
      expect(style1, equals(style2));
      expect(style1.hashCode, equals(style2.hashCode));
      expect(style1, isNot(equals(style3)));

      expect(style1.fontFamily, equals(style2.fontFamily));
      expect(style1.fontSize, equals(style2.fontSize));
      expect(style1.fontWeight, equals(style2.fontWeight));
      expect(style1.textDirection, equals(style2.textDirection));
      expect(style1.textAlign, equals(style2.textAlign));
      expect(style1.letterSpacing, equals(style2.letterSpacing));
      expect(style1.wordSpacing, equals(style2.wordSpacing));
      expect(style1.lineHeight, equals(style2.lineHeight));
    });

    test('hashCode works correctly', () {
      expect(style1.hashCode, equals(style2.hashCode));

      expect(style1.fontFamily.hashCode, equals(style2.fontFamily.hashCode));
      expect(style1.fontSize.hashCode, equals(style2.fontSize.hashCode));
      expect(style1.fontWeight.hashCode, equals(style2.fontWeight.hashCode));
      expect(style1.textDirection.hashCode, equals(style2.textDirection.hashCode));
      expect(style1.textAlign.hashCode, equals(style2.textAlign.hashCode));
      expect(style1.letterSpacing.hashCode, equals(style2.letterSpacing.hashCode));
      expect(style1.wordSpacing.hashCode, equals(style2.wordSpacing.hashCode));
      expect(style1.lineHeight.hashCode, equals(style2.lineHeight.hashCode));
    });

    test('toJson produces expected map', () {
      final Map<String, dynamic> json = style1.toJson();

      expect(json['fontFamily'], 'Roboto');
      expect(json['fontSize'], 16.0);
      expect(json['fontWeightIndex'], FontWeight.bold.index);
      expect(json['textAlignIndex'], TextAlign.center.index);
      expect(json['textDirectionIndex'], TextDirection.ltr.index);
      expect(json['letterSpacing'], 1.2);
      expect(json['wordSpacing'], 2.0);
      expect(json['lineHeight'], 24.0);
    });

    test('toJson handles null values', () {
      const style = TextInputStyle(textDirection: TextDirection.ltr, textAlign: TextAlign.left);
      final Map<String, dynamic> json = style.toJson();

      expect(json['fontFamily'], isNull);
      expect(json['fontSize'], isNull);
      expect(json['fontWeightIndex'], isNull);
      expect(json['letterSpacing'], isNull);
      expect(json['wordSpacing'], isNull);
      expect(json['lineHeight'], isNull);
      expect(json['textAlignIndex'], TextAlign.left.index);
      expect(json['textDirectionIndex'], TextDirection.ltr.index);
    });
  });

  _testErrorHandling();
}

void _testErrorHandling() {
  group('TextInput error reporting', () {
    late TestDefaultBinaryMessengerBinding binding;
    late List<FlutterErrorDetails> errors;

    setUp(() {
      binding = TestDefaultBinaryMessengerBinding.instance;
      errors = <FlutterErrorDetails>[];
      TextInput.restorePlatformInputControl();
    });

    tearDown(() {
      TextInputConnection.debugResetId();
    });

    testWidgets('attach reports error when setClient fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            throw 'Failed to set client';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        TextInput.attach(client, const TextInputConfiguration());
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to set client'),
        );
        expect(errors.first.context.toString(), contains('while attaching the text input client'));
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('detach reports error when clearClient fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.clearClient') {
            throw 'Failed to clear client';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        await tester.idle();

        connection.close();
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to clear client'),
        );
        expect(errors.first.context.toString(), contains('while detaching the text input client'));
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('updateConfig reports error when updateConfig fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.updateConfig') {
            throw 'Failed to update config';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        connection.updateConfig(const TextInputConfiguration());
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to update config'),
        );
        expect(
          errors.first.context.toString(),
          contains('while updating text input configuration'),
        );
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('setEditingState reports error when setEditingState fails', (
      WidgetTester tester,
    ) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.setEditingState') {
            throw 'Failed to set editing state';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        connection.setEditingState(const TextEditingValue(text: 'new test'));
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to set editing state'),
        );
        expect(errors.first.context.toString(), contains('while setting text input editing state'));
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('show reports error when show fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.show') {
            throw 'Failed to show';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        connection.show();
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect((errors.first.exception as PlatformException).message, equals('Failed to show'));
        expect(errors.first.context.toString(), contains('while showing the text input client'));
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('hide reports error when hide fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.hide') {
            throw 'Failed to hide';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        await tester.idle();

        connection.close();
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect((errors.first.exception as PlatformException).message, equals('Failed to hide'));
        expect(errors.first.context.toString(), contains('while hiding the text input client'));
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('setEditableSizeAndTransform reports error when fails', (
      WidgetTester tester,
    ) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.setEditableSizeAndTransform') {
            throw 'Failed to set size and transform';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        connection.setEditableSizeAndTransform(Size.zero, Matrix4.identity());
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to set size and transform'),
        );
        expect(
          errors.first.context.toString(),
          contains('while setting text input size and transform'),
        );
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('setComposingRect reports error when setMarkedTextRect fails', (
      WidgetTester tester,
    ) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.setMarkedTextRect') {
            throw 'Failed to set composing rect';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        connection.setComposingRect(Rect.zero);
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to set composing rect'),
        );
        expect(
          errors.first.context.toString(),
          contains('while setting text input composing rect'),
        );
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('setCaretRect reports error when setCaretRect fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.setCaretRect') {
            throw 'Failed to set caret rect';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        connection.setCaretRect(Rect.zero);
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to set caret rect'),
        );
        expect(errors.first.context.toString(), contains('while setting text input caret rect'));
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('setSelectionRects reports error when fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.setSelectionRects') {
            throw 'Failed to set selection rects';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        connection.setSelectionRects(<SelectionRect>[
          const SelectionRect(position: 0, bounds: Rect.zero),
        ]);
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to set selection rects'),
        );
        expect(
          errors.first.context.toString(),
          contains('while setting text input selection rects'),
        );
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('updateStyle reports error when setStyle fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.setStyle') {
            throw 'Failed to set style';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        connection.setStyle(
          fontFamily: 'Roboto',
          fontSize: 12.0,
          fontWeight: FontWeight.normal,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.left,
        );
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to set style'),
        );
        expect(errors.first.context.toString(), contains('while updating text input style'));
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('requestAutofill reports error when fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.requestAutofill') {
            throw 'Failed to request autofill';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        final TextInputConnection connection = TextInput.attach(
          client,
          const TextInputConfiguration(),
        );
        connection.requestAutofill();
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to request autofill'),
        );
        expect(errors.first.context.toString(), contains('while requesting autofill'));
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('finishAutofillContext reports error when fails', (WidgetTester tester) async {
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        errors.add(details);
      };
      try {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'TextInput.setClient') {
            return null;
          }
          if (methodCall.method == 'TextInput.finishAutofillContext') {
            throw 'Failed to finish autofill context';
          }
          return null;
        });

        final client = FakeTextInputClient(const TextEditingValue(text: 'test'));
        TextInput.attach(client, const TextInputConfiguration());
        TextInput.finishAutofillContext();
        await tester.pumpAndSettle();

        expect(errors, hasLength(1));
        expect(errors.first.exception, isA<PlatformException>());
        expect(
          (errors.first.exception as PlatformException).message,
          equals('Failed to finish autofill context'),
        );
        expect(errors.first.context.toString(), contains('while finishing autofill context'));
      } finally {
        FlutterError.onError = originalOnError;
      }
    });
  });
}

class FakeTextInputClient with TextInputClient {
  FakeTextInputClient(this.currentTextEditingValue);

  String latestMethodCall = '';
  final List<String> performedSelectors = <String>[];
  late Map<String, dynamic>? latestPrivateCommandData;

  @override
  TextEditingValue currentTextEditingValue;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void performAction(TextInputAction action) {
    latestMethodCall = 'performAction';
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic>? data) {
    latestMethodCall = 'performPrivateCommand';
    latestPrivateCommandData = data;
  }

  @override
  void insertContent(KeyboardInsertedContent content) {
    latestMethodCall = 'commitContent';
  }

  @override
  void updateEditingValue(TextEditingValue value) {
    latestMethodCall = 'updateEditingValue';
  }

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {
    latestMethodCall = 'updateFloatingCursor';
  }

  @override
  void connectionClosed() {
    latestMethodCall = 'connectionClosed';
  }

  @override
  void showAutocorrectionPromptRect(int start, int end) {
    latestMethodCall = 'showAutocorrectionPromptRect';
  }

  @override
  void showToolbar() {
    latestMethodCall = 'showToolbar';
  }

  TextInputConfiguration get configuration => const TextInputConfiguration();

  @override
  void didChangeInputControl(TextInputControl? oldControl, TextInputControl? newControl) {
    latestMethodCall = 'didChangeInputControl';
  }

  @override
  void insertTextPlaceholder(Size size) {
    latestMethodCall = 'insertTextPlaceholder';
  }

  @override
  void removeTextPlaceholder() {
    latestMethodCall = 'removeTextPlaceholder';
  }

  @override
  void performSelector(String selectorName) {
    latestMethodCall = 'performSelector';
    performedSelectors.add(selectorName);
  }

  @override
  bool onFocusReceived() {
    latestMethodCall = 'onFocusReceived';
    return true;
  }
}

class FakeTextInputControl with TextInputControl {
  final List<String> methodCalls = <String>[];
  late TextInputType inputType;

  @override
  void attach(TextInputClient client, TextInputConfiguration configuration) {
    methodCalls.add('attach');
    inputType = configuration.inputType;
  }

  @override
  void detach(TextInputClient client) {
    methodCalls.add('detach');
  }

  @override
  void setEditingState(TextEditingValue value) {
    methodCalls.add('setEditingState');
  }

  @override
  void updateConfig(TextInputConfiguration configuration) {
    methodCalls.add('updateConfig');
    inputType = configuration.inputType;
  }

  @override
  void show() {
    methodCalls.add('show');
  }

  @override
  void hide() {
    methodCalls.add('hide');
  }

  @override
  void setComposingRect(Rect rect) {
    methodCalls.add('setComposingRect');
  }

  @override
  void setCaretRect(Rect rect) {
    methodCalls.add('setCaretRect');
  }

  @override
  void setEditableSizeAndTransform(Size editableBoxSize, Matrix4 transform) {
    methodCalls.add('setEditableSizeAndTransform');
  }

  @override
  void setSelectionRects(List<SelectionRect> selectionRects) {
    methodCalls.add('setSelectionRects');
  }

  @override
  void setStyle({
    required String? fontFamily,
    required double? fontSize,
    required FontWeight? fontWeight,
    required TextDirection textDirection,
    required TextAlign textAlign,
  }) {
    methodCalls.add('setStyle');
  }

  @override
  void updateStyle(TextInputStyle style) {
    methodCalls.add('updateStyle');
  }

  @override
  void finishAutofillContext({bool shouldSave = true}) {
    methodCalls.add('finishAutofillContext');
  }

  @override
  void requestAutofill() {
    methodCalls.add('requestAutofill');
  }
}

class FakeTextInputPlatform extends TextInputPlatform {
  final List<String> methodCalls = <String>[];
  TextInputPlatformDelegate? delegate;
  bool initialized = false;
  bool disposed = false;

  @override
  void initialize(TextInputPlatformDelegate delegate) {
    this.delegate = delegate;
    initialized = true;
  }

  @override
  void dispose() {
    disposed = true;
    delegate = null;
  }

  @override
  void attach(TextInputClient client, TextInputConfiguration configuration) {
    methodCalls.add('attach');
  }

  @override
  void detach(TextInputClient client) {
    methodCalls.add('detach');
  }

  @override
  void show() {
    methodCalls.add('show');
  }

  @override
  void hide() {
    methodCalls.add('hide');
  }

  @override
  void setEditingState(TextEditingValue value) {
    methodCalls.add('setEditingState');
  }
}
