// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final _AnsweringPlatformDispatcher dispatcher = _AnsweringBinding().platformDispatcher;

  late FocusNode nodeA;
  late FocusNode nodeB;

  void sendViewFocusEvent(WidgetTester tester, ViewFocusState state, ViewFocusDirection direction) {
    dispatcher.notifyViewFocusChanged(
      ViewFocusEvent(viewId: tester.view.viewId, state: state, direction: direction),
    );
  }

  // Builds two focusable nodes, a then b, with the focus outside of the view.
  Future<void> pumpUnfocusedView(WidgetTester tester) async {
    nodeA = FocusNode(debugLabel: 'a');
    addTearDown(nodeA.dispose);
    nodeB = FocusNode(debugLabel: 'b');
    addTearDown(nodeB.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: <Widget>[
            Focus(focusNode: nodeA, child: const Text('a')),
            Focus(focusNode: nodeB, child: const Text('b')),
          ],
        ),
      ),
    );
    sendViewFocusEvent(tester, ViewFocusState.unfocused, ViewFocusDirection.undefined);
    await tester.pump();
  }

  setUp(() {
    dispatcher.answersFocusRequests = true;
    dispatcher.focusRequests.clear();
  });

  testWidgets('View keeps the focused child when the platform answers inside the request', (
    WidgetTester tester,
  ) async {
    await pumpUnfocusedView(tester);

    nodeB.requestFocus();
    await tester.pump();

    expect(dispatcher.focusRequests, hasLength(1));
    expect(nodeB.hasPrimaryFocus, isTrue);
    expect(nodeA.hasPrimaryFocus, isFalse);
  });

  testWidgets('View keeps the focused child when the platform answers after the request', (
    WidgetTester tester,
  ) async {
    await pumpUnfocusedView(tester);
    dispatcher.answersFocusRequests = false;

    nodeB.requestFocus();
    await tester.pump();
    expect(dispatcher.focusRequests, hasLength(1));

    sendViewFocusEvent(tester, ViewFocusState.focused, ViewFocusDirection.forward);
    await tester.pump();

    expect(nodeB.hasPrimaryFocus, isTrue);
    expect(nodeA.hasPrimaryFocus, isFalse);
  });

  testWidgets('View does not throw when the platform answers before the first layout', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/193287.
    final autofocusNode = FocusNode(debugLabel: 'autofocus');
    addTearDown(autofocusNode.dispose);
    sendViewFocusEvent(tester, ViewFocusState.unfocused, ViewFocusDirection.undefined);

    // At startup, a node takes focus after the first build and before the first
    // layout.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Focus(
          focusNode: autofocusNode,
          autofocus: true,
          child: const Column(
            children: <Widget>[
              Focus(child: Text('a')),
              Focus(child: Text('b')),
            ],
          ),
        ),
      ),
      phase: EnginePhase.build,
    );
    expect(dispatcher.focusRequests, hasLength(1));
    expect(tester.takeException(), isNull);

    await tester.pump();
    expect(autofocusNode.hasPrimaryFocus, isTrue);
  });

  testWidgets('View does not take an event after it was unfocused as the answer', (
    WidgetTester tester,
  ) async {
    await pumpUnfocusedView(tester);
    dispatcher.answersFocusRequests = false;

    nodeB.requestFocus();
    await tester.pump();
    expect(dispatcher.focusRequests, hasLength(1));

    // Focus leaves the view and comes back, in the same task.
    sendViewFocusEvent(tester, ViewFocusState.unfocused, ViewFocusDirection.undefined);
    sendViewFocusEvent(tester, ViewFocusState.focused, ViewFocusDirection.forward);
    await tester.pump();

    expect(nodeA.hasPrimaryFocus, isTrue);
  });

  testWidgets('View does not take an event after focus left it as the answer', (
    WidgetTester tester,
  ) async {
    await pumpUnfocusedView(tester);
    dispatcher.answersFocusRequests = false;

    nodeB.requestFocus();
    await tester.pump();
    expect(dispatcher.focusRequests, hasLength(1));

    // Focus leaves the view without a view focus event.
    FocusManager.instance.rootScope.requestScopeFocus();
    await tester.pump();

    sendViewFocusEvent(tester, ViewFocusState.focused, ViewFocusDirection.forward);
    await tester.pump();

    expect(nodeA.hasPrimaryFocus, isTrue);
  });
}

// Answers a view's focus request from inside requestViewFocusChange, the way
// the web engine does.
class _AnsweringPlatformDispatcher extends TestPlatformDispatcher {
  _AnsweringPlatformDispatcher({required super.platformDispatcher});

  bool answersFocusRequests = true;

  final List<ViewFocusEvent> focusRequests = <ViewFocusEvent>[];

  // Does not call super, which forwards the request to the real engine. On the
  // web, the engine would answer it too.
  @override
  void requestViewFocusChange({
    required int viewId,
    required ViewFocusState state,
    required ViewFocusDirection direction,
  }) {
    final event = ViewFocusEvent(viewId: viewId, state: state, direction: direction);
    focusRequests.add(event);
    if (answersFocusRequests) {
      notifyViewFocusChanged(event);
    }
  }
}

class _AnsweringBinding extends AutomatedTestWidgetsFlutterBinding {
  late final _AnsweringPlatformDispatcher _dispatcher = _AnsweringPlatformDispatcher(
    platformDispatcher: super.platformDispatcher,
  );

  @override
  _AnsweringPlatformDispatcher get platformDispatcher => _dispatcher;
}
