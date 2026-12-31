// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'text_input_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AutofillClient', () {
    late FakeTextChannel fakeTextChannel;
    final scope = FakeAutofillScope();

    setUp(() {
      fakeTextChannel = FakeTextChannel((MethodCall call) async {});
      TextInput.setChannel(fakeTextChannel);
      scope.clients.clear();
    });

    tearDown(() {
      TextInputConnection.debugResetId();
      TextInput.setChannel(SystemChannels.textInput);
    });

    test('Does not throw if the hint list is empty', () async {
      Object? exception;
      try {
        const AutofillConfiguration(
          uniqueIdentifier: 'id',
          autofillHints: <String>[],
          currentEditingValue: TextEditingValue.empty,
        );
      } catch (e) {
        exception = e;
      }

      expect(exception, isNull);
    });

    // Regression test for https://github.com/flutter/flutter/issues/127694.
    test('registered scopes can be autofilled without a text input connection', () async {
      FakeAutofillClient createClient(String hint) {
        final client = FakeAutofillClient(TextEditingValue.empty);
        client.textInputConfiguration = TextInputConfiguration(
          autofillConfiguration: AutofillConfiguration(
            uniqueIdentifier: client.autofillId,
            autofillHints: <String>[hint],
            currentEditingValue: client.currentTextEditingValue,
          ),
        );
        return client;
      }

      Future<void> autofill(FakeAutofillClient client, String text) {
        final ByteData message = const JSONMessageCodec().encodeMessage(<String, dynamic>{
          'method': 'TextInputClient.updateEditingStateWithTag',
          'args': <dynamic>[
            0,
            <String, dynamic>{client.autofillId: TextEditingValue(text: text).toJSON()},
          ],
        })!;
        return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage('flutter/textinput', message, (_) {});
      }

      final otherScope = FakeAutofillScope()..register(createClient('other'));
      final FakeAutofillClient username = createClient('username');
      final FakeAutofillClient password = createClient('password');
      final loginScope = FakeAutofillScope()
        ..register(username)
        ..register(password);
      TextInput.registerAutofillScope('other', otherScope);
      final transform = Matrix4.translationValues(10, 20, 0);
      TextInput.registerAutofillScope(
        'login',
        loginScope,
        geometries: <String, AutofillClientGeometry>{
          username.autofillId: AutofillClientGeometry(
            size: const Size(30, 40),
            transform: transform,
          ),
        },
      );
      addTearDown(() {
        TextInput.unregisterAutofillScope('other');
        TextInput.unregisterAutofillScope('login');
      });

      fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
        MethodCall('TextInput.registerAutofillGroup', <String, dynamic>{
          'groupId': 'other',
          'fields': <dynamic>[otherScope.autofillClients.single.textInputConfiguration.toJson()],
        }),
        MethodCall('TextInput.registerAutofillGroup', <String, dynamic>{
          'groupId': 'login',
          'fields': <dynamic>[
            <String, dynamic>{
              ...username.textInputConfiguration.toJson(),
              'geometry': <String, dynamic>{
                'width': 30.0,
                'height': 40.0,
                'transform': transform.storage,
              },
            },
            password.textInputConfiguration.toJson(),
          ],
        }),
      ]);

      await autofill(password, 'secret');
      expect(password.currentTextEditingValue.text, 'secret');
      expect(username.currentTextEditingValue.text, isEmpty);

      // The scope of the attached client does not have to be the autofilled one.
      final attachedClient = otherScope.autofillClients.single as FakeAutofillClient
        ..currentAutofillScope = otherScope;
      final TextInputConnection connection = otherScope.attach(
        attachedClient,
        attachedClient.textInputConfiguration,
      );
      await autofill(username, 'dash');
      expect(username.currentTextEditingValue.text, 'dash');
      connection.close();

      // Autofill is off by default in a configuration.
      username.textInputConfiguration = const TextInputConfiguration();
      await autofill(username, 'ignored');
      expect(username.currentTextEditingValue.text, 'dash');

      TextInput.unregisterAutofillScope('login');
      expect(
        fakeTextChannel.outgoingCalls.last,
        isMethodCall('TextInput.unregisterAutofillGroup', arguments: 'login'),
      );
      await autofill(username, 'ignored');
      expect(username.currentTextEditingValue.text, 'dash');

      // Unregistering twice has no effect.
      final int callCount = fakeTextChannel.outgoingCalls.length;
      TextInput.unregisterAutofillScope('login');
      expect(fakeTextChannel.outgoingCalls, hasLength(callCount));
    });

    test('AutofillClientGeometry can be compared', () {
      AutofillClientGeometry geometry({double width = 30, double x = 10}) => AutofillClientGeometry(
        size: Size(width, 40),
        transform: Matrix4.translationValues(x, 20, 0),
      );

      expect(geometry(), geometry());
      expect(geometry().hashCode, geometry().hashCode);
      expect(geometry(), isNot(geometry(width: 31)));
      expect(geometry(), isNot(geometry(x: 11)));
    });

    test('reports errors of the platform when scopes are registered and unregistered', () async {
      final errors = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? originalOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      TextInput.setChannel(FakeTextChannel((MethodCall call) async => throw 'Failed'));

      final client = FakeAutofillClient(TextEditingValue.empty)
        ..textInputConfiguration = const TextInputConfiguration();
      TextInput.registerAutofillScope('login', FakeAutofillScope()..register(client));
      TextInput.unregisterAutofillScope('login');
      await pumpEventQueue();

      expect(errors.map((FlutterErrorDetails details) => details.context.toString()), <String>[
        'while registering an autofill group',
        'while unregistering an autofill group',
      ]);
    });

    test('AutofillClients send the correct configuration to the platform and responds to updateEditingStateWithTag method correctly', () async {
      final client1 = FakeAutofillClient(const TextEditingValue(text: 'test1'));
      final client2 = FakeAutofillClient(const TextEditingValue(text: 'test2'));

      client1.textInputConfiguration = TextInputConfiguration(
        autofillConfiguration: AutofillConfiguration(
          uniqueIdentifier: client1.autofillId,
          autofillHints: const <String>['client1'],
          currentEditingValue: client1.currentTextEditingValue,
        ),
      );

      client2.textInputConfiguration = TextInputConfiguration(
        autofillConfiguration: AutofillConfiguration(
          uniqueIdentifier: client2.autofillId,
          autofillHints: const <String>['client2'],
          currentEditingValue: client2.currentTextEditingValue,
        ),
      );

      scope.register(client1);
      scope.register(client2);
      client1.currentAutofillScope = scope;
      client2.currentAutofillScope = scope;

      scope.attach(client1, client1.textInputConfiguration);

      final Map<String, dynamic> expectedConfiguration = client1.textInputConfiguration.toJson();
      expectedConfiguration['fields'] = <Map<String, dynamic>>[
        client1.textInputConfiguration.toJson(),
        client2.textInputConfiguration.toJson(),
      ];

      fakeTextChannel.validateOutgoingMethodCalls(<MethodCall>[
        MethodCall('TextInput.setClient', <dynamic>[1, expectedConfiguration]),
      ]);

      const text2 = TextEditingValue(text: 'Text 2');
      await fakeTextChannel.incoming?.call(
        MethodCall('TextInputClient.updateEditingStateWithTag', <dynamic>[
          0,
          <String, dynamic>{client2.autofillId: text2.toJSON()},
        ]),
      );

      expect(client2.currentTextEditingValue, text2);
    });
  });

  group('AutoFillConfiguration', () {
    late AutofillConfiguration fakeAutoFillConfiguration;
    late AutofillConfiguration fakeAutoFillConfiguration2;

    setUp(() {
      // If you create two objects with `const` with the same values, the second object will be equal to the first one by reference.
      // This means that even without overriding the `equals` method, the test will pass.
      // ignore: prefer_const_constructors
      fakeAutoFillConfiguration = AutofillConfiguration(
        uniqueIdentifier: 'id1',
        // ignore: prefer_const_literals_to_create_immutables
        autofillHints: <String>['client1'],
        currentEditingValue: TextEditingValue.empty,
        hintText: 'hint',
      );
      // ignore: prefer_const_constructors
      fakeAutoFillConfiguration2 = AutofillConfiguration(
        uniqueIdentifier: 'id1',
        // ignore: prefer_const_literals_to_create_immutables
        autofillHints: <String>['client1'],
        currentEditingValue: TextEditingValue.empty,
        hintText: 'hint',
      );
    });

    test('equality operator works correctly', () {
      expect(fakeAutoFillConfiguration, equals(fakeAutoFillConfiguration2));
      expect(fakeAutoFillConfiguration.enabled, equals(fakeAutoFillConfiguration2.enabled));
      expect(
        fakeAutoFillConfiguration.uniqueIdentifier,
        equals(fakeAutoFillConfiguration2.uniqueIdentifier),
      );
      expect(
        fakeAutoFillConfiguration.autofillHints,
        equals(fakeAutoFillConfiguration2.autofillHints),
      );
      expect(
        fakeAutoFillConfiguration.currentEditingValue,
        equals(fakeAutoFillConfiguration2.currentEditingValue),
      );
      expect(fakeAutoFillConfiguration.hintText, equals(fakeAutoFillConfiguration2.hintText));
    });

    test('hashCode works correctly', () {
      expect(fakeAutoFillConfiguration.hashCode, equals(fakeAutoFillConfiguration2.hashCode));
      expect(
        fakeAutoFillConfiguration.enabled.hashCode,
        equals(fakeAutoFillConfiguration2.enabled.hashCode),
      );
      expect(
        fakeAutoFillConfiguration.uniqueIdentifier.hashCode,
        equals(fakeAutoFillConfiguration2.uniqueIdentifier.hashCode),
      );
      expect(
        Object.hashAll(fakeAutoFillConfiguration.autofillHints),
        equals(Object.hashAll(fakeAutoFillConfiguration2.autofillHints)),
      );
      expect(
        fakeAutoFillConfiguration.currentEditingValue.hashCode,
        equals(fakeAutoFillConfiguration2.currentEditingValue.hashCode),
      );
      expect(
        fakeAutoFillConfiguration.hintText.hashCode,
        equals(fakeAutoFillConfiguration2.hintText.hashCode),
      );
    });
  });
}

class FakeAutofillClient implements TextInputClient, AutofillClient {
  FakeAutofillClient(this.currentTextEditingValue);

  @override
  String get autofillId => hashCode.toString();

  @override
  late TextInputConfiguration textInputConfiguration;

  @override
  void updateEditingValue(TextEditingValue newEditingValue) {
    currentTextEditingValue = newEditingValue;
    latestMethodCall = 'updateEditingValue';
  }

  @override
  AutofillScope? currentAutofillScope;

  String latestMethodCall = '';

  @override
  TextEditingValue currentTextEditingValue;

  @override
  void performAction(TextInputAction action) {
    latestMethodCall = 'performAction';
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {
    latestMethodCall = 'performPrivateCommand';
  }

  @override
  void insertContent(KeyboardInsertedContent content) {
    latestMethodCall = 'commitContent';
  }

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {
    latestMethodCall = 'updateFloatingCursor';
  }

  @override
  bool onFocusReceived() {
    latestMethodCall = 'onFocusReceived';
    return true;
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
  void didChangeInputControl(TextInputControl? oldControl, TextInputControl? newControl) {
    latestMethodCall = 'didChangeInputControl';
  }

  @override
  void autofill(TextEditingValue newEditingValue) => updateEditingValue(newEditingValue);

  @override
  void showToolbar() {
    latestMethodCall = 'showToolbar';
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
  }
}

class FakeAutofillScope with AutofillScopeMixin implements AutofillScope {
  final Map<String, AutofillClient> clients = <String, AutofillClient>{};

  @override
  Iterable<AutofillClient> get autofillClients => clients.values;

  @override
  AutofillClient? getAutofillClient(String autofillId) => clients[autofillId];

  void register(AutofillClient client) {
    clients.putIfAbsent(client.autofillId, () => client);
  }
}
