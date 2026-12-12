// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'button_tester.dart';
import 'semantics_tester.dart';
import 'utils.dart';

void main() {
  group(WidgetOrderTraversalPolicy, () {
    testWidgets('Find the initial focus if there is none yet.', (WidgetTester tester) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final GlobalKey key3 = GlobalKey(debugLabel: '3');
      final GlobalKey key4 = GlobalKey(debugLabel: '4');
      final GlobalKey key5 = GlobalKey(debugLabel: '5');
      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(),
          child: FocusScope(
            key: key1,
            child: Column(
              children: <Widget>[
                Focus(
                  key: key2,
                  child: SizedBox(key: key3, width: 100, height: 100),
                ),
                Focus(
                  key: key4,
                  child: SizedBox(key: key5, width: 100, height: 100),
                ),
              ],
            ),
          ),
        ),
      );

      final Element firstChild = tester.element(find.byKey(key3));
      final Element secondChild = tester.element(find.byKey(key5));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode secondFocusNode = Focus.of(secondChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;
      secondFocusNode.nextFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Find the initial focus if there is none yet and traversing backwards.', (
      WidgetTester tester,
    ) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final GlobalKey key3 = GlobalKey(debugLabel: '3');
      final GlobalKey key4 = GlobalKey(debugLabel: '4');
      final GlobalKey key5 = GlobalKey(debugLabel: '5');
      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(),
          child: FocusScope(
            key: key1,
            child: Column(
              children: <Widget>[
                Focus(
                  key: key2,
                  child: SizedBox(key: key3, width: 100, height: 100),
                ),
                Focus(
                  key: key4,
                  child: SizedBox(key: key5, width: 100, height: 100),
                ),
              ],
            ),
          ),
        ),
      );

      final Element firstChild = tester.element(find.byKey(key3));
      final Element secondChild = tester.element(find.byKey(key5));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode secondFocusNode = Focus.of(secondChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;

      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isFalse);

      secondFocusNode.previousFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('focus traversal should work case 1', (WidgetTester tester) async {
      final outer1 = FocusNode(debugLabel: 'outer1', skipTraversal: true);
      final outer2 = FocusNode(debugLabel: 'outer2', skipTraversal: true);
      final inner1 = FocusNode(debugLabel: 'inner1');
      final inner2 = FocusNode(debugLabel: 'inner2');
      addTearDown(() {
        outer1.dispose();
        outer2.dispose();
        inner1.dispose();
        inner2.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            child: Row(
              children: <Widget>[
                FocusScope(
                  child: Focus(
                    focusNode: outer1,
                    child: Focus(focusNode: inner1, child: const SizedBox(width: 10, height: 10)),
                  ),
                ),
                FocusScope(
                  child: Focus(
                    focusNode: outer2,
                    // Add a padding to ensure both Focus widgets have different
                    // sizes.
                    child: Padding(
                      padding: const EdgeInsets.all(5),
                      child: Focus(focusNode: inner2, child: const SizedBox(width: 10, height: 10)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(FocusManager.instance.primaryFocus, isNull);
      inner1.requestFocus();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, inner1);
      outer2.nextFocus();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, inner2);
    });

    testWidgets('focus traversal should work case 2', (WidgetTester tester) async {
      final outer1 = FocusNode(debugLabel: 'outer1', skipTraversal: true);
      final outer2 = FocusNode(debugLabel: 'outer2', skipTraversal: true);
      final inner1 = FocusNode(debugLabel: 'inner1');
      final inner2 = FocusNode(debugLabel: 'inner2');
      addTearDown(() {
        outer1.dispose();
        outer2.dispose();
        inner1.dispose();
        inner2.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            child: Row(
              children: <Widget>[
                FocusScope(
                  child: Focus(
                    focusNode: outer1,
                    child: Focus(focusNode: inner1, child: const SizedBox(width: 10, height: 10)),
                  ),
                ),
                FocusScope(
                  child: Focus(
                    focusNode: outer2,
                    child: Focus(focusNode: inner2, child: const SizedBox(width: 10, height: 10)),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(FocusManager.instance.primaryFocus, isNull);
      inner1.requestFocus();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, inner1);
      outer2.nextFocus();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, inner2);
    });

    testWidgets('Move focus to next node.', (WidgetTester tester) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final GlobalKey key3 = GlobalKey(debugLabel: '3');
      final GlobalKey key4 = GlobalKey(debugLabel: '4');
      final GlobalKey key5 = GlobalKey(debugLabel: '5');
      final GlobalKey key6 = GlobalKey(debugLabel: '6');
      bool? focus1;
      bool? focus2;
      bool? focus3;
      bool? focus5;
      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(),
          child: FocusScope(
            debugLabel: 'key1',
            key: key1,
            onFocusChange: (bool focus) => focus1 = focus,
            child: Column(
              children: <Widget>[
                FocusScope(
                  debugLabel: 'key2',
                  key: key2,
                  onFocusChange: (bool focus) => focus2 = focus,
                  child: Column(
                    children: <Widget>[
                      Focus(
                        debugLabel: 'key3',
                        key: key3,
                        onFocusChange: (bool focus) => focus3 = focus,
                        child: Container(key: key4),
                      ),
                      Focus(
                        debugLabel: 'key5',
                        key: key5,
                        onFocusChange: (bool focus) => focus5 = focus,
                        child: Container(key: key6),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final Element firstChild = tester.element(find.byKey(key4));
      final Element secondChild = tester.element(find.byKey(key6));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode secondFocusNode = Focus.of(secondChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;
      firstFocusNode.requestFocus();

      await tester.pump();

      expect(focus1, isTrue);
      expect(focus2, isTrue);
      expect(focus3, isTrue);
      expect(focus5, isNull);
      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);

      focus1 = null;
      focus2 = null;
      focus3 = null;
      focus5 = null;

      Focus.of(firstChild).nextFocus();

      await tester.pump();

      expect(focus1, isNull);
      expect(focus2, isNull);
      expect(focus3, isFalse);
      expect(focus5, isTrue);
      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);

      focus1 = null;
      focus2 = null;
      focus3 = null;
      focus5 = null;

      Focus.of(firstChild).nextFocus();

      await tester.pump();

      expect(focus1, isNull);
      expect(focus2, isNull);
      expect(focus3, isTrue);
      expect(focus5, isFalse);
      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);

      focus1 = null;
      focus2 = null;
      focus3 = null;
      focus5 = null;

      // Tests that can still move back to original node.
      Focus.of(firstChild).previousFocus();

      await tester.pump();

      expect(focus1, isNull);
      expect(focus2, isNull);
      expect(focus3, isFalse);
      expect(focus5, isTrue);
      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Move focus to previous node.', (WidgetTester tester) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final GlobalKey key3 = GlobalKey(debugLabel: '3');
      final GlobalKey key4 = GlobalKey(debugLabel: '4');
      final GlobalKey key5 = GlobalKey(debugLabel: '5');
      final GlobalKey key6 = GlobalKey(debugLabel: '6');
      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(),
          child: FocusScope(
            key: key1,
            child: Column(
              children: <Widget>[
                FocusScope(
                  key: key2,
                  child: Column(
                    children: <Widget>[
                      Focus(
                        key: key3,
                        child: Container(key: key4),
                      ),
                      Focus(
                        key: key5,
                        child: Container(key: key6),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final Element firstChild = tester.element(find.byKey(key4));
      final Element secondChild = tester.element(find.byKey(key6));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode secondFocusNode = Focus.of(secondChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;
      secondFocusNode.requestFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);

      Focus.of(firstChild).previousFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);

      Focus.of(firstChild).previousFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);

      // Tests that can still move back to original node.
      Focus.of(firstChild).nextFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Move focus to next/previous node while skipping nodes in policy', (
      WidgetTester tester,
    ) async {
      final nodes = List<FocusNode>.generate(
        7,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: SkipAllButFirstAndLastPolicy(),
          child: Column(
            children: List<Widget>.generate(
              nodes.length,
              (int index) => Focus(focusNode: nodes[index], child: const SizedBox()),
            ),
          ),
        ),
      );

      nodes[2].requestFocus();
      await tester.pump();

      expect(nodes[2].hasPrimaryFocus, isTrue);

      primaryFocus!.nextFocus();
      await tester.pump();

      expect(nodes[6].hasPrimaryFocus, isTrue);

      primaryFocus!.previousFocus();
      await tester.pump();

      expect(nodes[0].hasPrimaryFocus, isTrue);
    });

    testWidgets('Find the initial focus when a route is pushed or popped.', (
      WidgetTester tester,
    ) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final testNode1 = FocusNode(debugLabel: 'First Focus Node');
      addTearDown(testNode1.dispose);
      final testNode2 = FocusNode(debugLabel: 'Second Focus Node');
      addTearDown(testNode2.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: Center(
              child: Builder(
                builder: (BuildContext context) {
                  return TestButton(
                    key: key1,
                    focusNode: testNode1,
                    autofocus: true,
                    onPressed: () {
                      Navigator.of(context).push<void>(
                        PageRouteBuilder<void>(
                          pageBuilder:
                              (
                                BuildContext context,
                                Animation<double> animation,
                                Animation<double> secondaryAnimation,
                              ) {
                                return Center(
                                  child: TestButton(
                                    key: key2,
                                    focusNode: testNode2,
                                    autofocus: true,
                                    onPressed: () {
                                      Navigator.of(context).pop();
                                    },
                                    child: const Text('Go Back'),
                                  ),
                                );
                              },
                        ),
                      );
                    },
                    child: const Text('Go Forward'),
                  );
                },
              ),
            ),
          ),
        ),
      );

      final Element firstChild = tester.element(find.text('Go Forward'));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;
      await tester.pump();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);

      await tester.tap(find.text('Go Forward'));
      await tester.pumpAndSettle();

      final Element secondChild = tester.element(find.text('Go Back'));
      final FocusNode secondFocusNode = Focus.of(secondChild);

      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);

      await tester.tap(find.text('Go Back'));
      await tester.pumpAndSettle();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Custom requestFocusCallback gets called on the next/previous focus.', (
      WidgetTester tester,
    ) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final testNode1 = FocusNode(debugLabel: 'Focus Node');
      addTearDown(testNode1.dispose);
      var calledCallback = false;

      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(
            requestFocusCallback:
                (
                  FocusNode node, {
                  double? alignment,
                  ScrollPositionAlignmentPolicy? alignmentPolicy,
                  Curve? curve,
                  Duration? duration,
                }) {
                  calledCallback = true;
                },
          ),
          child: FocusScope(
            debugLabel: 'key1',
            child: Focus(key: key1, focusNode: testNode1, child: Container()),
          ),
        ),
      );

      final Element element = tester.element(find.byKey(key1));
      final FocusNode scope = FocusScope.of(element);
      scope.nextFocus();

      await tester.pump();

      expect(calledCallback, isTrue);

      calledCallback = false;

      scope.previousFocus();
      await tester.pump();

      expect(calledCallback, isTrue);
    });
  });

  testWidgets('Nested navigator does not trap focus', (WidgetTester tester) async {
    final node1 = FocusNode();
    addTearDown(node1.dispose);
    final node2 = FocusNode();
    addTearDown(node2.dispose);
    final node3 = FocusNode();
    addTearDown(node3.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: FocusScope(
            child: Column(
              children: <Widget>[
                Focus(focusNode: node1, child: const SizedBox.square(dimension: 100.0)),
                SizedBox.square(
                  dimension: 100.0,
                  child: Navigator(
                    pages: <Page<void>>[
                      TestPage<void>(
                        child: Focus(
                          focusNode: node2,
                          child: const SizedBox.square(dimension: 100.0),
                        ),
                      ),
                    ],
                    onPopPage: (_, _) => false,
                  ),
                ),
                Focus(focusNode: node3, child: const SizedBox(width: 100, height: 100)),
              ],
            ),
          ),
        ),
      ),
    );

    node1.requestFocus();
    await tester.pump();

    expect(node1.hasFocus, isTrue);
    expect(node2.hasFocus, isFalse);
    expect(node3.hasFocus, isFalse);

    node1.nextFocus();
    await tester.pump();
    expect(node1.hasFocus, isFalse);
    expect(node2.hasFocus, isTrue);
    expect(node3.hasFocus, isFalse);

    node2.nextFocus();
    await tester.pump();
    expect(node1.hasFocus, isFalse);
    expect(node2.hasFocus, isFalse);
    expect(node3.hasFocus, isTrue);

    node3.nextFocus();
    await tester.pump();
    expect(node1.hasFocus, isTrue);
    expect(node2.hasFocus, isFalse);
    expect(node3.hasFocus, isFalse);

    node1.previousFocus();
    await tester.pump();
    expect(node1.hasFocus, isFalse);
    expect(node2.hasFocus, isFalse);
    expect(node3.hasFocus, isTrue);

    node3.previousFocus();
    await tester.pump();
    expect(node1.hasFocus, isFalse);
    expect(node2.hasFocus, isTrue);
    expect(node3.hasFocus, isFalse);

    node2.previousFocus();
    await tester.pump();
    expect(node1.hasFocus, isTrue);
    expect(node2.hasFocus, isFalse);
    expect(node3.hasFocus, isFalse);
  });

  group(ReadingOrderTraversalPolicy, () {
    testWidgets('Find the initial focus if there is none yet.', (WidgetTester tester) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final GlobalKey key3 = GlobalKey(debugLabel: '3');
      final GlobalKey key4 = GlobalKey(debugLabel: '4');
      final GlobalKey key5 = GlobalKey(debugLabel: '5');
      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: FocusScope(
            key: key1,
            child: Column(
              children: <Widget>[
                Focus(
                  key: key2,
                  child: SizedBox(key: key3, width: 100, height: 100),
                ),
                Focus(
                  key: key4,
                  child: SizedBox(key: key5, width: 100, height: 100),
                ),
              ],
            ),
          ),
        ),
      );

      final Element firstChild = tester.element(find.byKey(key3));
      final Element secondChild = tester.element(find.byKey(key5));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode secondFocusNode = Focus.of(secondChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;
      secondFocusNode.nextFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Move reading focus to next node.', (WidgetTester tester) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final GlobalKey key3 = GlobalKey(debugLabel: '3');
      final GlobalKey key4 = GlobalKey(debugLabel: '4');
      final GlobalKey key5 = GlobalKey(debugLabel: '5');
      final GlobalKey key6 = GlobalKey(debugLabel: '6');
      bool? focus1;
      bool? focus2;
      bool? focus3;
      bool? focus5;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: FocusScope(
              debugLabel: 'key1',
              key: key1,
              onFocusChange: (bool focus) => focus1 = focus,
              child: Column(
                children: <Widget>[
                  FocusScope(
                    debugLabel: 'key2',
                    key: key2,
                    onFocusChange: (bool focus) => focus2 = focus,
                    child: Row(
                      children: <Widget>[
                        Focus(
                          debugLabel: 'key3',
                          key: key3,
                          onFocusChange: (bool focus) => focus3 = focus,
                          child: Container(key: key4),
                        ),
                        Focus(
                          debugLabel: 'key5',
                          key: key5,
                          onFocusChange: (bool focus) => focus5 = focus,
                          child: Container(key: key6),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      void clear() {
        focus1 = null;
        focus2 = null;
        focus3 = null;
        focus5 = null;
      }

      final Element firstChild = tester.element(find.byKey(key4));
      final Element secondChild = tester.element(find.byKey(key6));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode secondFocusNode = Focus.of(secondChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;
      firstFocusNode.requestFocus();

      await tester.pump();

      expect(focus1, isTrue);
      expect(focus2, isTrue);
      expect(focus3, isTrue);
      expect(focus5, isNull);
      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
      clear();

      Focus.of(firstChild).nextFocus();

      await tester.pump();

      expect(focus1, isNull);
      expect(focus2, isNull);
      expect(focus3, isFalse);
      expect(focus5, isTrue);
      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);
      clear();

      Focus.of(firstChild).nextFocus();

      await tester.pump();

      expect(focus1, isNull);
      expect(focus2, isNull);
      expect(focus3, isTrue);
      expect(focus5, isFalse);
      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
      clear();

      // Tests that can still move back to original node.
      Focus.of(firstChild).previousFocus();

      await tester.pump();

      expect(focus1, isNull);
      expect(focus2, isNull);
      expect(focus3, isFalse);
      expect(focus5, isTrue);
      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Requesting nextFocus on node focuses its descendant', (WidgetTester tester) async {
      for (final canRequestFocus in <bool>{true, false}) {
        final node1 = FocusNode();
        final node2 = FocusNode();
        addTearDown(() {
          node1.dispose();
          node2.dispose();
        });
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FocusTraversalGroup(
              policy: ReadingOrderTraversalPolicy(),
              child: FocusScope(
                child: Focus(
                  focusNode: node1,
                  canRequestFocus: canRequestFocus,
                  child: Focus(focusNode: node2, child: Container()),
                ),
              ),
            ),
          ),
        );

        final bool didFindNode = node1.nextFocus();
        await tester.pump();
        expect(didFindNode, isTrue);
        if (canRequestFocus) {
          expect(node1.hasPrimaryFocus, isTrue);
          expect(node2.hasPrimaryFocus, isFalse);
        } else {
          expect(node1.hasPrimaryFocus, isFalse);
          expect(node2.hasPrimaryFocus, isTrue);
        }
      }
    });

    testWidgets('Move reading focus to previous node.', (WidgetTester tester) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final GlobalKey key3 = GlobalKey(debugLabel: '3');
      final GlobalKey key4 = GlobalKey(debugLabel: '4');
      final GlobalKey key5 = GlobalKey(debugLabel: '5');
      final GlobalKey key6 = GlobalKey(debugLabel: '6');
      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: FocusScope(
            key: key1,
            child: Column(
              children: <Widget>[
                FocusScope(
                  key: key2,
                  child: Column(
                    children: <Widget>[
                      Focus(
                        key: key3,
                        child: Container(key: key4),
                      ),
                      Focus(
                        key: key5,
                        child: Container(key: key6),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final Element firstChild = tester.element(find.byKey(key4));
      final Element secondChild = tester.element(find.byKey(key6));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode secondFocusNode = Focus.of(secondChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;
      secondFocusNode.requestFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);

      Focus.of(firstChild).previousFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);

      Focus.of(firstChild).previousFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);

      // Tests that can still move back to original node.
      Focus.of(firstChild).nextFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(secondFocusNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Focus order is correct in the presence of different directionalities.', (
      WidgetTester tester,
    ) async {
      const nodeCount = 10;
      final scopeNode = FocusScopeNode();
      addTearDown(scopeNode.dispose);
      final nodes = List<FocusNode>.generate(
        nodeCount,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      Widget buildTest(TextDirection topDirection) {
        return Directionality(
          textDirection: topDirection,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: FocusScope(
              node: scopeNode,
              child: Column(
                children: <Widget>[
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Row(
                      children: <Widget>[
                        Focus(focusNode: nodes[0], child: const SizedBox(width: 10, height: 10)),
                        Focus(focusNode: nodes[1], child: const SizedBox(width: 10, height: 10)),
                        Focus(focusNode: nodes[2], child: const SizedBox(width: 10, height: 10)),
                      ],
                    ),
                  ),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Row(
                      children: <Widget>[
                        Directionality(
                          textDirection: TextDirection.rtl,
                          child: Focus(
                            focusNode: nodes[3],
                            child: const SizedBox(width: 10, height: 10),
                          ),
                        ),
                        Directionality(
                          textDirection: TextDirection.rtl,
                          child: Focus(
                            focusNode: nodes[4],
                            child: const SizedBox(width: 10, height: 10),
                          ),
                        ),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Focus(
                            focusNode: nodes[5],
                            child: const SizedBox(width: 10, height: 10),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    children: <Widget>[
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Focus(
                          focusNode: nodes[6],
                          child: const SizedBox(width: 10, height: 10),
                        ),
                      ),
                      Directionality(
                        textDirection: TextDirection.rtl,
                        child: Focus(
                          focusNode: nodes[7],
                          child: const SizedBox(width: 10, height: 10),
                        ),
                      ),
                      Directionality(
                        textDirection: TextDirection.rtl,
                        child: Focus(
                          focusNode: nodes[8],
                          child: const SizedBox(width: 10, height: 10),
                        ),
                      ),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Focus(
                          focusNode: nodes[9],
                          child: const SizedBox(width: 10, height: 10),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildTest(TextDirection.rtl));

      // The last four *are* correct: the Row is sensitive to the directionality
      // too, so it swaps the positions of 7 and 8.
      final order = <int>[];
      for (var i = 0; i < nodeCount; ++i) {
        nodes.first.nextFocus();
        await tester.pump();
        order.add(nodes.indexOf(primaryFocus!));
      }
      expect(order, orderedEquals(<int>[0, 1, 2, 4, 3, 5, 6, 7, 8, 9]));

      await tester.pumpWidget(buildTest(TextDirection.ltr));

      order.clear();
      for (var i = 0; i < nodeCount; ++i) {
        nodes.first.nextFocus();
        await tester.pump();
        order.add(nodes.indexOf(primaryFocus!));
      }
      expect(order, orderedEquals(<int>[0, 1, 2, 4, 3, 5, 6, 8, 7, 9]));
    });

    testWidgets('Focus order is reading order regardless of widget order, even when overlapping.', (
      WidgetTester tester,
    ) async {
      const nodeCount = 10;
      final nodes = List<FocusNode>.generate(
        nodeCount,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.rtl,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: Stack(
              alignment: Alignment.topLeft,
              children: List<Widget>.generate(nodeCount, (int index) {
                // Boxes that all have the same upper left origin corner.
                return Focus(
                  focusNode: nodes[index],
                  child: SizedBox(width: 10.0 * (index + 1), height: 10.0 * (index + 1)),
                );
              }),
            ),
          ),
        ),
      );

      final order = <int>[];
      for (var i = 0; i < nodeCount; ++i) {
        nodes.first.nextFocus();
        await tester.pump();
        order.add(nodes.indexOf(primaryFocus!));
      }
      expect(order, orderedEquals(<int>[9, 8, 7, 6, 5, 4, 3, 2, 1, 0]));

      // Concentric boxes.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.rtl,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: Stack(
              alignment: Alignment.center,
              children: List<Widget>.generate(nodeCount, (int index) {
                return Focus(
                  focusNode: nodes[index],
                  child: SizedBox(width: 10.0 * (index + 1), height: 10.0 * (index + 1)),
                );
              }),
            ),
          ),
        ),
      );

      order.clear();
      for (var i = 0; i < nodeCount; ++i) {
        nodes.first.nextFocus();
        await tester.pump();
        order.add(nodes.indexOf(primaryFocus!));
      }
      expect(order, orderedEquals(<int>[9, 8, 7, 6, 5, 4, 3, 2, 1, 0]));

      // Stacked (vertically) and centered (horizontally, on each other)
      // widgets, not overlapping.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.rtl,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: Stack(
              alignment: Alignment.center,
              children: List<Widget>.generate(nodeCount, (int index) {
                return Positioned(
                  top: 5.0 * index * (index + 1),
                  left: 5.0 * (9 - index),
                  child: Focus(
                    focusNode: nodes[index],
                    child: Container(
                      decoration: BoxDecoration(border: Border.all()),
                      width: 10.0 * (index + 1),
                      height: 10.0 * (index + 1),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      );

      order.clear();
      for (var i = 0; i < nodeCount; ++i) {
        nodes.first.nextFocus();
        await tester.pump();
        order.add(nodes.indexOf(primaryFocus!));
      }
      expect(order, orderedEquals(<int>[1, 2, 3, 4, 5, 6, 7, 8, 9, 0]));
    });

    testWidgets('Custom requestFocusCallback gets called on the next/previous focus.', (
      WidgetTester tester,
    ) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final testNode1 = FocusNode(debugLabel: 'Focus Node');
      addTearDown(testNode1.dispose);
      var calledCallback = false;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(
              requestFocusCallback:
                  (
                    FocusNode node, {
                    double? alignment,
                    ScrollPositionAlignmentPolicy? alignmentPolicy,
                    Curve? curve,
                    Duration? duration,
                  }) {
                    calledCallback = true;
                  },
            ),
            child: FocusScope(
              debugLabel: 'key1',
              child: Focus(key: key1, focusNode: testNode1, child: Container()),
            ),
          ),
        ),
      );

      final Element element = tester.element(find.byKey(key1));
      final FocusNode scope = FocusScope.of(element);
      scope.nextFocus();

      await tester.pump();

      expect(calledCallback, isTrue);

      calledCallback = false;

      scope.previousFocus();
      await tester.pump();

      expect(calledCallback, isTrue);
    });

    testWidgets(
      'Tab traversal scrolls a lazy scrollable to reveal items that are not built yet.',
      (WidgetTester tester) async {
        // Regression test for https://github.com/flutter/flutter/issues/91743.
        const itemCount = 20;
        final nodes = List<FocusNode>.generate(
          itemCount,
          (int index) => FocusNode(debugLabel: 'Item $index'),
        );
        addTearDown(() {
          for (final node in nodes) {
            node.dispose();
          }
        });
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          TestWidgetsApp(
            home: Center(
              child: SizedBox(
                height: 300,
                width: 200,
                child: ListView.builder(
                  controller: controller,
                  // Without a cache extent, only the items that are visible in
                  // the viewport are built, so the focus tree has no node after
                  // the last visible item.
                  cacheExtent: 0,
                  itemExtent: 100,
                  itemCount: itemCount,
                  itemBuilder: (BuildContext context, int index) {
                    return Focus(focusNode: nodes[index], child: const SizedBox.expand());
                  },
                ),
              ),
            ),
          ),
        );

        nodes[0].requestFocus();
        await tester.pump();
        expect(nodes[0].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));

        // Tab forward through more items than fit in the viewport.
        for (var index = 1; index <= 8; index += 1) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          expect(nodes[index].hasPrimaryFocus, isTrue, reason: 'Item $index is not focused');
        }
        expect(controller.offset, greaterThan(0.0));

        // Tab backwards all the way to the first item.
        for (var index = 7; index >= 0; index -= 1) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pumpAndSettle();
          expect(nodes[index].hasPrimaryFocus, isTrue, reason: 'Item $index is not focused');
        }
        expect(controller.offset, equals(0.0));
      },
      variant: KeySimulatorTransitModeVariant.all(),
    );

    testWidgets('Stop edge leaves the key unhandled when no focusable child follows', (
      WidgetTester tester,
    ) async {
      final scope = FocusScopeNode(traversalEdgeBehavior: TraversalEdgeBehavior.stop);
      final node = FocusNode();
      final controller = ScrollController();
      addTearDown(scope.dispose);
      addTearDown(node.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            node: scope,
            child: Center(
              child: SizedBox(
                height: 300,
                child: SingleChildScrollView(
                  controller: controller,
                  child: Column(
                    children: <Widget>[
                      const SizedBox(height: 200),
                      Focus(focusNode: node, child: const SizedBox(height: 100)),
                      const SizedBox(height: 1000),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      node.requestFocus();
      await tester.pump();
      expect(node.nextFocus(), isFalse);
      expect(controller.offset, 0);
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.tab), isFalse);
      await tester.pumpAndSettle();
      expect(node.hasPrimaryFocus, isTrue);
      expect(controller.offset, 0);
    });

    testWidgets('Tab traversal crosses multiple screens without focusable items', (
      WidgetTester tester,
    ) async {
      final nodes = List<FocusNode>.generate(2, (int index) => FocusNode());
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              width: 200,
              child: ListView.builder(
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 12,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 2 || index == 10) {
                    return Focus(
                      focusNode: nodes[index == 2 ? 0 : 1],
                      child: const SizedBox.expand(),
                    );
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      nodes[0].requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(nodes[1].hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan tolerates a policy filtering every visible candidate', (
      WidgetTester tester,
    ) async {
      final scope = FocusScopeNode();
      final origin = FocusNode(debugLabel: 'origin');
      final target = FocusNode(debugLabel: 'filtered');
      final controller = ScrollController();
      addTearDown(scope.dispose);
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusTraversalGroup(
            policy: _FilterCandidatePolicy(),
            child: FocusScope(
              node: scope,
              child: Center(
                child: SizedBox(
                  height: 300,
                  child: ListView.builder(
                    controller: controller,
                    cacheExtent: 0,
                    itemExtent: 100,
                    itemBuilder: (BuildContext context, int index) {
                      if (index == 2 || index == 5) {
                        return Focus(
                          focusNode: index == 2 ? origin : target,
                          child: const SizedBox.expand(),
                        );
                      }
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(scope.hasPrimaryFocus, isTrue);
      expect(target.hasFocus, isFalse);
      expect(controller.offset, greaterThan(0));
    });

    testWidgets('Sparse scan does not interrupt a pending scroll gesture', (
      WidgetTester tester,
    ) async {
      final origin = FocusNode();
      final target = FocusNode();
      final controller = ScrollController();
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                controller: controller,
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 15,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 2 || index == 10) {
                    return Focus(
                      focusNode: index == 2 ? origin : target,
                      child: const SizedBox.expand(),
                    );
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      final TestGesture gesture = await tester.startGesture(
        tester.getCenter(find.byType(ListView)),
      );
      await tester.pump();
      origin.nextFocus();
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      expect(target.hasFocus, isFalse);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(origin.nextFocus(), isTrue);
      final TestGesture competing = await tester.startGesture(
        tester.getCenter(find.byType(ListView)),
      );
      await tester.pumpAndSettle();
      expect(controller.offset, 200);
      expect(target.hasFocus, isFalse);
      await competing.up();
    });

    testWidgets('Sparse scan works when the list has a different traversal group', (
      WidgetTester tester,
    ) async {
      final scope = FocusScopeNode();
      final origin = FocusNode();
      final target = FocusNode();
      addTearDown(scope.dispose);
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            node: scope,
            child: FocusTraversalGroup(
              policy: WidgetOrderTraversalPolicy(),
              child: Center(
                child: SizedBox(
                  height: 300,
                  child: ListView.builder(
                    cacheExtent: 0,
                    itemExtent: 100,
                    itemCount: 24,
                    itemBuilder: (BuildContext context, int index) {
                      if (index == 2 || index == 19) {
                        return Focus(
                          focusNode: index == 2 ? origin : target,
                          child: const SizedBox.expand(),
                        );
                      }
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(scope.hasPrimaryFocus, isTrue);
      expect(scope.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(target.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan finds a focusable item taller than the viewport', (
      WidgetTester tester,
    ) async {
      final origin = FocusNode();
      final target = FocusNode();
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView(
                cacheExtent: 0,
                children: <Widget>[
                  const SizedBox(height: 200),
                  Focus(focusNode: origin, child: const SizedBox(height: 100)),
                  const SizedBox(height: 250),
                  Focus(focusNode: target, child: const SizedBox(height: 350)),
                  const SizedBox(height: 400),
                ],
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(target.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan cancels when the scrollable moves to another scope', (
      WidgetTester tester,
    ) async {
      final firstScope = FocusScopeNode();
      final secondScope = FocusScopeNode();
      final origin = FocusNode();
      final target = FocusNode();
      final controller = ScrollController();
      final GlobalKey listKey = GlobalKey();
      addTearDown(firstScope.dispose);
      addTearDown(secondScope.dispose);
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      addTearDown(controller.dispose);
      Widget buildApp(bool moved) {
        final Widget list = ListView.builder(
          key: listKey,
          controller: controller,
          cacheExtent: 0,
          itemExtent: 100,
          itemCount: 15,
          itemBuilder: (BuildContext context, int index) {
            if (index == 2 || index == 10) {
              return Focus(focusNode: index == 2 ? origin : target, child: const SizedBox.expand());
            }
            return const SizedBox.expand();
          },
        );
        return TestWidgetsApp(
          home: Column(
            children: <Widget>[
              FocusScope(
                node: firstScope,
                child: SizedBox(height: 300, child: moved ? const SizedBox() : list),
              ),
              FocusScope(
                node: secondScope,
                child: SizedBox(height: 300, child: moved ? list : const SizedBox()),
              ),
            ],
          ),
        );
      }

      await tester.pumpWidget(buildApp(false));
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpWidget(buildApp(true));
      await tester.pumpAndSettle();
      expect(target.hasFocus, isFalse);
      expect(controller.offset, 200);
    });

    testWidgets('Sparse scan cancels on reentrant scrolling even when offset returns', (
      WidgetTester tester,
    ) async {
      final origin = FocusNode();
      final target = FocusNode();
      final controller = ScrollController();
      var redirected = false;
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      addTearDown(controller.dispose);
      controller.addListener(() {
        if (!redirected && controller.offset == 200) {
          redirected = true;
          controller.jumpTo(400);
          controller.jumpTo(200);
        }
      });
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                controller: controller,
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 15,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 2 || index == 10) {
                    return Focus(
                      focusNode: index == 2 ? origin : target,
                      child: const SizedBox.expand(),
                    );
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(controller.offset, 200);
      expect(target.hasFocus, isFalse);
    });

    for (final behavior in <TraversalEdgeBehavior>[
      TraversalEdgeBehavior.stop,
      TraversalEdgeBehavior.leaveFlutterView,
    ]) {
      testWidgets('Paused sparse scan honors a changed $behavior edge', (
        WidgetTester tester,
      ) async {
        final scope = FocusScopeNode();
        final origin = FocusNode();
        final controller = ScrollController();
        addTearDown(scope.dispose);
        addTearDown(origin.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          TestWidgetsApp(
            home: FocusScope(
              node: scope,
              child: Center(
                child: SizedBox(
                  height: 300,
                  child: ListView.builder(
                    controller: controller,
                    cacheExtent: 0,
                    itemExtent: 100,
                    itemBuilder: (BuildContext context, int index) => index == 2
                        ? Focus(focusNode: origin, child: const SizedBox.expand())
                        : const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        );
        origin.requestFocus();
        await tester.pump();
        expect(origin.nextFocus(), isTrue);
        await tester.pumpAndSettle();
        final double pausedOffset = controller.offset;
        scope.traversalEdgeBehavior = behavior;
        expect(await tester.sendKeyEvent(LogicalKeyboardKey.tab), isFalse);
        await tester.pumpAndSettle();
        expect(controller.offset, pausedOffset);
      });
    }

    testWidgets('Sparse scan respects a reentrant scroll controller listener', (
      WidgetTester tester,
    ) async {
      final origin = FocusNode();
      final target = FocusNode();
      final controller = ScrollController();
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      addTearDown(controller.dispose);
      controller.addListener(() {
        if (controller.offset == 200) {
          controller.jumpTo(400);
        }
      });
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                controller: controller,
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 15,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 2 || index == 10) {
                    return Focus(
                      focusNode: index == 2 ? origin : target,
                      child: const SizedBox.expand(),
                    );
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(controller.offset, 400);
      expect(target.hasFocus, isFalse);
    });

    for (final reverse in <bool>[false, true]) {
      testWidgets('Sparse horizontal RTL traversal, reverse=$reverse', (WidgetTester tester) async {
        final origin = FocusNode();
        final target = FocusNode();
        addTearDown(origin.dispose);
        addTearDown(target.dispose);
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Center(
                child: SizedBox(
                  width: 300,
                  height: 100,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    reverse: reverse,
                    cacheExtent: 0,
                    itemExtent: 100,
                    itemCount: 12,
                    itemBuilder: (BuildContext context, int index) {
                      if (index == 2 || index == 9) {
                        return Focus(
                          focusNode: index == 2 ? origin : target,
                          child: const SizedBox.expand(),
                        );
                      }
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        origin.requestFocus();
        await tester.pump();
        expect(reverse ? origin.previousFocus() : origin.nextFocus(), isTrue);
        await tester.pumpAndSettle();
        expect(target.hasPrimaryFocus, isTrue);
      });
    }

    testWidgets('Sparse backward scan follows reverse horizontal reading order', (
      WidgetTester tester,
    ) async {
      final origin = FocusNode();
      final target = FocusNode();
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              width: 300,
              height: 100,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                reverse: true,
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 12,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 2 || index == 9) {
                    return Focus(
                      focusNode: index == 2 ? origin : target,
                      child: const SizedBox.expand(),
                    );
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.previousFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(target.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan cancels a stale external fallback after reordering', (
      WidgetTester tester,
    ) async {
      final scope = FocusScopeNode();
      final origin = FocusNode();
      final first = FocusNode();
      final second = FocusNode();
      final controller = ScrollController();
      final policy = ReadingOrderTraversalPolicy();
      addTearDown(scope.dispose);
      addTearDown(origin.dispose);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      addTearDown(controller.dispose);
      Widget buildApp(bool reorder) {
        final firstButton = Focus(
          key: const ValueKey<String>('first'),
          focusNode: first,
          child: const SizedBox(height: 50),
        );
        final secondButton = Focus(
          key: const ValueKey<String>('second'),
          focusNode: second,
          child: const SizedBox(height: 50),
        );
        return TestWidgetsApp(
          home: FocusTraversalGroup(
            policy: policy,
            child: FocusScope(
              node: scope,
              child: Center(
                child: SizedBox(
                  height: 400,
                  child: Column(
                    children: <Widget>[
                      SizedBox(
                        height: 300,
                        child: ListView.builder(
                          controller: controller,
                          cacheExtent: 0,
                          itemExtent: 100,
                          itemCount: 10,
                          itemBuilder: (BuildContext context, int index) => index == 2
                              ? Focus(focusNode: origin, child: const SizedBox.expand())
                              : const SizedBox.expand(),
                        ),
                      ),
                      if (reorder) secondButton,
                      firstButton,
                      if (!reorder) secondButton,
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildApp(false));
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpWidget(buildApp(true));
      await tester.pumpAndSettle();
      expect(controller.offset, 700);
      expect(first.hasFocus, isFalse);
      expect(second.hasFocus, isFalse);
      expect(scope.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan cancels a stale external fallback after insertion', (
      WidgetTester tester,
    ) async {
      final scope = FocusScopeNode();
      final origin = FocusNode();
      final inserted = FocusNode();
      final outside = FocusNode();
      final controller = ScrollController();
      final policy = WidgetOrderTraversalPolicy();
      addTearDown(scope.dispose);
      addTearDown(origin.dispose);
      addTearDown(inserted.dispose);
      addTearDown(outside.dispose);
      addTearDown(controller.dispose);
      Widget buildApp(bool insert) {
        return TestWidgetsApp(
          home: FocusTraversalGroup(
            policy: policy,
            child: FocusScope(
              node: scope,
              child: Center(
                child: SizedBox(
                  height: 400,
                  child: Column(
                    children: <Widget>[
                      SizedBox(
                        height: 300,
                        child: ListView.builder(
                          controller: controller,
                          cacheExtent: 0,
                          itemExtent: 100,
                          itemCount: 10,
                          itemBuilder: (BuildContext context, int index) => index == 2
                              ? Focus(focusNode: origin, child: const SizedBox.expand())
                              : const SizedBox.expand(),
                        ),
                      ),
                      if (insert)
                        Focus(
                          key: const ValueKey<String>('inserted'),
                          focusNode: inserted,
                          child: const SizedBox(height: 50),
                        ),
                      Focus(
                        key: const ValueKey<String>('outside'),
                        focusNode: outside,
                        child: const SizedBox(height: 50),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildApp(false));
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpWidget(buildApp(true));
      await tester.pumpAndSettle();
      expect(
        controller.offset,
        700,
        reason:
            'outside=${outside.hasFocus}, inserted=${inserted.hasFocus}, scope=${scope.hasPrimaryFocus}',
      );
      expect(outside.hasFocus, isFalse);
      expect(inserted.hasFocus, isFalse);
      expect(scope.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan falls back to the following external button at the list end', (
      WidgetTester tester,
    ) async {
      final origin = FocusNode();
      final outside = FocusNode();
      addTearDown(origin.dispose);
      addTearDown(outside.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 350,
              child: Column(
                children: <Widget>[
                  SizedBox(
                    height: 300,
                    child: ListView.builder(
                      cacheExtent: 0,
                      itemExtent: 100,
                      itemCount: 10,
                      itemBuilder: (BuildContext context, int index) => index == 2
                          ? Focus(focusNode: origin, child: const SizedBox.expand())
                          : const SizedBox.expand(),
                    ),
                  ),
                  Focus(focusNode: outside, child: const SizedBox(height: 50)),
                ],
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(outside.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse list traversal does not skip to a following external button', (
      WidgetTester tester,
    ) async {
      final origin = FocusNode();
      final target = FocusNode();
      final outside = FocusNode();
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      addTearDown(outside.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 350,
              child: Column(
                children: <Widget>[
                  SizedBox(
                    height: 300,
                    child: ListView.builder(
                      cacheExtent: 0,
                      itemExtent: 100,
                      itemCount: 10,
                      itemBuilder: (BuildContext context, int index) {
                        if (index == 2 || index == 5) {
                          return Focus(
                            focusNode: index == 2 ? origin : target,
                            child: const SizedBox.expand(),
                          );
                        }
                        return const SizedBox.expand();
                      },
                    ),
                  ),
                  Focus(focusNode: outside, child: const SizedBox(height: 50)),
                ],
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(target.hasPrimaryFocus, isTrue);
      expect(outside.hasFocus, isFalse);
    });

    testWidgets('Sparse backward scan follows reverse list direction', (WidgetTester tester) async {
      final origin = FocusNode();
      final target = FocusNode();
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                reverse: true,
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 12,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 2 || index == 9) {
                    return Focus(
                      focusNode: index == 2 ? origin : target,
                      child: const SizedBox.expand(),
                    );
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.previousFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(target.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan reaches a child inside a skipped focus scope', (
      WidgetTester tester,
    ) async {
      final origin = FocusNode();
      final target = FocusNode();
      final inner = FocusScopeNode(skipTraversal: true);
      addTearDown(origin.dispose);
      addTearDown(target.dispose);
      addTearDown(inner.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            child: Center(
              child: SizedBox(
                height: 300,
                child: ListView.builder(
                  cacheExtent: 0,
                  itemExtent: 100,
                  itemCount: 10,
                  itemBuilder: (BuildContext context, int index) {
                    if (index == 2) {
                      return Focus(focusNode: origin, child: const SizedBox.expand());
                    }
                    if (index == 5) {
                      return FocusScope(
                        node: inner,
                        child: Focus(focusNode: target, child: const SizedBox.expand()),
                      );
                    }
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(target.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan respects nested traversal groups', (WidgetTester tester) async {
      final origin = FocusNode();
      final first = FocusNode();
      final second = FocusNode();
      addTearDown(origin.dispose);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusTraversalGroup(
            policy: OrderedTraversalPolicy(),
            child: FocusScope(
              child: Center(
                child: SizedBox(
                  height: 300,
                  child: ListView.builder(
                    cacheExtent: 0,
                    itemExtent: 100,
                    itemCount: 8,
                    itemBuilder: (BuildContext context, int index) {
                      if (index == 2) {
                        return FocusTraversalOrder(
                          order: const NumericFocusOrder(10),
                          child: Focus(focusNode: origin, child: const SizedBox.expand()),
                        );
                      }
                      if (index == 3) {
                        return FocusTraversalOrder(
                          order: const NumericFocusOrder(20),
                          child: FocusTraversalGroup(
                            policy: WidgetOrderTraversalPolicy(),
                            child: Column(
                              verticalDirection: VerticalDirection.up,
                              children: <Widget>[
                                Focus(focusNode: first, child: const SizedBox(height: 50)),
                                Focus(focusNode: second, child: const SizedBox(height: 50)),
                              ],
                            ),
                          ),
                        );
                      }
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(first.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan orders visible candidates using the traversal policy', (
      WidgetTester tester,
    ) async {
      final nodes = List<FocusNode>.generate(3, (int index) => FocusNode());
      for (final node in nodes) {
        addTearDown(node.dispose);
      }
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusTraversalGroup(
            policy: OrderedTraversalPolicy(),
            child: FocusScope(
              child: Center(
                child: SizedBox(
                  height: 300,
                  child: ListView.builder(
                    cacheExtent: 0,
                    itemExtent: 100,
                    itemCount: 10,
                    itemBuilder: (BuildContext context, int index) {
                      if (index < 2 || index > 4) {
                        return const SizedBox.expand();
                      }
                      final int nodeIndex = index - 2;
                      return FocusTraversalOrder(
                        order: NumericFocusOrder(<double>[10, 100, 11][nodeIndex]),
                        child: Focus(focusNode: nodes[nodeIndex], child: const SizedBox.expand()),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      nodes[0].requestFocus();
      await tester.pump();
      expect(nodes[0].nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(nodes[2].hasPrimaryFocus, isTrue);
    });

    for (final (bool externalFallback, bool sparse) in <(bool, bool)>[
      (false, false),
      (false, true),
      (true, false),
      (true, true),
    ]) {
      testWidgets(
        'Sparse ordered scan respects origin and fallback, external=$externalFallback sparse=$sparse',
        (WidgetTester tester) async {
          final origin = FocusNode();
          final earlier = FocusNode();
          final later = FocusNode();
          final fallback = FocusNode();
          for (final node in <FocusNode>[origin, earlier, later, fallback]) {
            addTearDown(node.dispose);
          }
          await tester.pumpWidget(
            TestWidgetsApp(
              home: FocusTraversalGroup(
                policy: OrderedTraversalPolicy(),
                child: FocusScope(
                  child: Column(
                    children: <Widget>[
                      SizedBox(
                        height: 300,
                        child: ListView.builder(
                          cacheExtent: 0,
                          itemExtent: 100,
                          itemCount: 8,
                          itemBuilder: (BuildContext context, int index) {
                            final FocusNode? node = index == 2
                                ? origin
                                : index == (sparse ? 5 : 3)
                                ? earlier
                                : index == (sparse ? 6 : 4)
                                ? later
                                : null;
                            if (node == null) {
                              return const SizedBox.expand();
                            }
                            final double order = identical(node, origin)
                                ? 10
                                : identical(node, earlier)
                                ? (externalFallback ? 100 : 1)
                                : 20;
                            return FocusTraversalOrder(
                              order: NumericFocusOrder(order),
                              child: Focus(focusNode: node, child: const SizedBox.expand()),
                            );
                          },
                        ),
                      ),
                      if (externalFallback)
                        FocusTraversalOrder(
                          order: const NumericFocusOrder(11),
                          child: Focus(focusNode: fallback, child: const SizedBox(height: 50)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
          origin.requestFocus();
          await tester.pump();
          expect(origin.nextFocus(), isTrue);
          await tester.pumpAndSettle();
          expect((externalFallback ? fallback : later).hasPrimaryFocus, isTrue);
        },
      );
    }

    testWidgets('Pending sparse scan replays repeated Tab actions', (WidgetTester tester) async {
      final nodes = List<FocusNode>.generate(3, (_) => FocusNode());
      for (final node in nodes) {
        addTearDown(node.dispose);
      }
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 8,
                itemBuilder: (BuildContext context, int index) => index >= 2 && index <= 4
                    ? Focus(focusNode: nodes[index - 2], child: const SizedBox.expand())
                    : const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      nodes[0].requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(nodes[2].hasPrimaryFocus, isTrue);
    });

    testWidgets('Queued sparse traversal stays bounded on an infinite list', (
      WidgetTester tester,
    ) async {
      final node = FocusNode();
      final scope = FocusScopeNode();
      addTearDown(node.dispose);
      addTearDown(scope.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            node: scope,
            child: Center(
              child: SizedBox(
                height: 300,
                child: ListView.builder(
                  cacheExtent: 0,
                  itemExtent: 100,
                  itemBuilder: (BuildContext context, int index) => index == 2
                      ? Focus(focusNode: node, child: const SizedBox.expand())
                      : const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      node.requestFocus();
      await tester.pump();
      expect(node.nextFocus(), isTrue);
      for (var i = 0; i < 32; i++) {
        expect(node.nextFocus(), isTrue);
      }
      expect(node.nextFocus(), isFalse);
      await tester.pumpAndSettle();
      expect(scope.hasPrimaryFocus, isTrue);
    });

    testWidgets('Queued reverse traversal returns to the original item', (
      WidgetTester tester,
    ) async {
      final nodes = List<FocusNode>.generate(2, (_) => FocusNode());
      for (final node in nodes) {
        addTearDown(node.dispose);
      }
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 8,
                itemBuilder: (BuildContext context, int index) => index == 2 || index == 3
                    ? Focus(focusNode: nodes[index - 2], child: const SizedBox.expand())
                    : const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      nodes[0].requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(nodes[0].hasPrimaryFocus, isTrue);
    });

    testWidgets('Queued traversal survives a second sparse scan', (WidgetTester tester) async {
      final nodes = List<FocusNode>.generate(4, (_) => FocusNode());
      for (final node in nodes) {
        addTearDown(node.dispose);
      }
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 12,
                itemBuilder: (BuildContext context, int index) {
                  final int node = <int>[2, 4, 7, 8].indexOf(index);
                  return node < 0
                      ? const SizedBox.expand()
                      : Focus(focusNode: nodes[node], child: const SizedBox.expand());
                },
              ),
            ),
          ),
        ),
      );
      nodes[0].requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(nodes[3].hasPrimaryFocus, isTrue);
    });

    testWidgets('Queued traversal continues within a nested focus scope', (
      WidgetTester tester,
    ) async {
      final nodes = List<FocusNode>.generate(4, (_) => FocusNode());
      for (final node in nodes) {
        addTearDown(node.dispose);
      }
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 8,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 2) {
                    return Focus(focusNode: nodes[0], child: const SizedBox.expand());
                  }
                  if (index == 3) {
                    return FocusScope(
                      child: Column(
                        children: <Widget>[
                          for (final FocusNode node in nodes.skip(1))
                            Focus(focusNode: node, child: const SizedBox(height: 30)),
                        ],
                      ),
                    );
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      nodes[0].requestFocus();
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      }
      await tester.pumpAndSettle();
      expect(nodes[3].hasPrimaryFocus, isTrue);
    });

    testWidgets('Queued traversal continues after leaving a parentScope edge', (
      WidgetTester tester,
    ) async {
      final nodes = List<FocusNode>.generate(3, (_) => FocusNode());
      final innerScope = FocusScopeNode(traversalEdgeBehavior: TraversalEdgeBehavior.parentScope);
      addTearDown(innerScope.dispose);
      for (final node in nodes) {
        addTearDown(node.dispose);
      }
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            child: Column(
              children: <Widget>[
                FocusScope(
                  node: innerScope,
                  child: SizedBox(
                    height: 300,
                    child: ListView.builder(
                      cacheExtent: 0,
                      itemExtent: 100,
                      itemCount: 6,
                      itemBuilder: (BuildContext context, int index) => index == 2
                          ? Focus(focusNode: nodes[0], child: const SizedBox.expand())
                          : const SizedBox.expand(),
                    ),
                  ),
                ),
                Focus(focusNode: nodes[1], child: const SizedBox(height: 40)),
                Focus(focusNode: nodes[2], child: const SizedBox(height: 40)),
              ],
            ),
          ),
        ),
      );
      nodes[0].requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(nodes[2].hasPrimaryFocus, isTrue);
    });

    testWidgets('A full traversal queue replays every request in order', (
      WidgetTester tester,
    ) async {
      final nodes = List<FocusNode>.generate(34, (_) => FocusNode());
      final visited = <int>[];
      for (var i = 0; i < nodes.length; i++) {
        final index = i;
        nodes[i].addListener(() {
          if (nodes[index].hasPrimaryFocus) {
            visited.add(index);
          }
        });
        addTearDown(nodes[i].dispose);
      }
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 8,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 2) {
                    return Focus(focusNode: nodes[0], child: const SizedBox.expand());
                  }
                  if (index == 3) {
                    return Column(
                      children: <Widget>[
                        for (final FocusNode node in nodes.skip(1))
                          Focus(focusNode: node, child: const SizedBox(height: 3)),
                      ],
                    );
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      nodes[0].requestFocus();
      await tester.pump();
      for (var i = 0; i < 33; i++) {
        expect(nodes[0].nextFocus(), isTrue);
      }
      await tester.pumpAndSettle();
      expect(visited, List<int>.generate(34, (int i) => i));
    });

    for (final behavior in <TraversalEdgeBehavior>[
      TraversalEdgeBehavior.stop,
      TraversalEdgeBehavior.leaveFlutterView,
    ]) {
      testWidgets('Changed $behavior still permits an existing next node', (
        WidgetTester tester,
      ) async {
        final scope = FocusScopeNode();
        final nodes = List<FocusNode>.generate(3, (_) => FocusNode());
        addTearDown(scope.dispose);
        for (final node in nodes) {
          addTearDown(node.dispose);
        }
        var called = false;
        nodes[1].addListener(() {
          if (nodes[1].hasPrimaryFocus && !called) {
            called = true;
            scope.traversalEdgeBehavior = behavior;
            expect(nodes[1].nextFocus(), isTrue);
          }
        });
        await tester.pumpWidget(
          TestWidgetsApp(
            home: FocusScope(
              node: scope,
              child: Center(
                child: SizedBox(
                  height: 300,
                  child: ListView.builder(
                    cacheExtent: 0,
                    itemExtent: 100,
                    itemCount: 8,
                    itemBuilder: (BuildContext context, int index) => index >= 2 && index <= 4
                        ? Focus(focusNode: nodes[index - 2], child: const SizedBox.expand())
                        : const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        );
        nodes[0].requestFocus();
        await tester.pump();
        expect(nodes[0].nextFocus(), isTrue);
        await tester.pumpAndSettle();
        expect(called, isTrue);
        expect(nodes[2].hasPrimaryFocus, isTrue);
      });
    }

    testWidgets('Backward traversal crosses multiple screens without focusable items', (
      WidgetTester tester,
    ) async {
      final first = FocusNode();
      final target = FocusNode();
      final controller = ScrollController(initialScrollOffset: 900);
      addTearDown(first.dispose);
      addTearDown(target.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                controller: controller,
                addAutomaticKeepAlives: false,
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 12,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 1 || index == 9) {
                    return Focus(
                      focusNode: index == 9 ? first : target,
                      child: const SizedBox.expand(),
                    );
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      first.requestFocus();
      await tester.pump();
      expect(first.previousFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(target.hasPrimaryFocus, isTrue);
    });

    for (final direct in <bool>[false, true]) {
      testWidgets('Sparse unbounded traversal resumes, direct=$direct', (
        WidgetTester tester,
      ) async {
        final scope = FocusScopeNode();
        final first = FocusNode();
        final target = FocusNode();
        addTearDown(scope.dispose);
        addTearDown(first.dispose);
        addTearDown(target.dispose);
        await tester.pumpWidget(
          TestWidgetsApp(
            home: FocusScope(
              node: scope,
              child: Center(
                child: SizedBox(
                  height: 300,
                  child: ListView.builder(
                    addAutomaticKeepAlives: false,
                    cacheExtent: 0,
                    itemExtent: 100,
                    itemBuilder: (BuildContext context, int index) {
                      if (index == 2 || index == 19) {
                        return Focus(
                          focusNode: index == 2 ? first : target,
                          child: const SizedBox.expand(),
                        );
                      }
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        first.requestFocus();
        await tester.pump();
        if (direct) {
          expect(first.nextFocus(), isTrue);
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        }
        await tester.pumpAndSettle();
        expect(scope.hasPrimaryFocus, isTrue);
        expect(target.hasFocus, isFalse);
        if (direct) {
          expect(scope.nextFocus(), isTrue);
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        }
        await tester.pumpAndSettle();
        expect(target.hasPrimaryFocus, isTrue);
      });
    }

    for (final changeFocus in <bool>[false, true]) {
      testWidgets('Sparse scan cancels on external ${changeFocus ? 'focus' : 'scroll'}', (
        WidgetTester tester,
      ) async {
        final outside = FocusNode();
        final first = FocusNode();
        final target = FocusNode();
        final controller = ScrollController();
        addTearDown(outside.dispose);
        addTearDown(first.dispose);
        addTearDown(target.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Center(
              child: SizedBox(
                height: 350,
                child: Column(
                  children: <Widget>[
                    Focus(focusNode: outside, child: const SizedBox(height: 50)),
                    SizedBox(
                      height: 300,
                      child: ListView.builder(
                        controller: controller,
                        cacheExtent: 0,
                        itemExtent: 100,
                        itemCount: 15,
                        itemBuilder: (BuildContext context, int index) {
                          if (index == 2 || index == 10) {
                            return Focus(
                              focusNode: index == 2 ? first : target,
                              child: const SizedBox.expand(),
                            );
                          }
                          return const SizedBox.expand();
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        first.requestFocus();
        await tester.pump();
        expect(first.nextFocus(), isTrue);
        expect(first.nextFocus(), isTrue);
        if (changeFocus) {
          outside.requestFocus();
        } else {
          controller.jumpTo(400);
        }
        await tester.pumpAndSettle();
        expect(target.hasFocus, isFalse);
        if (changeFocus) {
          expect(outside.hasPrimaryFocus, isTrue);
        } else {
          expect(controller.offset, 400);
        }
      });
    }

    testWidgets('Sparse scan cancels if its traversal policy changes', (WidgetTester tester) async {
      final scope = FocusScopeNode();
      final first = FocusNode();
      final target = FocusNode();
      final controller = ScrollController();
      addTearDown(scope.dispose);
      addTearDown(first.dispose);
      addTearDown(target.dispose);
      addTearDown(controller.dispose);
      Widget buildList(FocusTraversalPolicy policy) {
        return TestWidgetsApp(
          home: FocusTraversalGroup(
            policy: policy,
            child: FocusScope(
              node: scope,
              child: Center(
                child: SizedBox(
                  height: 300,
                  child: ListView.builder(
                    controller: controller,
                    cacheExtent: 0,
                    itemExtent: 100,
                    itemCount: 15,
                    itemBuilder: (BuildContext context, int index) {
                      if (index == 2 || index == 10) {
                        return Focus(
                          focusNode: index == 2 ? first : target,
                          child: const SizedBox.expand(),
                        );
                      }
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildList(WidgetOrderTraversalPolicy()));
      first.requestFocus();
      await tester.pump();
      expect(first.nextFocus(), isTrue);
      expect(first.nextFocus(), isTrue);
      await tester.pumpWidget(buildList(ReadingOrderTraversalPolicy()));
      await tester.pumpAndSettle();
      expect(target.hasFocus, isFalse);
      expect(controller.offset, 200);
    });

    testWidgets('Sparse scan cancels when its scrollable is disposed', (WidgetTester tester) async {
      final scope = FocusScopeNode();
      final first = FocusNode();
      final replacement = FocusNode();
      addTearDown(scope.dispose);
      addTearDown(first.dispose);
      addTearDown(replacement.dispose);
      Widget buildApp(bool showList) {
        return TestWidgetsApp(
          home: FocusScope(
            node: scope,
            child: Center(
              child: SizedBox(
                height: 300,
                child: showList
                    ? ListView.builder(
                        cacheExtent: 0,
                        itemExtent: 100,
                        itemBuilder: (BuildContext context, int index) => index == 2
                            ? Focus(focusNode: first, child: const SizedBox.expand())
                            : const SizedBox.expand(),
                      )
                    : Focus(focusNode: replacement, child: const SizedBox.expand()),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildApp(true));
      first.requestFocus();
      await tester.pump();
      expect(first.nextFocus(), isTrue);
      expect(first.nextFocus(), isTrue);
      await tester.pumpWidget(buildApp(false));
      await tester.pumpAndSettle();
      expect(scope.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(replacement.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse scan cancels if its focus scope is removed', (WidgetTester tester) async {
      final innerScope = FocusScopeNode();
      final first = FocusNode();
      final target = FocusNode();
      final controller = ScrollController();
      addTearDown(innerScope.dispose);
      addTearDown(first.dispose);
      addTearDown(target.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox(
              height: 300,
              child: ListView.builder(
                controller: controller,
                addAutomaticKeepAlives: false,
                cacheExtent: 0,
                itemExtent: 100,
                itemCount: 15,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 2) {
                    return FocusScope(
                      node: innerScope,
                      child: Focus(focusNode: first, child: const SizedBox.expand()),
                    );
                  }
                  if (index == 10) {
                    return Focus(focusNode: target, child: const SizedBox.expand());
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      first.requestFocus();
      await tester.pump();
      expect(first.nextFocus(), isTrue);
      expect(first.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(innerScope.parent, isNull);
      expect(target.hasFocus, isFalse);
      expect(controller.offset, lessThan(800));
    });

    testWidgets('Reversing a paused sparse scan does not traverse stale nodes', (
      WidgetTester tester,
    ) async {
      final scope = FocusScopeNode();
      final node = FocusNode();
      addTearDown(scope.dispose);
      addTearDown(node.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            node: scope,
            child: Center(
              child: SizedBox(
                height: 300,
                child: ListView.builder(
                  addAutomaticKeepAlives: false,
                  cacheExtent: 0,
                  itemExtent: 100,
                  itemBuilder: (BuildContext context, int index) => index == 2
                      ? Focus(focusNode: node, child: const SizedBox.expand())
                      : const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      node.requestFocus();
      await tester.pump();
      expect(node.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(scope.hasPrimaryFocus, isTrue);
      expect(scope.previousFocus(), isFalse);
      await tester.pumpAndSettle();
      expect(scope.hasPrimaryFocus, isTrue);
    });

    testWidgets('Reentrant scroll cancels focus restoration even if the offset returns', (
      WidgetTester tester,
    ) async {
      final scope = FocusScopeNode();
      final origin = FocusNode();
      final controller = ScrollController();
      var armed = false;
      var redirected = false;
      addTearDown(scope.dispose);
      addTearDown(origin.dispose);
      addTearDown(controller.dispose);
      controller.addListener(() {
        if (controller.offset > 0) {
          armed = true;
        } else if (armed && !redirected) {
          redirected = true;
          controller.jumpTo(100);
          controller.jumpTo(0);
        }
      });
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            node: scope,
            child: Center(
              child: SizedBox(
                height: 300,
                child: ListView.builder(
                  controller: controller,
                  cacheExtent: 0,
                  itemExtent: 100,
                  itemCount: 12,
                  itemBuilder: (BuildContext context, int index) => index == 2
                      ? Focus(focusNode: origin, child: const SizedBox.expand())
                      : const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(redirected, isTrue);
      expect(controller.offset, 0);
      expect(scope.hasPrimaryFocus, isTrue);
      expect(origin.hasFocus, isFalse);
    });

    testWidgets('A pending gesture cancels focus restoration at a sparse list edge', (
      WidgetTester tester,
    ) async {
      final scope = FocusScopeNode();
      final origin = FocusNode();
      final controller = ScrollController();
      addTearDown(scope.dispose);
      addTearDown(origin.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            node: scope,
            child: Center(
              child: SizedBox(
                height: 300,
                child: ListView.builder(
                  controller: controller,
                  cacheExtent: 0,
                  itemExtent: 100,
                  itemCount: 12,
                  itemBuilder: (BuildContext context, int index) => index == 2
                      ? Focus(focusNode: origin, child: const SizedBox.expand())
                      : const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      for (var i = 0; i < 5 && controller.offset != 0; i += 1) {
        await tester.pump();
      }
      expect(controller.offset, 0);
      final TestGesture gesture = await tester.startGesture(
        tester.getCenter(find.byType(ListView)),
      );
      await tester.pumpAndSettle();
      expect(scope.hasPrimaryFocus, isTrue);
      expect(origin.hasFocus, isFalse);
      await gesture.up();
    });

    testWidgets('Traversal queued during offset restoration is replayed', (
      WidgetTester tester,
    ) async {
      final scope = FocusScopeNode();
      final before = FocusNode();
      final origin = FocusNode();
      final controller = ScrollController();
      addTearDown(scope.dispose);
      addTearDown(before.dispose);
      addTearDown(origin.dispose);
      addTearDown(controller.dispose);
      var queued = false;
      controller.addListener(() {
        if (!queued && controller.offset == 0 && scope.hasPrimaryFocus) {
          queued = true;
          expect(scope.nextFocus(), isTrue);
        }
      });
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            node: scope,
            child: Center(
              child: SizedBox(
                height: 300,
                child: ListView.builder(
                  controller: controller,
                  cacheExtent: 0,
                  itemExtent: 100,
                  itemCount: 12,
                  itemBuilder: (BuildContext context, int index) {
                    final FocusNode? node = index == 0
                        ? before
                        : index == 2
                        ? origin
                        : null;
                    return node == null
                        ? const SizedBox.expand()
                        : Focus(focusNode: node, child: const SizedBox.expand());
                  },
                ),
              ),
            ),
          ),
        ),
      );
      origin.requestFocus();
      await tester.pump();
      expect(origin.nextFocus(), isTrue);
      await tester.pumpAndSettle();
      expect(queued, isTrue);
      expect(origin.hasPrimaryFocus, isTrue);
    });

    testWidgets('Sparse traversal restores focus at the finite edge', (WidgetTester tester) async {
      final scope = FocusScopeNode();
      final node = FocusNode();
      final controller = ScrollController();
      addTearDown(node.dispose);
      addTearDown(scope.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusScope(
            node: scope,
            child: Center(
              child: SizedBox(
                height: 300,
                child: ListView.builder(
                  controller: controller,
                  addAutomaticKeepAlives: false,
                  cacheExtent: 0,
                  itemExtent: 100,
                  itemCount: 12,
                  itemBuilder: (BuildContext context, int index) => index == 2
                      ? Focus(focusNode: node, child: const SizedBox.expand())
                      : const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      node.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(node.hasPrimaryFocus, isTrue);
      expect(controller.offset, 0);
    });

    testWidgets(
      'Tab traversal does not scroll when the scrollable has no more focusable widgets.',
      (WidgetTester tester) async {
        final nodes = List<FocusNode>.generate(
          3,
          (int index) => FocusNode(debugLabel: 'Item $index'),
        );
        addTearDown(() {
          for (final node in nodes) {
            node.dispose();
          }
        });
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          TestWidgetsApp(
            home: Center(
              child: SizedBox(
                height: 300,
                width: 200,
                child: SingleChildScrollView(
                  controller: controller,
                  child: Column(
                    children: <Widget>[
                      for (final node in nodes)
                        Focus(focusNode: node, child: const SizedBox(height: 50, width: 200)),
                      // Scrollable content that contains no focusable widget.
                      const SizedBox(height: 2000),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        nodes[0].requestFocus();
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(nodes[1].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(nodes[2].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));

        // The traversal wraps around instead of scrolling the empty space.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(nodes[0].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));
      },
      variant: KeySimulatorTransitModeVariant.all(),
    );

    for (final forward in <bool>[true, false]) {
      testWidgets(
        'Tab traversal leaves the Flutter view at the ${forward ? 'end' : 'start'} of scrollable focusable content.',
        (WidgetTester tester) async {
          final scope = FocusScopeNode(
            traversalEdgeBehavior: TraversalEdgeBehavior.leaveFlutterView,
          );
          addTearDown(scope.dispose);
          final nodes = List<FocusNode>.generate(
            3,
            (int index) => FocusNode(debugLabel: 'Item $index'),
          );
          addTearDown(() {
            for (final node in nodes) {
              node.dispose();
            }
          });
          final initialOffset = forward ? 0.0 : 2000.0;
          final controller = ScrollController(initialScrollOffset: initialOffset);
          addTearDown(controller.dispose);

          await tester.pumpWidget(
            TestWidgetsApp(
              home: FocusScope(
                node: scope,
                child: Center(
                  child: SizedBox(
                    height: 300,
                    width: 200,
                    child: SingleChildScrollView(
                      controller: controller,
                      child: Column(
                        children: <Widget>[
                          if (!forward) const SizedBox(height: 2000),
                          for (final node in nodes)
                            Focus(focusNode: node, child: const SizedBox(height: 100, width: 200)),
                          if (forward) const SizedBox(height: 2000),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          final FocusNode edgeNode = forward ? nodes.last : nodes.first;
          edgeNode.requestFocus();
          await tester.pump();
          expect(edgeNode.hasPrimaryFocus, isTrue);
          expect(controller.offset, initialOffset);

          if (!forward) {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          }
          // The original Tab must reach the platform, not just unfocus a frame later.
          expect(await tester.sendKeyEvent(LogicalKeyboardKey.tab), isFalse);
          if (!forward) {
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          }
          await tester.pumpAndSettle();

          expect(scope.hasPrimaryFocus, isTrue);
          expect(scope.focusedChild, isNull);
          expect(controller.offset, initialOffset);
        },
        variant: KeySimulatorTransitModeVariant.all(),
      );
    }
  });

  group(OrderedTraversalPolicy, () {
    testWidgets('Find the initial focus if there is none yet.', (WidgetTester tester) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: OrderedTraversalPolicy(secondary: ReadingOrderTraversalPolicy()),
          child: FocusScope(
            child: Column(
              children: <Widget>[
                FocusTraversalOrder(
                  order: const .numeric(2),
                  child: Focus(child: SizedBox(key: key1, width: 100, height: 100)),
                ),
                FocusTraversalOrder(
                  order: const .numeric(1),
                  child: Focus(child: SizedBox(key: key2, width: 100, height: 100)),
                ),
              ],
            ),
          ),
        ),
      );

      final Element firstChild = tester.element(find.byKey(key1));
      final Element secondChild = tester.element(find.byKey(key2));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode secondFocusNode = Focus.of(secondChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;
      secondFocusNode.nextFocus();

      await tester.pump();

      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Fall back to the secondary sort if no FocusTraversalOrder exists.', (
      WidgetTester tester,
    ) async {
      const nodeCount = 10;
      final nodes = List<FocusNode>.generate(
        nodeCount,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.rtl,
          child: FocusTraversalGroup(
            policy: OrderedTraversalPolicy(secondary: WidgetOrderTraversalPolicy()),
            child: FocusScope(
              child: Row(
                children: List<Widget>.generate(
                  nodeCount,
                  (int index) =>
                      Focus(focusNode: nodes[index], child: const SizedBox(width: 10, height: 10)),
                ),
              ),
            ),
          ),
        ),
      );

      // Because it should be using widget order, this shouldn't be affected by
      // the directionality.
      for (var i = 0; i < nodeCount; ++i) {
        nodes.first.nextFocus();
        await tester.pump();
        expect(nodes[i].hasPrimaryFocus, isTrue, reason: "node $i doesn't have focus, but should");
      }

      // Now check backwards.
      for (int i = nodeCount - 1; i > 0; --i) {
        nodes.first.previousFocus();
        await tester.pump();
        expect(
          nodes[i - 1].hasPrimaryFocus,
          isTrue,
          reason: "node ${i - 1} doesn't have focus, but should",
        );
      }
    });

    testWidgets('Move focus to next/previous node using numerical order.', (
      WidgetTester tester,
    ) async {
      const nodeCount = 10;
      final nodes = List<FocusNode>.generate(
        nodeCount,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: OrderedTraversalPolicy(secondary: WidgetOrderTraversalPolicy()),
            child: FocusScope(
              child: Row(
                children: List<Widget>.generate(
                  nodeCount,
                  (int index) => FocusTraversalOrder(
                    order: .numeric(nodeCount - index.toDouble()),
                    child: Focus(
                      focusNode: nodes[index],
                      child: const SizedBox(width: 10, height: 10),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // The orders are assigned to be backwards from normal, so should go backwards.
      for (int i = nodeCount - 1; i >= 0; --i) {
        nodes.first.nextFocus();
        await tester.pump();
        expect(nodes[i].hasPrimaryFocus, isTrue, reason: "node $i doesn't have focus, but should");
      }

      // Now check backwards.
      for (var i = 1; i < nodeCount; ++i) {
        nodes.first.previousFocus();
        await tester.pump();
        expect(nodes[i].hasPrimaryFocus, isTrue, reason: "node $i doesn't have focus, but should");
      }
    });

    testWidgets('Move focus to next/previous node using lexical order.', (
      WidgetTester tester,
    ) async {
      const nodeCount = 10;

      /// Generate ['J' ... 'A'];
      final keys = List<String>.generate(
        nodeCount,
        (int index) => String.fromCharCode('A'.codeUnits[0] + nodeCount - index - 1),
      );
      final nodes = List<FocusNode>.generate(
        nodeCount,
        (int index) => FocusNode(debugLabel: 'Node ${keys[index]}'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: OrderedTraversalPolicy(secondary: WidgetOrderTraversalPolicy()),
            child: FocusScope(
              child: Row(
                children: List<Widget>.generate(
                  nodeCount,
                  (int index) => FocusTraversalOrder(
                    order: .lexical(keys[index]),
                    child: Focus(
                      focusNode: nodes[index],
                      child: const SizedBox(width: 10, height: 10),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // The orders are assigned to be backwards from normal, so should go backwards.
      for (int i = nodeCount - 1; i >= 0; --i) {
        nodes.first.nextFocus();
        await tester.pump();
        expect(nodes[i].hasPrimaryFocus, isTrue, reason: "node $i doesn't have focus, but should");
      }

      // Now check backwards.
      for (var i = 1; i < nodeCount; ++i) {
        nodes.first.previousFocus();
        await tester.pump();
        expect(nodes[i].hasPrimaryFocus, isTrue, reason: "node $i doesn't have focus, but should");
      }
    });

    testWidgets('Focus order is correct in the presence of FocusTraversalPolicyGroups.', (
      WidgetTester tester,
    ) async {
      const nodeCount = 10;
      final scopeNode = FocusScopeNode();
      addTearDown(scopeNode.dispose);
      final nodes = List<FocusNode>.generate(
        nodeCount,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: FocusScope(
              node: scopeNode,
              child: FocusTraversalGroup(
                policy: OrderedTraversalPolicy(secondary: WidgetOrderTraversalPolicy()),
                child: Row(
                  children: <Widget>[
                    FocusTraversalOrder(
                      order: const .numeric(0),
                      child: FocusTraversalGroup(
                        policy: WidgetOrderTraversalPolicy(),
                        child: Row(
                          children: <Widget>[
                            FocusTraversalOrder(
                              order: const .numeric(9),
                              child: Focus(
                                focusNode: nodes[9],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                            FocusTraversalOrder(
                              order: const .numeric(8),
                              child: Focus(
                                focusNode: nodes[8],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                            FocusTraversalOrder(
                              order: const .numeric(7),
                              child: Focus(
                                focusNode: nodes[7],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    FocusTraversalOrder(
                      order: const .numeric(1),
                      child: FocusTraversalGroup(
                        policy: OrderedTraversalPolicy(secondary: WidgetOrderTraversalPolicy()),
                        child: Row(
                          children: <Widget>[
                            FocusTraversalOrder(
                              order: const .numeric(4),
                              child: Focus(
                                focusNode: nodes[4],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                            FocusTraversalOrder(
                              order: const .numeric(5),
                              child: Focus(
                                focusNode: nodes[5],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                            FocusTraversalOrder(
                              order: const .numeric(6),
                              child: Focus(
                                focusNode: nodes[6],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    FocusTraversalOrder(
                      order: const .numeric(2),
                      child: FocusTraversalGroup(
                        policy: OrderedTraversalPolicy(secondary: WidgetOrderTraversalPolicy()),
                        child: Row(
                          children: <Widget>[
                            FocusTraversalOrder(
                              order: const .lexical('D'),
                              child: Focus(
                                focusNode: nodes[3],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                            FocusTraversalOrder(
                              order: const .lexical('C'),
                              child: Focus(
                                focusNode: nodes[2],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                            FocusTraversalOrder(
                              order: const .lexical('B'),
                              child: Focus(
                                focusNode: nodes[1],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                            FocusTraversalOrder(
                              order: const .lexical('A'),
                              child: Focus(
                                focusNode: nodes[0],
                                child: const SizedBox(width: 10, height: 10),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      final expectedOrder = <int>[9, 8, 7, 4, 5, 6, 0, 1, 2, 3];
      final order = <int>[];
      for (var i = 0; i < nodeCount; ++i) {
        nodes.first.nextFocus();
        await tester.pump();
        order.add(nodes.indexOf(primaryFocus!));
      }
      expect(order, orderedEquals(expectedOrder));
    });

    testWidgets('Find the initial focus when a route is pushed or popped.', (
      WidgetTester tester,
    ) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final testNode1 = FocusNode(debugLabel: 'First Focus Node');
      addTearDown(testNode1.dispose);
      final testNode2 = FocusNode(debugLabel: 'Second Focus Node');
      addTearDown(testNode2.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: FocusTraversalGroup(
            policy: OrderedTraversalPolicy(secondary: WidgetOrderTraversalPolicy()),
            child: Center(
              child: Builder(
                builder: (BuildContext context) {
                  return FocusTraversalOrder(
                    order: const .numeric(0),
                    child: TestButton(
                      key: key1,
                      focusNode: testNode1,
                      autofocus: true,
                      onPressed: () {
                        Navigator.of(context).push<void>(
                          PageRouteBuilder<void>(
                            pageBuilder:
                                (
                                  BuildContext context,
                                  Animation<double> animation,
                                  Animation<double> secondaryAnimation,
                                ) {
                                  return Center(
                                    child: FocusTraversalOrder(
                                      order: const .numeric(0),
                                      child: TestButton(
                                        key: key2,
                                        focusNode: testNode2,
                                        autofocus: true,
                                        onPressed: () {
                                          Navigator.of(context).pop();
                                        },
                                        child: const Text('Go Back'),
                                      ),
                                    ),
                                  );
                                },
                          ),
                        );
                      },
                      child: const Text('Go Forward'),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );

      final Element firstChild = tester.element(find.text('Go Forward'));
      final FocusNode firstFocusNode = Focus.of(firstChild);
      final FocusNode scope = Focus.of(firstChild).enclosingScope!;
      await tester.pump();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);

      await tester.tap(find.text('Go Forward'));
      await tester.pumpAndSettle();

      final Element secondChild = tester.element(find.text('Go Back'));
      final FocusNode secondFocusNode = Focus.of(secondChild);

      expect(firstFocusNode.hasFocus, isFalse);
      expect(secondFocusNode.hasFocus, isTrue);

      await tester.tap(find.text('Go Back'));
      await tester.pumpAndSettle();

      expect(firstFocusNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Custom requestFocusCallback gets called on the next/previous focus.', (
      WidgetTester tester,
    ) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final testNode1 = FocusNode(debugLabel: 'Focus Node');
      addTearDown(testNode1.dispose);
      var calledCallback = false;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: OrderedTraversalPolicy(
              requestFocusCallback:
                  (
                    FocusNode node, {
                    double? alignment,
                    ScrollPositionAlignmentPolicy? alignmentPolicy,
                    Curve? curve,
                    Duration? duration,
                  }) {
                    calledCallback = true;
                  },
            ),
            child: FocusScope(
              debugLabel: 'key1',
              child: Focus(key: key1, focusNode: testNode1, child: Container()),
            ),
          ),
        ),
      );

      final Element element = tester.element(find.byKey(key1));
      final FocusNode scope = FocusScope.of(element);
      scope.nextFocus();

      await tester.pump();

      expect(calledCallback, isTrue);

      calledCallback = false;

      scope.previousFocus();
      await tester.pump();

      expect(calledCallback, isTrue);
    });
  });

  group(DirectionalFocusTraversalPolicyMixin, () {
    testWidgets('Move focus in all directions.', (WidgetTester tester) async {
      final GlobalKey upperLeftKey = GlobalKey(debugLabel: 'upperLeftKey');
      final GlobalKey upperRightKey = GlobalKey(debugLabel: 'upperRightKey');
      final GlobalKey lowerLeftKey = GlobalKey(debugLabel: 'lowerLeftKey');
      final GlobalKey lowerRightKey = GlobalKey(debugLabel: 'lowerRightKey');
      bool? focusUpperLeft;
      bool? focusUpperRight;
      bool? focusLowerLeft;
      bool? focusLowerRight;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: FocusScope(
              debugLabel: 'Scope',
              child: Column(
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Focus(
                        debugLabel: 'upperLeft',
                        onFocusChange: (bool focus) => focusUpperLeft = focus,
                        child: SizedBox(width: 100, height: 100, key: upperLeftKey),
                      ),
                      Focus(
                        debugLabel: 'upperRight',
                        onFocusChange: (bool focus) => focusUpperRight = focus,
                        child: SizedBox(width: 100, height: 100, key: upperRightKey),
                      ),
                    ],
                  ),
                  Row(
                    children: <Widget>[
                      Focus(
                        debugLabel: 'lowerLeft',
                        onFocusChange: (bool focus) => focusLowerLeft = focus,
                        child: SizedBox(width: 100, height: 100, key: lowerLeftKey),
                      ),
                      Focus(
                        debugLabel: 'lowerRight',
                        onFocusChange: (bool focus) => focusLowerRight = focus,
                        child: SizedBox(width: 100, height: 100, key: lowerRightKey),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      void clear() {
        focusUpperLeft = null;
        focusUpperRight = null;
        focusLowerLeft = null;
        focusLowerRight = null;
      }

      final FocusNode upperLeftNode = Focus.of(tester.element(find.byKey(upperLeftKey)));
      final FocusNode upperRightNode = Focus.of(tester.element(find.byKey(upperRightKey)));
      final FocusNode lowerLeftNode = Focus.of(tester.element(find.byKey(lowerLeftKey)));
      final FocusNode lowerRightNode = Focus.of(tester.element(find.byKey(lowerRightKey)));
      final FocusNode scope = upperLeftNode.enclosingScope!;
      upperLeftNode.requestFocus();

      await tester.pump();

      expect(focusUpperLeft, isTrue);
      expect(focusUpperRight, isNull);
      expect(focusLowerLeft, isNull);
      expect(focusLowerRight, isNull);
      expect(upperLeftNode.hasFocus, isTrue);
      expect(upperRightNode.hasFocus, isFalse);
      expect(lowerLeftNode.hasFocus, isFalse);
      expect(lowerRightNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
      clear();

      expect(scope.focusInDirection(TraversalDirection.right), isTrue);

      await tester.pump();

      expect(focusUpperLeft, isFalse);
      expect(focusUpperRight, isTrue);
      expect(focusLowerLeft, isNull);
      expect(focusLowerRight, isNull);
      expect(upperLeftNode.hasFocus, isFalse);
      expect(upperRightNode.hasFocus, isTrue);
      expect(lowerLeftNode.hasFocus, isFalse);
      expect(lowerRightNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);

      await tester.pump();

      expect(focusUpperLeft, isNull);
      expect(focusUpperRight, isFalse);
      expect(focusLowerLeft, isNull);
      expect(focusLowerRight, isTrue);
      expect(upperLeftNode.hasFocus, isFalse);
      expect(upperRightNode.hasFocus, isFalse);
      expect(lowerLeftNode.hasFocus, isFalse);
      expect(lowerRightNode.hasFocus, isTrue);
      expect(scope.hasFocus, isTrue);
      clear();

      expect(scope.focusInDirection(TraversalDirection.left), isTrue);

      await tester.pump();

      expect(focusUpperLeft, isNull);
      expect(focusUpperRight, isNull);
      expect(focusLowerLeft, isTrue);
      expect(focusLowerRight, isFalse);
      expect(upperLeftNode.hasFocus, isFalse);
      expect(upperRightNode.hasFocus, isFalse);
      expect(lowerLeftNode.hasFocus, isTrue);
      expect(lowerRightNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
      clear();

      expect(scope.focusInDirection(TraversalDirection.up), isTrue);

      await tester.pump();

      expect(focusUpperLeft, isTrue);
      expect(focusUpperRight, isNull);
      expect(focusLowerLeft, isFalse);
      expect(focusLowerRight, isNull);
      expect(upperLeftNode.hasFocus, isTrue);
      expect(upperRightNode.hasFocus, isFalse);
      expect(lowerLeftNode.hasFocus, isFalse);
      expect(lowerRightNode.hasFocus, isFalse);
      expect(scope.hasFocus, isTrue);
    });

    testWidgets('Directional focus avoids hysteresis.', (WidgetTester tester) async {
      List<bool?> focus = _createFocusTracker(6);
      final nodes = List<FocusNode>.generate(
        6,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      Focus makeFocus(int index) {
        return Focus(
          debugLabel: '[$index]',
          focusNode: nodes[index],
          onFocusChange: (bool isFocused) => focus[index] = isFocused,
          child: const SizedBox(width: 100, height: 100),
        );
      }

      /// Layout is:
      ///          [0]
      ///       [1]   [2]
      ///    [3]   [4]   [5]
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: FocusScope(
              debugLabel: 'Scope',
              child: Column(
                children: <Widget>[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[makeFocus(0)],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[makeFocus(1), makeFocus(2)],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[makeFocus(3), makeFocus(4), makeFocus(5)],
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      void clear() {
        focus = _createFocusTracker(focus.length);
      }

      final FocusNode scope = nodes[0].enclosingScope!;
      nodes[4].requestFocus();

      // Test to make sure that the same path is followed backwards and forwards.
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, null, true, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.up), isTrue);
      await tester.pump();

      expect(focus, orderedEquals(<bool?>[null, null, true, null, false, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.up), isTrue);
      await tester.pump();

      expect(focus, orderedEquals(<bool?>[true, null, false, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();

      expect(focus, orderedEquals(<bool?>[false, null, true, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, false, null, true, null]));
      clear();

      // Make sure that moving in a different axis clears the history.
      expect(scope.focusInDirection(TraversalDirection.left), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, true, false, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.up), isTrue);
      await tester.pump();

      expect(focus, orderedEquals(<bool?>[null, true, null, false, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.up), isTrue);
      await tester.pump();

      expect(focus, orderedEquals(<bool?>[true, false, null, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();

      expect(focus, orderedEquals(<bool?>[false, true, null, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, false, null, true, null, null]));
      clear();
    });

    // Regression test for https://github.com/flutter/flutter/issues/85941.
    testWidgets('Directional focus history is cleared on explicit focus request', (
      WidgetTester tester,
    ) async {
      List<bool?> focus = _createFocusTracker(5);
      final nodes = List<FocusNode>.generate(
        5,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      Widget makeFocus(int index) {
        return Focus(
          debugLabel: '[$index]',
          focusNode: nodes[index],
          onFocusChange: (bool isFocused) => focus[index] = isFocused,
          child: const SizedBox(width: 100, height: 100),
        );
      }

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: FocusScope(
              debugLabel: 'Scope',
              child: Column(
                children: <Widget>[
                  makeFocus(0),
                  makeFocus(1),
                  makeFocus(2),
                  makeFocus(3),
                  makeFocus(4),
                ],
              ),
            ),
          ),
        ),
      );

      void clear() {
        focus = _createFocusTracker(focus.length);
      }

      final FocusNode scope = nodes[0].enclosingScope!;
      nodes[0].requestFocus();
      await tester.pump();
      clear();

      // Move down three times.
      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[false, true, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, false, true, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, false, true, null]));
      clear();

      // Shift focus externally back to [1].
      nodes[1].requestFocus();
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, true, null, false, null]));
      clear();

      // Move down once.
      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, false, true, null, null]));
      clear();

      // Move up twice.
      expect(scope.focusInDirection(TraversalDirection.up), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, true, false, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.up), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[true, false, null, null, null]));
      clear();
    });

    testWidgets('Directional prefers the closest node even on irregular grids', (
      WidgetTester tester,
    ) async {
      const cols = 3;
      const rows = 3;
      List<bool?> focus = _createFocusTracker(rows * cols);
      final nodes = List<FocusNode>.generate(
        rows * cols,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      Widget makeFocus(int row, int col) {
        final int index = row * rows + col;
        return Focus(
          focusNode: nodes[index],
          onFocusChange: (bool isFocused) => focus[index] = isFocused,
          child: Container(
            // Make some of the items a different size to test the code that
            // checks for the closest node.
            width: index == 3 ? 150 : 100,
            height: index == 1 ? 150 : 100,
            color: getTestColor(index),
            child: Text('[$row, $col]'),
          ),
        );
      }

      /// Layout is:
      ///           [0, 1]
      ///    [0, 0] [    ] [0, 2]
      ///    [  1,  0 ] [1, 1] [1, 2]
      ///    [2, 0] [2, 1] [2, 2]
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: FocusScope(
              debugLabel: 'Scope',
              child: Column(
                children: <Widget>[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[makeFocus(0, 0), makeFocus(0, 1), makeFocus(0, 2)],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[makeFocus(1, 0), makeFocus(1, 1), makeFocus(1, 2)],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[makeFocus(2, 0), makeFocus(2, 1), makeFocus(2, 2)],
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      void clear() {
        focus = _createFocusTracker(focus.length);
      }

      final FocusNode scope = nodes[0].enclosingScope!;

      // Go down the center column and make sure that the focus stays in that
      // column, even though the second row is irregular.
      nodes[1].requestFocus();
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, true, null, null, null, null, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, false, null, null, true, null, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, null, false, null, null, true, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isFalse);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, null, null, null, null, null, null]));
      clear();

      // Go back up the right column and make sure that the focus stays in that
      // column, even though the second row is irregular.
      expect(scope.focusInDirection(TraversalDirection.right), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, null, null, null, null, false, true]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.up), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, null, null, true, null, null, false]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.up), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, true, null, null, false, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.up), isFalse);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, null, null, null, null, null, null]));
      clear();

      // Go left on the top row and make sure that the focus stays in that
      // row, even though the second column is irregular.
      expect(scope.focusInDirection(TraversalDirection.left), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, true, false, null, null, null, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.left), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[true, false, null, null, null, null, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.left), isFalse);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, null, null, null, null, null, null]));
      clear();
    });

    testWidgets('Closest vertical is picked when only out of band items are considered', (
      WidgetTester tester,
    ) async {
      const rows = 4;
      List<bool?> focus = _createFocusTracker(rows);
      final nodes = List<FocusNode>.generate(
        rows,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      Widget makeFocus(int row) {
        return Padding(
          padding: EdgeInsetsDirectional.only(end: row != 0 ? 110.0 : 0),
          child: Focus(
            focusNode: nodes[row],
            onFocusChange: (bool isFocused) => focus[row] = isFocused,
            child: Container(
              width: row == 1 ? 150 : 100,
              height: 100,
              color: getTestColor(row),
              child: Text('[$row]'),
            ),
          ),
        );
      }

      /// Layout is:
      ///           [0]
      ///    [  1]
      ///     [ 2]
      ///     [ 3]
      ///
      /// The important feature is that nothing is in the vertical band defined
      /// by widget [0]. We want it to traverse to 1, 2, 3 in order, even though
      /// the center of [2] is horizontally closer to the vertical axis of [0]'s
      /// center than [1]'s.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: FocusScope(
              debugLabel: 'Scope',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[makeFocus(0), makeFocus(1), makeFocus(2), makeFocus(3)],
              ),
            ),
          ),
        ),
      );

      void clear() {
        focus = _createFocusTracker(focus.length);
      }

      final FocusNode scope = nodes[0].enclosingScope!;

      // Go down the column and make sure that the focus goes to the next
      // closest one.
      nodes[0].requestFocus();
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[true, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[false, true, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, false, true, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, false, true]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.down), isFalse);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, null]));
      clear();
    });

    testWidgets('Closest horizontal is picked when only out of band items are considered', (
      WidgetTester tester,
    ) async {
      const cols = 4;
      List<bool?> focus = _createFocusTracker(cols);
      final nodes = List<FocusNode>.generate(
        cols,
        (int index) => FocusNode(debugLabel: 'Node $index'),
      );
      addTearDown(() {
        for (final node in nodes) {
          node.dispose();
        }
      });

      Widget makeFocus(int col) {
        return Padding(
          padding: EdgeInsetsDirectional.only(top: col != 0 ? 110.0 : 0),
          child: Focus(
            focusNode: nodes[col],
            onFocusChange: (bool isFocused) => focus[col] = isFocused,
            child: Container(
              width: 100,
              height: col == 1 ? 150 : 100,
              color: getTestColor(col),
              child: Text('[$col]'),
            ),
          ),
        );
      }

      /// Layout is:
      ///    [0]
      ///        [ ][2][3]
      ///        [1]
      /// ([ ] is part of [1], [1] is just taller than [2] and [3]).
      ///
      /// The important feature is that nothing is in the horizontal band
      /// defined by widget [0]. We want it to traverse to 1, 2, 3 in order,
      /// even though the center of [2] is vertically closer to the horizontal
      /// axis of [0]'s center than [1]'s.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: FocusScope(
              debugLabel: 'Scope',
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[makeFocus(0), makeFocus(1), makeFocus(2), makeFocus(3)],
              ),
            ),
          ),
        ),
      );

      void clear() {
        focus = _createFocusTracker(focus.length);
      }

      final FocusNode scope = nodes[0].enclosingScope!;

      // Go down the row and make sure that the focus goes to the next
      // closest one.
      nodes[0].requestFocus();
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[true, null, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.right), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[false, true, null, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.right), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, false, true, null]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.right), isTrue);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, false, true]));
      clear();

      expect(scope.focusInDirection(TraversalDirection.right), isFalse);
      await tester.pump();
      expect(focus, orderedEquals(<bool?>[null, null, null, null]));
      clear();
    });

    testWidgets('Can find first focus in all directions.', (WidgetTester tester) async {
      final GlobalKey upperLeftKey = GlobalKey(debugLabel: 'upperLeftKey');
      final GlobalKey upperRightKey = GlobalKey(debugLabel: 'upperRightKey');
      final GlobalKey lowerLeftKey = GlobalKey(debugLabel: 'lowerLeftKey');

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: FocusScope(
              debugLabel: 'scope',
              child: Column(
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Focus(
                        debugLabel: 'upperLeft',
                        child: SizedBox(width: 100, height: 100, key: upperLeftKey),
                      ),
                      Focus(
                        debugLabel: 'upperRight',
                        child: SizedBox(width: 100, height: 100, key: upperRightKey),
                      ),
                    ],
                  ),
                  Row(
                    children: <Widget>[
                      Focus(
                        debugLabel: 'lowerLeft',
                        child: SizedBox(width: 100, height: 100, key: lowerLeftKey),
                      ),
                      const Focus(
                        debugLabel: 'lowerRight',
                        child: SizedBox(width: 100, height: 100),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final FocusNode upperLeftNode = Focus.of(tester.element(find.byKey(upperLeftKey)));
      final FocusNode upperRightNode = Focus.of(tester.element(find.byKey(upperRightKey)));
      final FocusNode lowerLeftNode = Focus.of(tester.element(find.byKey(lowerLeftKey)));
      final FocusNode scope = upperLeftNode.enclosingScope!;

      await tester.pump();

      final FocusTraversalPolicy policy = FocusTraversalGroup.of(upperLeftKey.currentContext!);

      expect(policy.findFirstFocusInDirection(scope, TraversalDirection.up), equals(lowerLeftNode));
      expect(
        policy.findFirstFocusInDirection(scope, TraversalDirection.down),
        equals(upperLeftNode),
      );
      expect(
        policy.findFirstFocusInDirection(scope, TraversalDirection.left),
        equals(upperRightNode),
      );
      expect(
        policy.findFirstFocusInDirection(scope, TraversalDirection.right),
        equals(upperLeftNode),
      );
    });

    testWidgets('Can find focus when policy data dirty', (WidgetTester tester) async {
      final focusTop = FocusNode(debugLabel: 'top');
      addTearDown(focusTop.dispose);
      final focusCenter = FocusNode(debugLabel: 'center');
      addTearDown(focusCenter.dispose);
      final focusBottom = FocusNode(debugLabel: 'bottom');
      addTearDown(focusBottom.dispose);

      final FocusTraversalPolicy policy = ReadingOrderTraversalPolicy();
      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: policy,
          child: FocusScope(
            debugLabel: 'Scope',
            child: Column(
              children: <Widget>[
                Focus(focusNode: focusTop, child: const SizedBox(width: 100, height: 100)),
                Focus(focusNode: focusCenter, child: const SizedBox(width: 100, height: 100)),
                Focus(focusNode: focusBottom, child: const SizedBox(width: 100, height: 100)),
              ],
            ),
          ),
        ),
      );

      focusTop.requestFocus();
      final FocusNode scope = focusTop.enclosingScope!;

      scope.focusInDirection(TraversalDirection.down);
      scope.focusInDirection(TraversalDirection.down);

      await tester.pump();
      expect(focusBottom.hasFocus, isTrue);

      // Remove center focus node.
      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: policy,
          child: FocusScope(
            debugLabel: 'Scope',
            child: Column(
              children: <Widget>[
                Focus(focusNode: focusTop, child: const SizedBox(width: 100, height: 100)),
                Focus(focusNode: focusBottom, child: const SizedBox(width: 100, height: 100)),
              ],
            ),
          ),
        ),
      );

      expect(focusBottom.hasFocus, isTrue);
      scope.focusInDirection(TraversalDirection.up);
      await tester.pump();

      expect(focusCenter.hasFocus, isFalse);
      expect(focusTop.hasFocus, isTrue);
    });

    testWidgets(
      'Focus traversal actions are invoked when shortcuts are used.',
      (WidgetTester tester) async {
        final GlobalKey upperLeftKey = GlobalKey(debugLabel: 'upperLeftKey');
        final GlobalKey upperRightKey = GlobalKey(debugLabel: 'upperRightKey');
        final GlobalKey lowerLeftKey = GlobalKey(debugLabel: 'lowerLeftKey');
        final GlobalKey lowerRightKey = GlobalKey(debugLabel: 'lowerRightKey');

        await tester.pumpWidget(
          TestWidgetsApp(
            home: Directionality(
              textDirection: TextDirection.ltr,
              child: FocusScope(
                debugLabel: 'scope',
                child: Column(
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Focus(
                          autofocus: true,
                          debugLabel: 'upperLeft',
                          child: SizedBox(width: 100, height: 100, key: upperLeftKey),
                        ),
                        Focus(
                          debugLabel: 'upperRight',
                          child: SizedBox(width: 100, height: 100, key: upperRightKey),
                        ),
                      ],
                    ),
                    Row(
                      children: <Widget>[
                        Focus(
                          debugLabel: 'lowerLeft',
                          child: SizedBox(width: 100, height: 100, key: lowerLeftKey),
                        ),
                        Focus(
                          debugLabel: 'lowerRight',
                          child: SizedBox(width: 100, height: 100, key: lowerRightKey),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        expect(Focus.of(upperLeftKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        expect(Focus.of(upperRightKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        expect(Focus.of(lowerLeftKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        expect(Focus.of(lowerRightKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        expect(Focus.of(upperLeftKey.currentContext!).hasPrimaryFocus, isTrue);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
        expect(Focus.of(lowerRightKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
        expect(Focus.of(lowerLeftKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
        expect(Focus.of(upperRightKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
        expect(Focus.of(upperLeftKey.currentContext!).hasPrimaryFocus, isTrue);

        // Traverse in a direction
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        expect(Focus.of(upperRightKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        expect(Focus.of(lowerRightKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        expect(Focus.of(lowerLeftKey.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        expect(Focus.of(upperLeftKey.currentContext!).hasPrimaryFocus, isTrue);
      },
      // https://github.com/flutter/flutter/issues/35347
      skip: isBrowser,
      variant: KeySimulatorTransitModeVariant.all(),
    );

    testWidgets(
      'Focus traversal actions works when current focus skip traversal',
      (WidgetTester tester) async {
        final GlobalKey key1 = GlobalKey(debugLabel: 'key1');
        final GlobalKey key2 = GlobalKey(debugLabel: 'key2');
        final GlobalKey key3 = GlobalKey(debugLabel: 'key3');

        await tester.pumpWidget(
          TestWidgetsApp(
            home: Directionality(
              textDirection: TextDirection.ltr,
              child: FocusScope(
                debugLabel: 'scope',
                child: Column(
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Focus(
                          autofocus: true,
                          skipTraversal: true,
                          debugLabel: '1',
                          child: SizedBox(width: 100, height: 100, key: key1),
                        ),
                        Focus(
                          debugLabel: '2',
                          child: SizedBox(width: 100, height: 100, key: key2),
                        ),
                        Focus(
                          debugLabel: '3',
                          child: SizedBox(width: 100, height: 100, key: key3),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        expect(Focus.of(key1.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        expect(Focus.of(key2.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        expect(Focus.of(key3.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        // Skips key 1 because it skips traversal.
        expect(Focus.of(key2.currentContext!).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        expect(Focus.of(key3.currentContext!).hasPrimaryFocus, isTrue);
      },
      // https://github.com/flutter/flutter/issues/35347
      skip: isBrowser,
      variant: KeySimulatorTransitModeVariant.all(),
    );

    testWidgets(
      'Focus traversal inside a vertical scrollable scrolls to stay visible.',
      (WidgetTester tester) async {
        final List<int> items = List<int>.generate(11, (int index) => index).toList();
        final List<FocusNode> nodes = List<FocusNode>.generate(
          11,
          (int index) => FocusNode(debugLabel: 'Item ${index + 1}'),
        ).toList();
        addTearDown(() {
          for (final node in nodes) {
            node.dispose();
          }
        });
        final topNode = FocusNode(debugLabel: 'Header');
        addTearDown(topNode.dispose);
        final bottomNode = FocusNode(debugLabel: 'Footer');
        addTearDown(bottomNode.dispose);
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          TestWidgetsApp(
            home: Column(
              children: <Widget>[
                Focus(focusNode: topNode, child: Container(height: 100)),
                Expanded(
                  child: ListView(
                    controller: controller,
                    children: items.map<Widget>((int item) {
                      return Focus(focusNode: nodes[item], child: Container(height: 100));
                    }).toList(),
                  ),
                ),
                Focus(focusNode: bottomNode, child: Container(height: 100)),
              ],
            ),
          ),
        );

        // Start at the top
        expect(controller.offset, equals(0.0));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(topNode.hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));

        // Enter the list.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(nodes[0].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));

        // Go down until we hit the bottom of the visible area.
        for (var i = 1; i <= 3; ++i) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump();
          expect(controller.offset, equals(0.0), reason: 'Focusing item $i caused a scroll');
        }

        // Now keep going down, and the scrollable should scroll automatically.
        for (var i = 4; i <= 10; ++i) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump();
          final double expectedOffset = 100.0 * (i - 5) + 200.0;
          expect(
            controller.offset,
            equals(expectedOffset),
            reason: "Focusing item $i didn't cause a scroll to $expectedOffset",
          );
        }

        // Now go one more, and see that the footer gets focused.

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(bottomNode.hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(100.0 * (10 - 5) + 200.0));

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(nodes[10].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(100.0 * (10 - 5) + 200.0));

        // Now reverse directions and go back to the top.

        // These should not cause a scroll.
        final double lowestOffset = controller.offset;
        for (var i = 10; i >= 8; --i) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pump();
          expect(
            controller.offset,
            equals(lowestOffset),
            reason: 'Focusing item $i caused a scroll',
          );
        }

        // These should all cause a scroll.
        for (var i = 7; i >= 1; --i) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pump();
          final double expectedOffset = 100.0 * (i - 1);
          expect(
            controller.offset,
            equals(expectedOffset),
            reason: "Focusing item $i didn't cause a scroll",
          );
        }

        // Back at the top.
        expect(nodes[0].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));

        // Now we jump to the header.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(topNode.hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));
      },
      // https://github.com/flutter/flutter/issues/35347
      skip: isBrowser,
      variant: KeySimulatorTransitModeVariant.all(),
    );

    testWidgets(
      'Focus traversal inside a horizontal scrollable scrolls to stay visible.',
      (WidgetTester tester) async {
        final List<int> items = List<int>.generate(11, (int index) => index).toList();
        final List<FocusNode> nodes = List<FocusNode>.generate(
          11,
          (int index) => FocusNode(debugLabel: 'Item ${index + 1}'),
        ).toList();
        addTearDown(() {
          for (final node in nodes) {
            node.dispose();
          }
        });
        final leftNode = FocusNode(debugLabel: 'Left Side');
        addTearDown(leftNode.dispose);
        final rightNode = FocusNode(debugLabel: 'Right Side');
        addTearDown(rightNode.dispose);
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          TestWidgetsApp(
            home: Row(
              children: <Widget>[
                Focus(focusNode: leftNode, child: Container(width: 100)),
                Expanded(
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    controller: controller,
                    children: items.map<Widget>((int item) {
                      return Focus(focusNode: nodes[item], child: Container(width: 100));
                    }).toList(),
                  ),
                ),
                Focus(focusNode: rightNode, child: Container(width: 100)),
              ],
            ),
          ),
        );

        // Start at the right
        expect(controller.offset, equals(0.0));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(leftNode.hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));

        // Enter the list.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(nodes[0].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));

        // Go right until we hit the right of the visible area.
        for (var i = 1; i <= 5; ++i) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          expect(controller.offset, equals(0.0), reason: 'Focusing item $i caused a scroll');
        }

        // Now keep going right, and the scrollable should scroll automatically.
        for (var i = 6; i <= 10; ++i) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          final double expectedOffset = 100.0 * (i - 5);
          expect(
            controller.offset,
            equals(expectedOffset),
            reason: "Focusing item $i didn't cause a scroll to $expectedOffset",
          );
        }

        // Now go one more, and see that the right edge gets focused.

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(rightNode.hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(100.0 * 5));

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(nodes[10].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(100.0 * 5));

        // Now reverse directions and go back to the left.

        // These should not cause a scroll.
        final double lowestOffset = controller.offset;
        for (var i = 10; i >= 7; --i) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pump();
          expect(
            controller.offset,
            equals(lowestOffset),
            reason: 'Focusing item $i caused a scroll',
          );
        }

        // These should all cause a scroll.
        for (var i = 6; i >= 1; --i) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pump();
          final double expectedOffset = 100.0 * (i - 1);
          expect(
            controller.offset,
            equals(expectedOffset),
            reason: "Focusing item $i didn't cause a scroll",
          );
        }

        // Back at the left side of the scrollable.
        expect(nodes[0].hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));

        // Now we jump to the left edge of the app.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(leftNode.hasPrimaryFocus, isTrue);
        expect(controller.offset, equals(0.0));
      },
      // https://github.com/flutter/flutter/issues/35347
      skip: isBrowser,
      variant: KeySimulatorTransitModeVariant.all(),
    );

    testWidgets(
      'Focus traversal with horizontal scrollables inside a vertical scrollable handles vertical navigation correctly',
      (WidgetTester tester) async {
        // Tester view size is 800x600.

        const double cellHeight = 100;

        const rowCount = 10;
        const buttonsPerRow = 5;

        // Create focus nodes for all elements.
        final stickyButtonNode = FocusNode(debugLabel: 'Sticky Button');
        addTearDown(stickyButtonNode.dispose);

        final gridNodes = List<List<FocusNode>>.generate(
          rowCount,
          (int row) => List<FocusNode>.generate(
            buttonsPerRow,
            (int col) => FocusNode(debugLabel: 'Button $row-$col'),
          ),
        );
        addTearDown(() {
          for (final FocusNode node in gridNodes.flattened) {
            node.dispose();
          }
        });

        final verticalController = ScrollController();
        addTearDown(verticalController.dispose);

        final horizontalControllers = List<ScrollController>.generate(
          rowCount,
          (int index) => ScrollController(debugLabel: 'Horizontal Controller $index'),
        );
        addTearDown(() {
          for (final controller in horizontalControllers) {
            controller.dispose();
          }
        });

        await tester.pumpWidget(
          TestWidgetsApp(
            home: Column(
              children: <Widget>[
                Focus(
                  focusNode: stickyButtonNode,
                  child: Container(height: cellHeight, color: const Color(0xFF0000FF)),
                ),
                Expanded(
                  child: ListView.separated(
                    controller: verticalController,
                    itemCount: rowCount,
                    separatorBuilder: (_, _) => const SizedBox(height: 32),
                    itemBuilder: (BuildContext context, int rowIndex) {
                      return SizedBox(
                        height: cellHeight,
                        child: ListView.builder(
                          controller: horizontalControllers[rowIndex],
                          scrollDirection: Axis.horizontal,
                          itemCount: buttonsPerRow,
                          itemBuilder: (BuildContext context, int colIndex) {
                            return Focus(
                              focusNode: gridNodes[rowIndex][colIndex],
                              child: Container(
                                width: cellHeight,
                                height: cellHeight,
                                color: getTestColor(rowIndex),
                              ),
                            );
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );

        // Start by focusing the sticky button.
        stickyButtonNode.requestFocus();
        await tester.pump();
        expect(stickyButtonNode.hasPrimaryFocus, isTrue);

        // Navigate down to the first row - should focus one of the widgets in the first row.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();

        // Find which column in the first row got focused.
        var focusedColumn = -1;
        for (var col = 0; col < buttonsPerRow; col++) {
          if (gridNodes[0][col].hasPrimaryFocus) {
            focusedColumn = col;
            break;
          }
        }
        expect(focusedColumn, greaterThanOrEqualTo(0)); // Ensure something in first row is focused.

        // Navigate down through the rows.
        for (var row = 1; row < rowCount; row++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump();
          expect(gridNodes[row][focusedColumn].hasPrimaryFocus, isTrue);
          // Verify vertical scroll happened from the 5th row onwards (500px).
          if (row >= 5) {
            expect(verticalController.offset, greaterThan(0));
          }
        }

        // Navigate back up - should go to previous rows, not sticky button.
        for (int row = rowCount - 2; row >= 0; row--) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pump();
          expect(gridNodes[row][focusedColumn].hasPrimaryFocus, isTrue);
        }

        // Only now should we reach the sticky button.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(stickyButtonNode.hasPrimaryFocus, isTrue);
      },
      // https://github.com/flutter/flutter/issues/35347
      skip: isBrowser,
      variant: KeySimulatorTransitModeVariant.all(),
    );

    testWidgets(
      'Focus traversal with vertical scrollables inside a horizontal scrollable handles horizontal navigation correctly',
      (WidgetTester tester) async {
        // Tester view size is 800x600.

        const double cellWidth = 100;

        const columnCount = 10;
        const buttonsPerColumn = 10;

        // Create focus nodes for all elements.
        final stickyButtonNode = FocusNode(debugLabel: 'Sticky Button');
        addTearDown(stickyButtonNode.dispose);

        final gridNodes = List<List<FocusNode>>.generate(
          columnCount,
          (int column) => List<FocusNode>.generate(
            buttonsPerColumn,
            (int row) => FocusNode(debugLabel: 'Button $column-$row'),
          ),
        );
        addTearDown(() {
          for (final FocusNode node in gridNodes.flattened) {
            node.dispose();
          }
        });

        final horizontalController = ScrollController();
        addTearDown(horizontalController.dispose);

        final verticalControllers = List<ScrollController>.generate(
          columnCount,
          (int index) => ScrollController(debugLabel: 'Vertical Controller $index'),
        );
        addTearDown(() {
          for (final controller in verticalControllers) {
            controller.dispose();
          }
        });

        await tester.pumpWidget(
          TestWidgetsApp(
            home: Row(
              children: <Widget>[
                Focus(
                  focusNode: stickyButtonNode,
                  child: Container(width: cellWidth, color: const Color(0xFF0000FF)),
                ),
                Expanded(
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    controller: horizontalController,
                    itemCount: columnCount,
                    separatorBuilder: (_, _) => const SizedBox(width: 32),
                    itemBuilder: (BuildContext context, int columnIndex) {
                      return SizedBox(
                        width: cellWidth,
                        child: ListView.builder(
                          controller: verticalControllers[columnIndex],
                          itemCount: buttonsPerColumn,
                          itemBuilder: (BuildContext context, int rowIndex) {
                            return Focus(
                              focusNode: gridNodes[columnIndex][rowIndex],
                              child: Container(
                                width: cellWidth,
                                height: cellWidth,
                                color: const Color(0xFFFF0000),
                              ),
                            );
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );

        // Start by focusing the sticky button.
        stickyButtonNode.requestFocus();
        await tester.pump();
        expect(stickyButtonNode.hasPrimaryFocus, isTrue);

        // Navigate right to the first column - should focus one of the widgets in the first column.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();

        // Find which row in the first column got focused.
        var focusedRow = -1;
        for (var row = 0; row < buttonsPerColumn; row++) {
          if (gridNodes[0][row].hasPrimaryFocus) {
            focusedRow = row;
            break;
          }
        }
        expect(focusedRow, greaterThanOrEqualTo(0)); // Ensure something in first column is focused.

        // Navigate right through the columns.
        for (var column = 1; column < columnCount; column++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          expect(gridNodes[column][focusedRow].hasPrimaryFocus, isTrue);
          // Verify horizontal scroll happened from the 7th column onwards (700px).
          if (column >= 6) {
            expect(horizontalController.offset, greaterThan(0));
          }
        }

        // Navigate back left - should go to previous columns, not sticky button.
        for (int column = columnCount - 2; column >= 0; column--) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pump();
          expect(gridNodes[column][focusedRow].hasPrimaryFocus, isTrue);
        }

        // Only now should we reach the sticky button.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(stickyButtonNode.hasPrimaryFocus, isTrue);
      },
      // https://github.com/flutter/flutter/issues/35347
      skip: isBrowser,
      variant: KeySimulatorTransitModeVariant.all(),
    );

    testWidgets('Arrow focus traversal actions can be re-enabled for text fields.', (
      WidgetTester tester,
    ) async {
      final GlobalKey upperLeftKey = GlobalKey(debugLabel: 'upperLeftKey');
      final GlobalKey upperRightKey = GlobalKey(debugLabel: 'upperRightKey');
      final GlobalKey lowerLeftKey = GlobalKey(debugLabel: 'lowerLeftKey');
      final GlobalKey lowerRightKey = GlobalKey(debugLabel: 'lowerRightKey');

      final controller1 = TextEditingController();
      addTearDown(controller1.dispose);
      final controller2 = TextEditingController();
      addTearDown(controller2.dispose);
      final controller3 = TextEditingController();
      addTearDown(controller3.dispose);
      final controller4 = TextEditingController();
      addTearDown(controller4.dispose);

      final focusNodeUpperLeft = FocusNode(debugLabel: 'upperLeft');
      addTearDown(focusNodeUpperLeft.dispose);
      final focusNodeUpperRight = FocusNode(debugLabel: 'upperRight');
      addTearDown(focusNodeUpperRight.dispose);
      final focusNodeLowerLeft = FocusNode(debugLabel: 'lowerLeft');
      addTearDown(focusNodeLowerLeft.dispose);
      final focusNodeLowerRight = FocusNode(debugLabel: 'lowerRight');
      addTearDown(focusNodeLowerRight.dispose);

      Widget generateTestWidgets(bool ignoreTextFields) {
        final shortcuts = <ShortcutActivator, Intent>{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): DirectionalFocusIntent(
            TraversalDirection.left,
            ignoreTextFields: ignoreTextFields,
          ),
          const SingleActivator(LogicalKeyboardKey.arrowRight): DirectionalFocusIntent(
            TraversalDirection.right,
            ignoreTextFields: ignoreTextFields,
          ),
          const SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(
            TraversalDirection.down,
            ignoreTextFields: ignoreTextFields,
          ),
          const SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(
            TraversalDirection.up,
            ignoreTextFields: ignoreTextFields,
          ),
        };

        return TestWidgetsApp(
          home: Shortcuts(
            shortcuts: shortcuts,
            child: FocusScope(
              debugLabel: 'scope',
              child: Column(
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      SizedBox.square(
                        dimension: 100.0,
                        child: EditableText(
                          autofocus: true,
                          key: upperLeftKey,
                          controller: controller1,
                          focusNode: focusNodeUpperLeft,
                          cursorColor: const Color(0xffffffff),
                          backgroundCursorColor: const Color(0xff808080),
                          style: const TextStyle(),
                        ),
                      ),
                      SizedBox.square(
                        dimension: 100.0,
                        child: EditableText(
                          key: upperRightKey,
                          controller: controller2,
                          focusNode: focusNodeUpperRight,
                          cursorColor: const Color(0xffffffff),
                          backgroundCursorColor: const Color(0xff808080),
                          style: const TextStyle(),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: <Widget>[
                      SizedBox.square(
                        dimension: 100.0,
                        child: EditableText(
                          key: lowerLeftKey,
                          controller: controller3,
                          focusNode: focusNodeLowerLeft,
                          cursorColor: const Color(0xffffffff),
                          backgroundCursorColor: const Color(0xff808080),
                          style: const TextStyle(),
                        ),
                      ),
                      SizedBox.square(
                        dimension: 100.0,
                        child: EditableText(
                          key: lowerRightKey,
                          controller: controller4,
                          focusNode: focusNodeLowerRight,
                          cursorColor: const Color(0xffffffff),
                          backgroundCursorColor: const Color(0xff808080),
                          style: const TextStyle(),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(generateTestWidgets(false));

      expect(focusNodeUpperLeft.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      expect(focusNodeUpperRight.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(focusNodeLowerRight.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      expect(focusNodeLowerLeft.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      expect(focusNodeUpperLeft.hasPrimaryFocus, isTrue);

      await tester.pumpWidget(generateTestWidgets(true));

      expect(focusNodeUpperLeft.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      expect(focusNodeUpperRight.hasPrimaryFocus, isFalse);
      expect(focusNodeUpperLeft.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(focusNodeLowerRight.hasPrimaryFocus, isFalse);
      expect(focusNodeUpperLeft.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      expect(focusNodeLowerLeft.hasPrimaryFocus, isFalse);
      expect(focusNodeUpperLeft.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      expect(focusNodeUpperLeft.hasPrimaryFocus, isTrue);
    }, variant: KeySimulatorTransitModeVariant.all());

    testWidgets('Focus traversal does not break when no focusable is available on a WidgetsApp', (
      WidgetTester tester,
    ) async {
      final events = <Object>[];

      await tester.pumpWidget(TestWidgetsApp(home: Container()));

      HardwareKeyboard.instance.addHandler((KeyEvent event) {
        events.add(event);
        return true;
      });

      await tester.idle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.idle();

      expect(events.length, 2);
    }, variant: KeySimulatorTransitModeVariant.all());

    testWidgets('Focus traversal does not throw when no focusable is available in a group', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const TestWidgetsApp(
          home: SizedBox.expand(child: Center(child: Text('title'))),
        ),
      );
      final FocusNode? initialFocus = primaryFocus;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(primaryFocus, equals(initialFocus));
    });

    testWidgets('Focus traversal does not break when no focusable is available on a WidgetsApp', (
      WidgetTester tester,
    ) async {
      final events = <KeyEvent>[];

      await tester.pumpWidget(const TestWidgetsApp(home: Placeholder()));

      HardwareKeyboard.instance.addHandler((KeyEvent event) {
        events.add(event);
        return true;
      });

      await tester.idle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.idle();

      expect(events.length, 2);
    }, variant: KeySimulatorTransitModeVariant.all());

    testWidgets('Custom requestFocusCallback gets called on focusInDirection up/down/left/right.', (
      WidgetTester tester,
    ) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final testNode1 = FocusNode(debugLabel: 'Focus Node');
      addTearDown(testNode1.dispose);
      var calledCallback = false;

      await tester.pumpWidget(
        FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(
            requestFocusCallback:
                (
                  FocusNode node, {
                  double? alignment,
                  ScrollPositionAlignmentPolicy? alignmentPolicy,
                  Curve? curve,
                  Duration? duration,
                }) {
                  calledCallback = true;
                },
          ),
          child: FocusScope(
            debugLabel: 'key1',
            child: Focus(key: key1, focusNode: testNode1, child: Container()),
          ),
        ),
      );

      final Element element = tester.element(find.byKey(key1));
      final FocusNode scope = FocusScope.of(element);
      scope.focusInDirection(TraversalDirection.up);

      await tester.pump();

      expect(calledCallback, isTrue);

      calledCallback = false;

      scope.focusInDirection(TraversalDirection.down);
      await tester.pump();

      expect(calledCallback, isTrue);

      calledCallback = false;

      scope.focusInDirection(TraversalDirection.left);
      await tester.pump();

      expect(calledCallback, isTrue);

      scope.focusInDirection(TraversalDirection.right);
      await tester.pump();

      expect(calledCallback, isTrue);
    });
  });

  group(FocusTraversalGroup, () {
    testWidgets("Focus traversal group doesn't introduce a Semantics node", (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      await tester.pumpWidget(FocusTraversalGroup(child: Container()));
      final expectedSemantics = TestSemantics.root();
      expect(semantics, hasSemantics(expectedSemantics));
      semantics.dispose();
    });

    testWidgets(
      "Descendants of FocusTraversalGroup aren't focusable if descendantsAreFocusable is false.",
      (WidgetTester tester) async {
        final GlobalKey key1 = GlobalKey(debugLabel: '1');
        final GlobalKey key2 = GlobalKey(debugLabel: '2');
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);
        bool? gotFocus;

        await tester.pumpWidget(
          FocusTraversalGroup(
            descendantsAreFocusable: false,
            child: Focus(
              onFocusChange: (bool focused) => gotFocus = focused,
              child: Focus(
                key: key1,
                focusNode: focusNode,
                child: Container(key: key2),
              ),
            ),
          ),
        );

        final Element childWidget = tester.element(find.byKey(key1));
        final FocusNode unfocusableNode = Focus.of(childWidget);
        final Element containerWidget = tester.element(find.byKey(key2));
        final FocusNode containerNode = Focus.of(containerWidget);

        unfocusableNode.requestFocus();
        await tester.pump();

        expect(gotFocus, isNull);
        expect(containerNode.hasFocus, isFalse);
        expect(unfocusableNode.hasFocus, isFalse);

        containerNode.requestFocus();
        await tester.pump();

        expect(gotFocus, isNull);
        expect(containerNode.hasFocus, isFalse);
        expect(unfocusableNode.hasFocus, isFalse);
      },
    );

    testWidgets('Group applies correct policy if focus tree is different from widget tree.', (
      WidgetTester tester,
    ) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final GlobalKey key3 = GlobalKey(debugLabel: '3');
      final GlobalKey key4 = GlobalKey(debugLabel: '4');
      final focusNode = FocusNode(debugLabel: 'child');
      addTearDown(focusNode.dispose);
      final parentFocusNode = FocusNode(debugLabel: 'parent');
      addTearDown(parentFocusNode.dispose);

      await tester.pumpWidget(
        Column(
          children: <Widget>[
            FocusTraversalGroup(
              policy: WidgetOrderTraversalPolicy(),
              child: Focus(
                child: Focus.withExternalFocusNode(
                  key: key1,
                  // This makes focusNode be a child of parentFocusNode instead
                  // of the surrounding Focus.
                  parentNode: parentFocusNode,
                  focusNode: focusNode,
                  child: Container(key: key2),
                ),
              ),
            ),
            FocusTraversalGroup(
              policy: SkipAllButFirstAndLastPolicy(),
              child: FocusScope(
                child: Focus.withExternalFocusNode(
                  key: key3,
                  focusNode: parentFocusNode,
                  child: Container(key: key4),
                ),
              ),
            ),
          ],
        ),
      );

      expect(focusNode.parent, equals(parentFocusNode));
      expect(
        FocusTraversalGroup.maybeOf(key2.currentContext!),
        const TypeMatcher<SkipAllButFirstAndLastPolicy>(),
      );
      expect(
        FocusTraversalGroup.of(key2.currentContext!),
        const TypeMatcher<SkipAllButFirstAndLastPolicy>(),
      );
    });

    testWidgets(
      'Group parentNode attaches the group to the given node instead of the enclosing scope.',
      (WidgetTester tester) async {
        final parentNode = FocusScopeNode(debugLabel: 'parent');
        addTearDown(parentNode.dispose);
        final childNode = FocusNode(debugLabel: 'child');
        addTearDown(childNode.dispose);
        final GlobalKey key = GlobalKey();

        await tester.pumpWidget(
          FocusScope.withExternalFocusNode(
            focusScopeNode: parentNode,
            child: FocusScope(
              // Without parentNode, this group would attach under the enclosing
              // FocusScope above. parentNode reparents it to the root scope.
              child: FocusTraversalGroup(
                parentNode: FocusManager.instance.rootScope,
                child: Focus(
                  focusNode: childNode,
                  child: SizedBox(key: key),
                ),
              ),
            ),
          ),
        );

        // The group's node (the parent of childNode) is attached to the root
        // scope, not to the enclosing parentNode.
        final FocusNode groupNode = childNode.parent!;
        expect(groupNode.parent, equals(FocusManager.instance.rootScope));
        expect(parentNode.descendants, isNot(contains(childNode)));
      },
    );

    testWidgets(
      "Descendants of FocusTraversalGroup aren't traversable if descendantsAreTraversable is false.",
      (WidgetTester tester) async {
        final node1 = FocusNode();
        addTearDown(node1.dispose);
        final node2 = FocusNode();
        addTearDown(node2.dispose);

        await tester.pumpWidget(
          FocusTraversalGroup(
            descendantsAreTraversable: false,
            child: Column(
              children: <Widget>[
                Focus(focusNode: node1, child: Container()),
                Focus(focusNode: node2, child: Container()),
              ],
            ),
          ),
        );

        node1.requestFocus();
        await tester.pump();

        expect(node1.hasPrimaryFocus, isTrue);
        expect(node2.hasPrimaryFocus, isFalse);

        expect(primaryFocus!.nextFocus(), isFalse);
        await tester.pump();

        expect(node1.hasPrimaryFocus, isTrue);
        expect(node2.hasPrimaryFocus, isFalse);
      },
    );

    testWidgets(
      "FocusTraversalGroup with skipTraversal for all descendants set to true doesn't cause an exception.",
      (WidgetTester tester) async {
        final node1 = FocusNode();
        addTearDown(node1.dispose);
        final node2 = FocusNode();
        addTearDown(node2.dispose);

        await tester.pumpWidget(
          FocusTraversalGroup(
            child: Column(
              children: <Widget>[
                Focus(skipTraversal: true, focusNode: node1, child: Container()),
                Focus(skipTraversal: true, focusNode: node2, child: Container()),
              ],
            ),
          ),
        );

        node1.requestFocus();
        await tester.pump();

        expect(node1.hasPrimaryFocus, isTrue);
        expect(node2.hasPrimaryFocus, isFalse);

        expect(primaryFocus!.nextFocus(), isFalse);
        await tester.pump();

        expect(node1.hasPrimaryFocus, isTrue);
        expect(node2.hasPrimaryFocus, isFalse);
      },
    );

    testWidgets("Nested FocusTraversalGroup with unfocusable children doesn't assert.", (
      WidgetTester tester,
    ) async {
      final GlobalKey key1 = GlobalKey(debugLabel: '1');
      final GlobalKey key2 = GlobalKey(debugLabel: '2');
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      bool? gotFocus;

      await tester.pumpWidget(
        FocusTraversalGroup(
          child: Column(
            children: <Widget>[
              Focus(autofocus: true, child: Container()),
              FocusTraversalGroup(
                descendantsAreFocusable: false,
                child: Focus(
                  onFocusChange: (bool focused) => gotFocus = focused,
                  child: Focus(
                    key: key1,
                    focusNode: focusNode,
                    child: Container(key: key2),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      final Element childWidget = tester.element(find.byKey(key1));
      final FocusNode unfocusableNode = Focus.of(childWidget);
      final Element containerWidget = tester.element(find.byKey(key2));
      final FocusNode containerNode = Focus.of(containerWidget);

      await tester.pump();
      primaryFocus!.nextFocus();

      expect(gotFocus, isNull);
      expect(containerNode.hasFocus, isFalse);
      expect(unfocusableNode.hasFocus, isFalse);

      containerNode.requestFocus();
      await tester.pump();

      expect(gotFocus, isNull);
      expect(containerNode.hasFocus, isFalse);
      expect(unfocusableNode.hasFocus, isFalse);
    });

    testWidgets("Empty FocusTraversalGroup doesn't cause an exception.", (
      WidgetTester tester,
    ) async {
      final GlobalKey key = GlobalKey(debugLabel: 'Test Key');
      final focusNode = FocusNode(debugLabel: 'Test Node');
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        FocusTraversalGroup(
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: Column(
              children: <Widget>[
                FocusTraversalGroup(child: Container(key: key)),
                Focus(focusNode: focusNode, autofocus: true, child: Container()),
              ],
            ),
          ),
        ),
      );

      await tester.pump();
      primaryFocus!.nextFocus();
      await tester.pump();
      expect(primaryFocus, equals(focusNode));
    });
  });

  group(RawKeyboardListener, () {
    testWidgets('Raw keyboard listener introduces a Semantics node by default', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(RawKeyboardListener(focusNode: focusNode, child: Container()));
      final expectedSemantics = TestSemantics.root(
        children: <TestSemantics>[
          TestSemantics.rootChild(
            flags: <SemanticsFlag>[SemanticsFlag.isFocusable],
            actions: <SemanticsAction>[SemanticsAction.focus],
          ),
        ],
      );
      expect(
        semantics,
        hasSemantics(expectedSemantics, ignoreId: true, ignoreRect: true, ignoreTransform: true),
      );
      semantics.dispose();
    });

    testWidgets("Raw keyboard listener doesn't introduce a Semantics node when specified", (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        RawKeyboardListener(focusNode: focusNode, includeSemantics: false, child: Container()),
      );
      final expectedSemantics = TestSemantics.root();
      expect(semantics, hasSemantics(expectedSemantics));
      semantics.dispose();
    });
  });

  group(ExcludeFocusTraversal, () {
    testWidgets("Descendants aren't traversable", (WidgetTester tester) async {
      final node1 = FocusNode(debugLabel: 'node 1');
      addTearDown(node1.dispose);
      final node2 = FocusNode(debugLabel: 'node 2');
      addTearDown(node2.dispose);
      final node3 = FocusNode(debugLabel: 'node 3');
      addTearDown(node3.dispose);
      final node4 = FocusNode(debugLabel: 'node 4');
      addTearDown(node4.dispose);

      await tester.pumpWidget(
        FocusTraversalGroup(
          child: Column(
            children: <Widget>[
              Focus(autofocus: true, focusNode: node1, child: Container()),
              ExcludeFocusTraversal(
                child: Focus(
                  focusNode: node2,
                  child: Focus(focusNode: node3, child: Container()),
                ),
              ),
              Focus(focusNode: node4, child: Container()),
            ],
          ),
        ),
      );
      await tester.pump();

      expect(node1.hasPrimaryFocus, isTrue);
      expect(node2.hasPrimaryFocus, isFalse);
      expect(node3.hasPrimaryFocus, isFalse);
      expect(node4.hasPrimaryFocus, isFalse);

      node1.nextFocus();
      await tester.pump();

      expect(node1.hasPrimaryFocus, isFalse);
      expect(node2.hasPrimaryFocus, isFalse);
      expect(node3.hasPrimaryFocus, isFalse);
      expect(node4.hasPrimaryFocus, isTrue);
    });

    testWidgets("Doesn't introduce a Semantics node", (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);
      await tester.pumpWidget(ExcludeFocusTraversal(child: Container()));
      final expectedSemantics = TestSemantics.root();
      expect(semantics, hasSemantics(expectedSemantics));
      semantics.dispose();
    });
  });

  // Tests that Flutter allows the focus to escape the app. This is the default
  // behavior on the web, since on the web the app is always embedded into some
  // surrounding UI. There's at least the browser UI for the address bar and
  // tabs. If Flutter Web is embedded into a custom element, there could be
  // other focusable HTML elements surrounding Flutter.
  //
  // See also: https://github.com/flutter/flutter/issues/114463
  testWidgets('Default route edge traversal behavior', (WidgetTester tester) async {
    final nodeA = FocusNode();
    addTearDown(nodeA.dispose);
    final nodeB = FocusNode();
    addTearDown(nodeB.dispose);

    Future<bool> nextFocus() async {
      final result = Actions.invoke(primaryFocus!.context!, const NextFocusIntent())! as bool;
      await tester.pump();
      return result;
    }

    Future<bool> previousFocus() async {
      final result = Actions.invoke(primaryFocus!.context!, const PreviousFocusIntent())! as bool;
      await tester.pump();
      return result;
    }

    await tester.pumpWidget(
      TestWidgetsApp(
        home: Column(
          children: <Widget>[
            TestButton(focusNode: nodeA, child: const Text('A'), onPressed: () {}),
            TestButton(focusNode: nodeB, child: const Text('B'), onPressed: () {}),
          ],
        ),
      ),
    );

    nodeA.requestFocus();
    await tester.pump();

    expect(nodeA.hasFocus, true);
    expect(nodeB.hasFocus, false);

    // A -> B
    expect(await nextFocus(), isTrue);
    expect(nodeA.hasFocus, false);
    expect(nodeB.hasFocus, true);

    // A <- B
    expect(await previousFocus(), isTrue);
    expect(nodeA.hasFocus, true);
    expect(nodeB.hasFocus, false);

    // A -> B
    expect(await nextFocus(), isTrue);
    expect(nodeA.hasFocus, false);
    expect(nodeB.hasFocus, true);

    // B ->
    //   * on mobile: cycle back to A
    //   * on web: let the focus escape the app
    expect(await nextFocus(), !kIsWeb);
    expect(nodeA.hasFocus, !kIsWeb);
    expect(nodeB.hasFocus, false);

    // Start with A again, but wrap around in the opposite direction
    nodeA.requestFocus();
    await tester.pump();
    expect(await previousFocus(), !kIsWeb);
    expect(nodeA.hasFocus, false);
    expect(nodeB.hasFocus, !kIsWeb);
  });

  // This test creates a FocusScopeNode configured to traverse focus in a closed
  // loop. After traversing one loop, it changes the behavior to `leaveFlutterView` and `stop`,
  // then verifies that the new behavior did indeed take effect.
  testWidgets('FocusScopeNode.traversalEdgeBehavior takes effect after update', (
    WidgetTester tester,
  ) async {
    final scope = FocusScopeNode();
    addTearDown(scope.dispose);
    expect(scope.traversalEdgeBehavior, TraversalEdgeBehavior.closedLoop);

    final nodeA = FocusNode();
    addTearDown(nodeA.dispose);
    final nodeB = FocusNode();
    addTearDown(nodeB.dispose);

    Future<bool> nextFocus() async {
      final result = Actions.invoke(primaryFocus!.context!, const NextFocusIntent())! as bool;
      await tester.pump();
      return result;
    }

    Future<bool> previousFocus() async {
      final result = Actions.invoke(primaryFocus!.context!, const PreviousFocusIntent())! as bool;
      await tester.pump();
      return result;
    }

    await tester.pumpWidget(
      TestWidgetsApp(
        home: Focus(
          focusNode: scope,
          child: Column(
            children: <Widget>[
              TestButton(focusNode: nodeA, child: const Text('A'), onPressed: () {}),
              TestButton(focusNode: nodeB, child: const Text('B'), onPressed: () {}),
            ],
          ),
        ),
      ),
    );

    nodeA.requestFocus();
    await tester.pump();

    expect(nodeA.hasFocus, true);
    expect(nodeB.hasFocus, false);

    // A -> B
    expect(await nextFocus(), isTrue);
    expect(nodeA.hasFocus, false);
    expect(nodeB.hasFocus, true);

    // A <- B (wrap around)
    expect(await nextFocus(), isTrue);
    expect(nodeA.hasFocus, true);
    expect(nodeB.hasFocus, false);

    // Change the behavior and verify that the new behavior is in effect.
    scope.traversalEdgeBehavior = TraversalEdgeBehavior.leaveFlutterView;
    expect(scope.traversalEdgeBehavior, TraversalEdgeBehavior.leaveFlutterView);

    // A -> B
    expect(await nextFocus(), isTrue);
    expect(nodeA.hasFocus, false);
    expect(nodeB.hasFocus, true);

    // B -> escape the view
    expect(await nextFocus(), false);
    expect(nodeA.hasFocus, false);
    expect(nodeB.hasFocus, false);

    // Change the behavior and verify that the new behavior is in effect.
    scope.traversalEdgeBehavior = TraversalEdgeBehavior.stop;
    expect(scope.traversalEdgeBehavior, TraversalEdgeBehavior.stop);

    // B -> A, but stop at the edge
    nodeB.requestFocus();
    await tester.pump();
    expect(nodeB.hasFocus, true);
    expect(await nextFocus(), false);
    expect(nodeA.hasFocus, false);
    expect(nodeB.hasFocus, true);

    // Change the behavior back to closedLoop and verify it's in effect. Also,
    // this time traverse in the opposite direction.
    nodeA.requestFocus();
    await tester.pump();
    expect(nodeA.hasFocus, true);
    scope.traversalEdgeBehavior = TraversalEdgeBehavior.closedLoop;
    expect(scope.traversalEdgeBehavior, TraversalEdgeBehavior.closedLoop);
    expect(await previousFocus(), true);
    expect(nodeA.hasFocus, false);
    expect(nodeB.hasFocus, true);
  });

  testWidgets('NextFocusAction converts invoke result to KeyEventResult', (
    WidgetTester tester,
  ) async {
    expect(
      NextFocusAction().toKeyEventResult(const NextFocusIntent(), true),
      KeyEventResult.handled,
    );
    expect(
      NextFocusAction().toKeyEventResult(const NextFocusIntent(), false),
      KeyEventResult.skipRemainingHandlers,
    );
  });

  testWidgets('PreviousFocusAction converts invoke result to KeyEventResult', (
    WidgetTester tester,
  ) async {
    expect(
      PreviousFocusAction().toKeyEventResult(const PreviousFocusIntent(), true),
      KeyEventResult.handled,
    );
    expect(
      PreviousFocusAction().toKeyEventResult(const PreviousFocusIntent(), false),
      KeyEventResult.skipRemainingHandlers,
    );
  });

  testWidgets('RequestFocusAction calls the RequestFocusIntent.requestFocusCallback', (
    WidgetTester tester,
  ) async {
    var calledCallback = false;
    final nodeA = FocusNode();
    addTearDown(nodeA.dispose);

    await tester.pumpWidget(
      TestWidgetsApp(
        home: SingleChildScrollView(
          child: TestButton(focusNode: nodeA, child: const Text('A'), onPressed: () {}),
        ),
      ),
    );

    RequestFocusAction().invoke(RequestFocusIntent(nodeA));
    await tester.pump();
    expect(nodeA.hasFocus, isTrue);

    nodeA.unfocus();
    await tester.pump();
    expect(nodeA.hasFocus, isFalse);

    final focusIntentWithCallback = RequestFocusIntent(
      nodeA,
      requestFocusCallback:
          (
            FocusNode node, {
            double? alignment,
            ScrollPositionAlignmentPolicy? alignmentPolicy,
            Curve? curve,
            Duration? duration,
          }) => calledCallback = true,
    );

    RequestFocusAction().invoke(focusIntentWithCallback);
    await tester.pump();
    expect(calledCallback, isTrue);
  });

  testWidgets('Edge cases for inDirection', (WidgetTester tester) async {
    List<bool?> focus = _createFocusTracker(6);
    final nodes = List<FocusNode>.generate(6, (int index) => FocusNode(debugLabel: 'Node $index'));
    final childScope = FocusScopeNode(debugLabel: 'Child Scope');
    addTearDown(() {
      for (final node in nodes) {
        node.dispose();
      }
      childScope.dispose();
    });

    Focus makeFocus(int index) {
      return Focus(
        debugLabel: '[$index]',
        focusNode: nodes[index],
        onFocusChange: (bool isFocused) => focus[index] = isFocused,
        child: const SizedBox(width: 100, height: 100),
      );
    }

    Future<void> pumpApp() async {
      /// Layout is:
      ///          [0]
      /// ---------Child FocusScope---------
      ///          [1]
      ///          [2]
      ///              [3]
      /// ---------Child FocusScope End---------
      ///          [4] [5]
      Widget home = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(mainAxisAlignment: MainAxisAlignment.center, children: <Widget>[makeFocus(0)]),
          FocusScope(
            node: childScope,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                makeFocus(1),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    makeFocus(2),
                    Padding(padding: const EdgeInsets.only(top: 100), child: makeFocus(3)),
                  ],
                ),
              ],
            ),
          ),
          Row(children: <Widget>[makeFocus(4), makeFocus(5)]),
        ],
      );
      // Prevent the arrow keys from scrolling on the web.
      if (isBrowser) {
        home = Shortcuts(
          shortcuts: const <ShortcutActivator, Intent>{
            SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(
              TraversalDirection.up,
            ),
            SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(
              TraversalDirection.down,
            ),
          },
          child: home,
        );
      }
      await tester.pumpWidget(TestWidgetsApp(home: home));
    }

    await pumpApp();

    void clear() {
      focus = _createFocusTracker(focus.length);
    }

    Future<void> resetTo(int index) async {
      nodes[index].requestFocus();
      await tester.pump();
      clear();
    }

    // childScope's directionalTraversalEdgeBehavior is TraversalEdgeBehavior.stop
    // focus is should not change
    childScope.directionalTraversalEdgeBehavior = TraversalEdgeBehavior.stop;
    await resetTo(3);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focus, orderedEquals(<bool?>[null, null, null, null, null, null]));
    clear();
    await resetTo(1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(focus, orderedEquals(<bool?>[null, null, null, null, null, null]));
    clear();

    // childScope's directionalTraversalEdgeBehavior is TraversalEdgeBehavior.closedLoop
    // focus is should change in a loop
    childScope.directionalTraversalEdgeBehavior = TraversalEdgeBehavior.closedLoop;
    await resetTo(3);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focus, orderedEquals(<bool?>[null, true, null, false, null, null]));
    clear();
    await resetTo(1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(focus, orderedEquals(<bool?>[null, false, true, null, null, null]));
    clear();

    // childScope's directionalTraversalEdgeBehavior is TraversalEdgeBehavior.parentScope
    // focus can change to the parent scope
    childScope.directionalTraversalEdgeBehavior = TraversalEdgeBehavior.parentScope;
    await resetTo(3);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focus, orderedEquals(<bool?>[null, null, null, false, null, true]));
    clear();
    await resetTo(1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(focus, orderedEquals(<bool?>[true, false, null, null, null, null]));
    clear();

    // childScope's directionalTraversalEdgeBehavior is TraversalEdgeBehavior.leaveFlutterView
    // focus will be lost
    childScope.directionalTraversalEdgeBehavior = TraversalEdgeBehavior.leaveFlutterView;
    await resetTo(3);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focus, orderedEquals(<bool?>[null, null, null, false, null, null]));
    clear();
    await resetTo(1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(focus, orderedEquals(<bool?>[null, false, null, null, null, null]));
    clear();
  });

  testWidgets('When there is no focused node, the focus can be set to the FocusScopeNode.', (
    WidgetTester tester,
  ) async {
    final scope = FocusScopeNode();
    final childScope = FocusScopeNode();
    final nodeA = FocusNode();
    addTearDown(() {
      scope.dispose();
      childScope.dispose();
      nodeA.dispose();
    });
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FocusScope(
          node: scope,
          child: FocusScope(
            node: childScope,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Focus(focusNode: nodeA, child: const Text('A')),
            ),
          ),
        ),
      ),
    );
    expect(scope.focusInDirection(TraversalDirection.down), isTrue);
    await tester.pump();
    expect(childScope.hasFocus, isTrue);
    expect(nodeA.hasFocus, isFalse);
  });

  testWidgets('GIVEN onFocusNodeCreated is not null '
      'THEN it is called when the FocusTraversalGroup is built', (WidgetTester tester) async {
    FocusNode? node;
    await tester.pumpWidget(
      FocusTraversalGroup(
        onFocusNodeCreated: (FocusNode createdNode) => node = createdNode,
        child: const SizedBox.shrink(),
      ),
    );
    await tester.pumpAndSettle();
    expect(node, isNotNull);
  });

  testWidgets(
    'GIVEN a FocusScope with no focusable descendants '
    'WHEN the user presses TAB to navigate focus '
    'THEN focus should skip the scope and land on the next focusable widget without requiring multiple TAB presses',
    (WidgetTester tester) async {
      final enabledButton1Node = FocusNode();
      addTearDown(enabledButton1Node.dispose);

      final enabledButton2Node = FocusNode();
      addTearDown(enabledButton2Node.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                TestButton(
                  focusNode: enabledButton1Node,
                  onPressed: () {}, // enabled
                  child: const Text('Enabled Button 1'),
                ),
                FocusTraversalGroup(
                  child: const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      TestButton(child: Text('Disabled Button 1')),
                      SizedBox(height: 16),
                      TestButton(child: Text('Disabled Button 2')),
                    ],
                  ),
                ),
                TestButton(
                  focusNode: enabledButton2Node,
                  onPressed: () {}, // enabled
                  child: const Text('Enabled Button 2'),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(enabledButton1Node.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(enabledButton2Node.hasPrimaryFocus, isTrue);
    },
  );
}

class TestPage<T> extends Page<T> {
  const TestPage({required this.child, super.key, super.name});

  final Widget child;

  @override
  Route<T> createRoute(BuildContext context) {
    return PageRouteBuilder<T>(
      settings: this,
      pageBuilder:
          (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
          ) => child,
    );
  }
}

/// Used to test removal of nodes while sorting.
class SkipAllButFirstAndLastPolicy extends FocusTraversalPolicy
    with DirectionalFocusTraversalPolicyMixin {
  @override
  Iterable<FocusNode> sortDescendants(Iterable<FocusNode> descendants, FocusNode currentNode) {
    return <FocusNode>[
      descendants.first,
      if (currentNode != descendants.first && currentNode != descendants.last) currentNode,
      descendants.last,
    ];
  }
}

class _FilterCandidatePolicy extends WidgetOrderTraversalPolicy {
  @override
  Iterable<FocusNode> sortDescendants(Iterable<FocusNode> descendants, FocusNode currentNode) {
    return descendants.where((FocusNode node) => node.debugLabel != 'filtered');
  }
}

/// Creates a list of [length] to track focus changes during the test suite.
List<bool?> _createFocusTracker(int length) => List<bool?>.generate(length, (int index) => null);
