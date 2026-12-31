// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editable_text_tester.dart';

final Matcher _matchesCommit = isMethodCall('TextInput.finishAutofillContext', arguments: true);
final Matcher _matchesCancel = isMethodCall('TextInput.finishAutofillContext', arguments: false);

void main() {
  testWidgets('AutofillGroup has the right clients', (WidgetTester tester) async {
    const outerKey = Key('outer');
    const innerKey = Key('inner');

    const client1 = TestTextField(autofillHints: <String>['1']);
    const client2 = TestTextField(autofillHints: <String>['2']);

    await tester.pumpWidget(
      const TestWidgetsApp(
        home: AutofillGroup(
          key: outerKey,
          child: Column(
            children: <Widget>[
              client1,
              AutofillGroup(
                key: innerKey,
                child: Column(children: <Widget>[client2, TestTextField(autofillHints: null)]),
              ),
            ],
          ),
        ),
      ),
    );

    final AutofillGroupState innerState = tester.state<AutofillGroupState>(find.byKey(innerKey));
    final AutofillGroupState outerState = tester.state<AutofillGroupState>(find.byKey(outerKey));

    final State<EditableText> clientState1 = tester.state<State<EditableText>>(
      find.descendant(of: find.byWidget(client1), matching: find.byType(EditableText)),
    );
    final State<EditableText> clientState2 = tester.state<State<EditableText>>(
      find.descendant(of: find.byWidget(client2), matching: find.byType(EditableText)),
    );

    expect(outerState.autofillClients.toList(), <State<EditableText>>[clientState1]);
    // The second TestTextField in the AutofillGroup doesn't have autofill enabled.
    expect(innerState.autofillClients.toList(), <State<EditableText>>[clientState2]);
  });

  testWidgets('the scope is updated when the autofillClient of a text field changes', (
    WidgetTester tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    final editableText = GlobalKey<EditableTextState>();

    Widget build(AutofillClient client) => TestWidgetsApp(
      home: AutofillGroup(
        child: EditableText(
          key: editableText,
          controller: controller,
          focusNode: focusNode,
          style: const TextStyle(),
          cursorColor: const Color(0xFF000000),
          backgroundCursorColor: const Color(0xFF000000),
          autofillClient: client,
        ),
      ),
    );

    final first = _FakeAutofillClient(editableText);
    await tester.pumpWidget(build(first));
    final AutofillGroupState group = tester.state<AutofillGroupState>(find.byType(AutofillGroup));
    expect(group.autofillClients, <AutofillClient>[first]);

    final second = _FakeAutofillClient(editableText);
    await tester.pumpWidget(build(second));
    expect(group.autofillClients, <AutofillClient>[second]);
  });

  testWidgets('new clients can be added & removed to a scope', (WidgetTester tester) async {
    const scopeKey = Key('scope');

    const client1 = TestTextField(autofillHints: <String>['1']);
    var client2 = const TestTextField(autofillHints: null);

    late StateSetter setState;

    await tester.pumpWidget(
      TestWidgetsApp(
        home: AutofillGroup(
          key: scopeKey,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setter) {
              setState = setter;
              return Column(children: <Widget>[client1, client2]);
            },
          ),
        ),
      ),
    );

    final AutofillGroupState scopeState = tester.state<AutofillGroupState>(find.byKey(scopeKey));

    final State<EditableText> clientState1 = tester.state<State<EditableText>>(
      find.descendant(of: find.byWidget(client1), matching: find.byType(EditableText)),
    );
    final State<EditableText> clientState2 = tester.state<State<EditableText>>(
      find.descendant(of: find.byWidget(client2), matching: find.byType(EditableText)),
    );

    expect(scopeState.autofillClients.toList(), <State<EditableText>>[clientState1]);

    // Add to scope.
    setState(() {
      client2 = const TestTextField(autofillHints: <String>['2']);
    });

    await tester.pump();

    expect(scopeState.autofillClients, contains(clientState1));
    expect(scopeState.autofillClients, contains(clientState2));
    expect(scopeState.autofillClients.length, 2);

    // Remove from scope again.
    setState(() {
      client2 = const TestTextField(autofillHints: null);
    });

    await tester.pump();

    expect(scopeState.autofillClients, <State<EditableText>>[clientState1]);
  });

  testWidgets('AutofillGroup has the right clients after reparenting', (WidgetTester tester) async {
    const outerKey = Key('outer');
    const innerKey = Key('inner');
    final GlobalKey keyClient3 = GlobalKey();

    const client1 = TestTextField(autofillHints: <String>['1']);
    const client2 = TestTextField(autofillHints: <String>['2']);

    await tester.pumpWidget(
      TestWidgetsApp(
        home: AutofillGroup(
          key: outerKey,
          child: Column(
            children: <Widget>[
              client1,
              AutofillGroup(
                key: innerKey,
                child: Column(
                  children: <Widget>[
                    client2,
                    TestTextField(key: keyClient3, autofillHints: const <String>['3']),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final AutofillGroupState innerState = tester.state<AutofillGroupState>(find.byKey(innerKey));
    final AutofillGroupState outerState = tester.state<AutofillGroupState>(find.byKey(outerKey));

    final State<EditableText> clientState1 = tester.state<State<EditableText>>(
      find.descendant(of: find.byWidget(client1), matching: find.byType(EditableText)),
    );
    final State<EditableText> clientState2 = tester.state<State<EditableText>>(
      find.descendant(of: find.byWidget(client2), matching: find.byType(EditableText)),
    );
    final State<EditableText> clientState3 = tester.state<State<EditableText>>(
      find.descendant(of: find.byKey(keyClient3), matching: find.byType(EditableText)),
    );

    await tester.pumpWidget(
      TestWidgetsApp(
        home: AutofillGroup(
          key: outerKey,
          child: Column(
            children: <Widget>[
              client1,
              TestTextField(key: keyClient3, autofillHints: const <String>['3']),
              const AutofillGroup(
                key: innerKey,
                child: Column(children: <Widget>[client2]),
              ),
            ],
          ),
        ),
      ),
    );

    expect(outerState.autofillClients.length, 2);
    expect(outerState.autofillClients, contains(clientState1));
    expect(outerState.autofillClients, contains(clientState3));
    expect(innerState.autofillClients, <State<EditableText>>[clientState2]);
  });

  testWidgets('disposing AutofillGroups', (WidgetTester tester) async {
    late StateSetter setState;
    // On the web, there are also calls that register and unregister the groups.
    Iterable<MethodCall> finishAutofillContextCalls() => tester.testTextInput.log.where(
      (MethodCall call) => call.method == 'TextInput.finishAutofillContext',
    );
    const group1 = Key('group1');
    const group2 = Key('group2');
    const group3 = Key('group3');
    const placeholder = TestTextField(autofillHints: <String>[AutofillHints.name]);

    var children = const <Widget>[
      AutofillGroup(
        key: group1,
        child: AutofillGroup(child: placeholder),
      ),
      AutofillGroup(key: group2, onDisposeAction: AutofillContextAction.cancel, child: placeholder),
      AutofillGroup(
        key: group3,
        child: AutofillGroup(child: placeholder),
      ),
    ];

    await tester.pumpWidget(
      TestWidgetsApp(
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter setter) {
            setState = setter;
            return Column(children: children);
          },
        ),
      ),
    );

    expect(tester.testTextInput.log, isNot(contains(_matchesCommit)));

    tester.testTextInput.log.clear();

    // Remove the first topmost group group1. Should commit.
    setState(() {
      children = const <Widget>[
        AutofillGroup(
          key: group2,
          onDisposeAction: AutofillContextAction.cancel,
          child: placeholder,
        ),
        AutofillGroup(
          key: group3,
          child: AutofillGroup(child: placeholder),
        ),
      ];
    });

    await tester.pump();

    expect(finishAutofillContextCalls().single, _matchesCommit);

    tester.testTextInput.log.clear();

    // Remove the topmost group group2. Should cancel.
    setState(() {
      children = const <Widget>[
        AutofillGroup(
          key: group3,
          child: AutofillGroup(child: placeholder),
        ),
      ];
    });

    await tester.pump();

    expect(finishAutofillContextCalls().single, _matchesCancel);

    tester.testTextInput.log.clear();

    // Remove the inner group within group3. No action.
    setState(() {
      children = const <Widget>[AutofillGroup(key: group3, child: placeholder)];
    });

    await tester.pump();

    expect(tester.testTextInput.log, isNot(contains('TextInput.finishAutofillContext')));

    tester.testTextInput.log.clear();

    // Remove the topmosts group group3. Should commit.
    setState(() {
      children = const <Widget>[];
    });

    await tester.pump();

    expect(finishAutofillContextCalls().single, _matchesCommit);
  });

  // Regression tests for https://github.com/flutter/flutter/issues/127694.
  group('before a text field is focused', () {
    List<MethodCall> takeCalls(WidgetTester tester) {
      final List<MethodCall> calls = tester.testTextInput.log
          .where((MethodCall call) => call.method.endsWith('registerAutofillGroup'))
          .toList();
      tester.testTextInput.log.clear();
      return calls;
    }

    List<String> hintsOf(MethodCall call) {
      expect(call.method, 'TextInput.registerAutofillGroup');
      final fields = (call.arguments as Map<String, dynamic>)['fields'] as List<dynamic>;
      return <String>[
        for (final field in fields.cast<Map<String, dynamic>>())
          ...((field['autofill'] as Map<String, dynamic>)['hints'] as List<dynamic>).cast<String>(),
      ];
    }

    const loginForm = AutofillGroup(
      child: Column(
        children: <Widget>[
          TestTextField(autofillHints: <String>[AutofillHints.username]),
          TestTextField(autofillHints: <String>[AutofillHints.password]),
        ],
      ),
    );

    testWidgets('the group is registered on the web only', (WidgetTester tester) async {
      await tester.pumpWidget(const TestWidgetsApp(home: loginForm));

      final List<MethodCall> calls = takeCalls(tester);
      if (!kIsWeb) {
        expect(calls, isEmpty);
        return;
      }
      expect(hintsOf(calls.single), <String>[AutofillHints.username, AutofillHints.password]);
      final Object? groupId = (calls.single.arguments as Map<String, dynamic>)['groupId'];

      // Rebuilding does not send the group again.
      await tester.pumpWidget(const TestWidgetsApp(home: loginForm));
      await tester.pump();
      expect(takeCalls(tester), isEmpty);

      await tester.pumpWidget(const TestWidgetsApp(home: SizedBox()));
      expect(
        takeCalls(tester).single,
        isMethodCall('TextInput.unregisterAutofillGroup', arguments: groupId),
      );
    });

    testWidgets('the text fields can be autofilled', (WidgetTester tester) async {
      await tester.pumpWidget(const TestWidgetsApp(home: loginForm));
      final List<EditableTextState> states = tester
          .stateList<EditableTextState>(find.byType(EditableText))
          .toList();

      Future<void> autofill(EditableTextState state, String text) {
        return tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.textInput.name,
          SystemChannels.textInput.codec.encodeMethodCall(
            MethodCall('TextInputClient.updateEditingStateWithTag', <dynamic>[
              0,
              <String, dynamic>{state.autofillId: TextEditingValue(text: text).toJSON()},
            ]),
          ),
          (_) {},
        );
      }

      await autofill(states.first, 'dash');
      await autofill(states.last, 'secret');
      await tester.pump();

      expect(states.first.textEditingValue.text, 'dash');
      expect(states.last.textEditingValue.text, 'secret');
      expect(states.any((EditableTextState state) => state.widget.focusNode.hasFocus), isFalse);
    }, skip: !kIsWeb); // [intended] Groups are only registered on the web.

    testWidgets('a text field gains focus when the browser moved the focus to it', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(const TestWidgetsApp(home: loginForm));
      final EditableTextState password = tester.state<EditableTextState>(
        find.byType(EditableText).last,
      );
      password.widget.controller.text = 'secret';

      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.textInput.name,
        SystemChannels.textInput.codec.encodeMethodCall(
          MethodCall('TextInputClient.onAutofillFocusReceived', <dynamic>[password.autofillId]),
        ),
        (_) {},
      );
      await tester.pump();

      expect(password.widget.focusNode.hasFocus, isTrue);
      // If the text was selected, continuing to type would replace it.
      expect(password.textEditingValue.selection, const TextSelection.collapsed(offset: 6));
    }, skip: !kIsWeb); // [intended] Groups are only registered on the web.

    testWidgets('the platform knows whether the text can be edited and is obscured', (
      WidgetTester tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      Widget build({required bool readOnly, required bool obscureText}) => TestWidgetsApp(
        home: AutofillGroup(
          child: EditableText(
            controller: controller,
            focusNode: focusNode,
            readOnly: readOnly,
            obscureText: obscureText,
            autofillHints: const <String>[AutofillHints.password],
            style: const TextStyle(),
            cursorColor: const Color(0xFF000000),
            backgroundCursorColor: const Color(0xFF000000),
          ),
        ),
      );
      Map<String, dynamic> takeField() =>
          ((takeCalls(tester).single.arguments as Map<String, dynamic>)['fields'] as List<dynamic>)
                  .single
              as Map<String, dynamic>;

      await tester.pumpWidget(build(readOnly: false, obscureText: true));
      Map<String, dynamic> field = takeField();
      expect(field['readOnly'], isFalse);
      expect(field['obscureText'], isTrue);

      await tester.pumpWidget(build(readOnly: true, obscureText: true));
      field = takeField();
      expect(field['readOnly'], isTrue);
      expect(field['obscureText'], isTrue);

      await tester.pumpWidget(build(readOnly: true, obscureText: false));
      field = takeField();
      expect(field['readOnly'], isTrue);
      expect(field['obscureText'], isFalse);
    }, skip: !kIsWeb); // [intended] Groups are only registered on the web.

    testWidgets('the group is updated when its text fields change', (WidgetTester tester) async {
      Widget build(List<List<String>?> hints) => TestWidgetsApp(
        home: AutofillGroup(
          child: Column(
            children: <Widget>[
              for (final List<String>? fieldHints in hints)
                TestTextField(autofillHints: fieldHints),
            ],
          ),
        ),
      );

      // Without hints, nothing identifies the fields as something to autofill.
      await tester.pumpWidget(build(<List<String>?>[<String>[], null]));
      expect(takeCalls(tester), isEmpty);

      await tester.pumpWidget(
        build(<List<String>?>[
          <String>[AutofillHints.username],
          <String>[AutofillHints.newPassword],
        ]),
      );
      expect(hintsOf(takeCalls(tester).single), <String>[
        AutofillHints.username,
        AutofillHints.newPassword,
      ]);

      await tester.pumpWidget(
        build(<List<String>?>[
          <String>[AutofillHints.username],
        ]),
      );
      expect(hintsOf(takeCalls(tester).single), <String>[AutofillHints.username]);

      await tester.pumpWidget(build(<List<String>?>[null]));
      expect(takeCalls(tester).single.method, 'TextInput.unregisterAutofillGroup');
    }, skip: !kIsWeb); // [intended] Groups are only registered on the web.

    /// The geometry of each text field, or null if it is not visible.
    List<Rect?> geometriesOf(MethodCall call) {
      expect(call.method, 'TextInput.registerAutofillGroup');
      final fields = (call.arguments as Map<String, dynamic>)['fields'] as List<dynamic>;
      return <Rect?>[
        for (final field in fields.cast<Map<String, dynamic>>())
          switch (field['geometry']) {
            {
              'width': final num width,
              'height': final num height,
              'transform': final List<dynamic> transform,
            } =>
              MatrixUtils.transformRect(
                Matrix4.fromList(<double>[
                  for (final value in transform.cast<num>()) value.toDouble(),
                ]),
                Offset.zero & Size(width.toDouble(), height.toDouble()),
              ),
            _ => null,
          },
      ];
    }

    testWidgets('the platform knows where the text fields are', (WidgetTester tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: SingleChildScrollView(
            controller: controller,
            child: const Column(children: <Widget>[loginForm, SizedBox(height: 2000)]),
          ),
        ),
      );
      final Finder username = find.byType(EditableText).first;
      final Finder password = find.byType(EditableText).last;
      expect(geometriesOf(takeCalls(tester).single), <Rect>[
        tester.getRect(username),
        tester.getRect(password),
      ]);

      // Scroll until only the username is outside of the viewport.
      controller.jumpTo(tester.getRect(username).bottom);
      await tester.pump();
      expect(geometriesOf(takeCalls(tester).last), <Rect?>[null, tester.getRect(password)]);

      controller.jumpTo(1000);
      await tester.pump();
      expect(geometriesOf(takeCalls(tester).last), <Rect?>[null, null]);

      // Nothing has moved since.
      await tester.pump();
      expect(takeCalls(tester), isEmpty);
    }, skip: !kIsWeb); // [intended] Groups are only registered on the web.

    // Password managers must not be tricked into filling something that the user
    // does not see.
    testWidgets('text fields that the user cannot see are not reported as visible', (
      WidgetTester tester,
    ) async {
      Future<List<Rect?>> geometriesWith(Widget Function(Widget child) wrap) async {
        await tester.pumpWidget(const TestWidgetsApp(home: SizedBox()));
        takeCalls(tester);
        await tester.pumpWidget(TestWidgetsApp(home: wrap(loginForm)));
        return geometriesOf(takeCalls(tester).single);
      }

      final invisible = <Rect?>[null, null];
      expect(await geometriesWith((Widget child) => child), isNot(contains(null)));
      expect(
        await geometriesWith((Widget child) => Opacity(opacity: 0.5, child: child)),
        isNot(contains(null)),
      );
      expect(await geometriesWith((Widget child) => Opacity(opacity: 0, child: child)), invisible);
      expect(await geometriesWith((Widget child) => Offstage(child: child)), invisible);
      expect(await geometriesWith((Widget child) => IgnorePointer(child: child)), invisible);
      expect(
        await geometriesWith(
          (Widget child) => Transform.translate(offset: const Offset(-1000, 0), child: child),
        ),
        invisible,
      );
      expect(
        await geometriesWith(
          (Widget child) => Stack(
            children: <Widget>[
              child,
              const Positioned.fill(child: ColoredBox(color: Color(0xFF000000))),
            ],
          ),
        ),
        invisible,
      );
    }, skip: !kIsWeb); // [intended] Groups are only registered on the web.

    testWidgets('the platform knows the current values', (WidgetTester tester) async {
      await tester.pumpWidget(const TestWidgetsApp(home: loginForm));
      takeCalls(tester);

      tester.state<EditableTextState>(find.byType(EditableText).first).widget.controller.text =
          'dash';
      await tester.pump();

      final arguments = takeCalls(tester).single.arguments as Map<String, dynamic>;
      final username = (arguments['fields'] as List<dynamic>).first as Map<String, dynamic>;
      final autofill = username['autofill'] as Map<String, dynamic>;
      expect((autofill['editingValue'] as Map<String, dynamic>)['text'], 'dash');
    }, skip: !kIsWeb); // [intended] Groups are only registered on the web.

    testWidgets('the group is not registered while another route covers it', (
      WidgetTester tester,
    ) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(TestWidgetsApp(navigatorKey: navigatorKey, home: loginForm));
      expect(takeCalls(tester).single.method, 'TextInput.registerAutofillGroup');

      navigatorKey.currentState!.push(
        PageRouteBuilder<void>(
          pageBuilder: (BuildContext context, _, _) => const SizedBox.expand(),
        ),
      );
      await tester.pumpAndSettle();
      expect(takeCalls(tester).single.method, 'TextInput.unregisterAutofillGroup');

      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(takeCalls(tester).single.method, 'TextInput.registerAutofillGroup');
    }, skip: !kIsWeb); // [intended] Groups are only registered on the web.
  });
}

// Wraps an EditableText like a TextField does.
class _FakeAutofillClient implements AutofillClient {
  _FakeAutofillClient(this.editableText);

  final GlobalKey<EditableTextState> editableText;

  @override
  String get autofillId => editableText.currentState!.autofillId;

  @override
  TextInputConfiguration get textInputConfiguration => TextInputConfiguration(
    autofillConfiguration: AutofillConfiguration(
      uniqueIdentifier: autofillId,
      autofillHints: const <String>[AutofillHints.username],
      currentEditingValue: TextEditingValue.empty,
    ),
  );

  @override
  void autofill(TextEditingValue newEditingValue) {}
}
