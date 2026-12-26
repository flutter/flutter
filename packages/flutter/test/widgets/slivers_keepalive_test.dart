// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Sliver with keep alive without key - should dispose after reordering', (
    WidgetTester tester,
  ) async {
    var childList = <Widget>[
      const WidgetTest0(text: 'child 0', keepAlive: true),
      const WidgetTest1(text: 'child 1', keepAlive: true),
      const WidgetTest2(text: 'child 2', keepAlive: true),
    ];
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 2'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsNothing);

    expect(state0.hasBeenDisposed, true);
    expect(state2.hasBeenDisposed, false);
  });

  testWidgets('Sliver without keep alive without key - should dispose after reordering', (
    WidgetTester tester,
  ) async {
    var childList = <Widget>[
      const WidgetTest0(text: 'child 0'),
      const WidgetTest1(text: 'child 1'),
      const WidgetTest2(text: 'child 2'),
    ];
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 2'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsNothing);

    expect(state0.hasBeenDisposed, true);
    expect(state2.hasBeenDisposed, false);
  });

  testWidgets('Sliver without keep alive with key - should dispose after reordering', (
    WidgetTester tester,
  ) async {
    var childList = <Widget>[
      WidgetTest0(text: 'child 0', key: GlobalKey()),
      WidgetTest1(text: 'child 1', key: GlobalKey()),
      WidgetTest2(text: 'child 2', key: GlobalKey()),
    ];
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 2'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsNothing);

    expect(state0.hasBeenDisposed, true);
    expect(state2.hasBeenDisposed, false);
  });

  testWidgets('Sliver with keep alive with key - should not dispose after reordering', (
    WidgetTester tester,
  ) async {
    var childList = <Widget>[
      WidgetTest0(text: 'child 0', key: GlobalKey(), keepAlive: true),
      WidgetTest1(text: 'child 1', key: GlobalKey(), keepAlive: true),
      WidgetTest2(text: 'child 2', key: GlobalKey(), keepAlive: true),
    ];
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 2'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);
    expect(state0.hasBeenDisposed, false);
    expect(state2.hasBeenDisposed, false);
  });

  testWidgets('Sliver with keep alive with Unique key - should not dispose after reordering', (
    WidgetTester tester,
  ) async {
    var childList = <Widget>[
      WidgetTest0(text: 'child 0', key: UniqueKey(), keepAlive: true),
      WidgetTest1(text: 'child 1', key: UniqueKey(), keepAlive: true),
      WidgetTest2(text: 'child 2', key: UniqueKey(), keepAlive: true),
    ];
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 2'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);
    expect(state0.hasBeenDisposed, false);
    expect(state2.hasBeenDisposed, false);
  });

  testWidgets('Sliver with keep alive with Value key - should not dispose after reordering', (
    WidgetTester tester,
  ) async {
    var childList = <Widget>[
      const WidgetTest0(text: 'child 0', key: ValueKey<int>(0), keepAlive: true),
      const WidgetTest1(text: 'child 1', key: ValueKey<int>(1), keepAlive: true),
      const WidgetTest2(text: 'child 2', key: ValueKey<int>(2), keepAlive: true),
    ];
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 2'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);
    expect(state0.hasBeenDisposed, false);
    expect(state2.hasBeenDisposed, false);
  });

  testWidgets('Sliver complex case 1', (WidgetTester tester) async {
    var childList = <Widget>[
      WidgetTest0(text: 'child 0', key: GlobalKey(), keepAlive: true),
      WidgetTest1(text: 'child 1', key: GlobalKey(), keepAlive: true),
      const WidgetTest2(text: 'child 2', keepAlive: true),
    ];
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 2'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest1State state1 = tester.state(find.byType(WidgetTest1));
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 2', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);

    childList = createSwitchedChildList(childList, 1, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsOneWidget);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    expect(state0.hasBeenDisposed, false);
    expect(state1.hasBeenDisposed, false);
    // Child 2 does not have a key.
    expect(state2.hasBeenDisposed, true);
  });

  testWidgets('Sliver complex case 2', (WidgetTester tester) async {
    var childList = <Widget>[
      WidgetTest0(text: 'child 0', key: GlobalKey(), keepAlive: true),
      WidgetTest1(text: 'child 1', key: UniqueKey()),
      const WidgetTest2(text: 'child 2', keepAlive: true),
    ];
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 2'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    final _WidgetTest1State state1 = tester.state(find.byType(WidgetTest1));
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 2', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);

    childList = createSwitchedChildList(childList, 1, 2);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingChildListTest(children: childList));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    expect(state0.hasBeenDisposed, false);
    expect(state1.hasBeenDisposed, true);
    expect(state2.hasBeenDisposed, true);
  });

  testWidgets('Sliver with SliverChildBuilderDelegate', (WidgetTester tester) async {
    var childList = <Widget>[
      WidgetTest0(text: 'child 0', key: UniqueKey(), keepAlive: true),
      WidgetTest1(text: 'child 1', key: GlobalKey()),
      const WidgetTest2(text: 'child 2', keepAlive: true),
    ];
    await tester.pumpWidget(SwitchingChildBuilderTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildBuilderTest(children: childList));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 2'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingChildBuilderTest(children: childList));
    final _WidgetTest1State state1 = tester.state(find.byType(WidgetTest1));
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 2', skipOffstage: false), findsNothing);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);

    childList = createSwitchedChildList(childList, 1, 2);
    await tester.pumpWidget(SwitchingChildBuilderTest(children: childList));
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 0', skipOffstage: false), findsOneWidget);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingChildBuilderTest(children: childList));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1', skipOffstage: false), findsNothing);
    expect(find.text('child 2', skipOffstage: false), findsNothing);

    expect(state0.hasBeenDisposed, false);
    expect(state1.hasBeenDisposed, true);
    expect(state2.hasBeenDisposed, true);
  });

  testWidgets('SliverFillViewport should not dispose widget with key during in screen reordering', (
    WidgetTester tester,
  ) async {
    var childList = <Widget>[
      WidgetTest0(text: 'child 0', key: UniqueKey(), keepAlive: true),
      WidgetTest1(text: 'child 1', key: UniqueKey()),
      const WidgetTest2(text: 'child 2', keepAlive: true),
    ];
    await tester.pumpWidget(SwitchingChildListTest(viewportFraction: 0.1, children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    final _WidgetTest1State state1 = tester.state(find.byType(WidgetTest1));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 2'), findsOneWidget);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingChildListTest(viewportFraction: 0.1, children: childList));

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingChildListTest(viewportFraction: 0.1, children: childList));

    childList = createSwitchedChildList(childList, 1, 2);
    await tester.pumpWidget(SwitchingChildListTest(viewportFraction: 0.1, children: childList));

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingChildListTest(viewportFraction: 0.1, children: childList));

    expect(state0.hasBeenDisposed, false);
    expect(state1.hasBeenDisposed, false);
    expect(state2.hasBeenDisposed, true);
  });

  testWidgets('SliverList should not dispose widget with key during in screen reordering', (
    WidgetTester tester,
  ) async {
    var childList = <Widget>[
      WidgetTest0(text: 'child 0', key: UniqueKey(), keepAlive: true),
      const WidgetTest1(text: 'child 1', keepAlive: true),
      WidgetTest2(text: 'child 2', key: UniqueKey()),
    ];
    await tester.pumpWidget(SwitchingSliverListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    final _WidgetTest1State state1 = tester.state(find.byType(WidgetTest1));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 2'), findsOneWidget);

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingSliverListTest(children: childList));

    childList = createSwitchedChildList(childList, 1, 2);
    await tester.pumpWidget(SwitchingSliverListTest(children: childList));

    childList = createSwitchedChildList(childList, 1, 2);
    await tester.pumpWidget(SwitchingSliverListTest(children: childList));

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingSliverListTest(children: childList));

    childList = createSwitchedChildList(childList, 0, 2);
    await tester.pumpWidget(SwitchingSliverListTest(children: childList));

    childList = createSwitchedChildList(childList, 0, 1);
    await tester.pumpWidget(SwitchingSliverListTest(children: childList));
    expect(state0.hasBeenDisposed, false);
    expect(state1.hasBeenDisposed, true);
    expect(state2.hasBeenDisposed, false);
  });

  testWidgets('SliverList remove child from child list', (WidgetTester tester) async {
    var childList = <Widget>[
      WidgetTest0(text: 'child 0', key: UniqueKey(), keepAlive: true),
      const WidgetTest1(text: 'child 1', keepAlive: true),
      WidgetTest2(text: 'child 2', key: UniqueKey()),
    ];
    await tester.pumpWidget(SwitchingSliverListTest(children: childList));
    final _WidgetTest0State state0 = tester.state(find.byType(WidgetTest0));
    final _WidgetTest1State state1 = tester.state(find.byType(WidgetTest1));
    final _WidgetTest2State state2 = tester.state(find.byType(WidgetTest2));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 2'), findsOneWidget);

    childList = createSwitchedChildList(childList, 0, 1);
    childList.removeAt(2);
    await tester.pumpWidget(SwitchingSliverListTest(children: childList));
    expect(find.text('child 0'), findsOneWidget);
    expect(find.text('child 1'), findsOneWidget);
    expect(find.text('child 2'), findsNothing);
    expect(state0.hasBeenDisposed, false);
    expect(state1.hasBeenDisposed, true);
    expect(state2.hasBeenDisposed, true);
  });

  testWidgets('SliverList without an item count builds each item once if nothing is kept alive', (
    WidgetTester tester,
  ) async {
    final list = _TestList(tester);
    await list.pump(
      cacheExtent: 0,
      hasItemCount: false,
      itemBuilder: (int item) => _buildItem(item, keepAlive: false),
    );
    await list.jumpTo(39950);
    list.setState(() {});
    await tester.pump();
    expect(list.builtItems, <int>[399, 400, 401, 402, 403, 404, 405]);
  });

  group('SliverList with a far kept-alive child', () {
    // Building every child between the kept-alive child and the viewport builds more
    // than 300 items.
    final Matcher hasOnlyVisibleItems = hasLength(lessThan(60));

    testWidgets('replacing it builds only what is visible', (WidgetTester tester) async {
      final list = _TestList(tester);
      await list.pump(
        hasCallback: false,
        // A GlobalKey of a visible item does not matter.
        itemBuilder: (int item) =>
            _buildItem(item, key: item == 400 ? const GlobalObjectKey(400) : null),
      );
      final _WidgetTest0State state0 = tester.state(_findItem(0));
      await list.jumpTo(40000);
      expect(find.text('item 0'), findsNothing);
      expect(_findItem(0), findsOneWidget);

      list.setState(() => list.items[0] = 500);
      await tester.pump();
      expect(list.builtItems, hasOnlyVisibleItems);
      expect(list.topOf(400), 0);
      expect(state0.hasBeenDisposed, true);

      // The new item is built when it is scrolled into view.
      expect(_findItem(500), findsNothing);
      await list.jumpTo(0);
      expect(list.topOf(500), 0);
      expect(list.topOf(1), 100);
    });

    testWidgets('moving it builds only what is visible', (WidgetTester tester) async {
      final list = _TestList(tester);
      await list.pump(
        // The list does not need an item count, and a GlobalKey that the callback finds
        // does not matter.
        hasItemCount: false,
        itemBuilder: (int item) =>
            _buildItem(item, key: item == 0 ? const GlobalObjectKey(0) : null),
      );
      final _WidgetTest0State state0 = tester.state(_findItem(0));
      await list.jumpTo(40000);
      expect(find.text('item 0'), findsNothing);
      expect(_findItem(0), findsOneWidget);

      list.setState(() => list.items.insert(0, 500));
      await tester.pump();
      expect(list.builtItems, hasOnlyVisibleItems);
      expect(list.builtItems, isNot(contains(500)));
      expect(list.topOf(399), 0);
      expect(tester.state(_findItem(0)), same(state0));

      await list.jumpTo(0);
      expect(list.topOf(500), 0);
      expect(list.topOf(0), 100);
      expect(tester.state(_findItem(0)), same(state0));
    });

    testWidgets('moving it twice before the next layout builds only what is visible', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(itemBuilder: (int item) => _buildItem(item, height: item < 500 ? 100 : 150));
      final _WidgetTest0State state0 = tester.state(_findItem(0));
      await list.jumpTo(40000);

      list.setState(() => list.items.insert(0, 500));
      await tester.pump(null, EnginePhase.build);
      list.setState(() => list.items.insert(0, 501));
      await tester.pump();
      expect(list.builtItems, hasOnlyVisibleItems);
      expect(list.topOf(398), 0);

      await Scrollable.ensureVisible(state0.context);
      await tester.pump();
      expect(list.topOf(0), 0);

      // Visible children have moved out of the laid-out range when it moves again.
      await list.jumpTo(40000);
      list.setState(() {
        list.items.insert(450, list.items.removeAt(405));
        list.items.insert(3, list.items.removeAt(402));
      });
      await tester.pump(null, EnginePhase.build);
      list.setState(() => list.items.insert(0, 502));
      await tester.pump();
      expect(list.builtItems, hasOnlyVisibleItems);
      expect(list.topOf(395), 0);
      expect(tester.state(_findItem(0)), same(state0));
    });

    testWidgets('moving it twice before the next layout does not scroll the list', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        cacheExtent: 0,
        itemBuilder: (int item) =>
            _buildItem(item, height: item < 500 ? 600 : 700, keepAlive: item == 10),
      );
      await list.jumpTo(6000);
      await list.jumpTo(0);

      // It replaces the only visible child, and a new child replaces it at index 10.
      list.setState(() => list.items.insert(0, list.items.removeAt(10)));
      await tester.pump(null, EnginePhase.build);
      list.setState(() => list.items.insert(0, 500));
      await tester.pump();
      expect(list.topOf(500), 0);
    });

    testWidgets('moving it again after it was visible builds only what is visible', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        cacheExtent: 0,
        itemBuilder: (int item) => _buildItem(item, keepAlive: item >= 100 && item < 110),
      );
      await list.jumpTo(10000);
      await list.jumpTo(40000);
      list.setState(() => list.items.insert(0, 500));
      await tester.pump();

      // All visible items were moved while they were far away.
      await list.jumpTo(10100);
      expect(list.topOf(100), 0);
      list.setState(() => list.items.insert(0, 501));
      await tester.pump();
      expect(list.builtItems, hasOnlyVisibleItems);
      expect(list.topOf(99), 0);
    });

    testWidgets('swapping it with a visible child builds only what is visible', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        itemBuilder: (int item) =>
            _buildItem(item, height: item < 300 ? 100 : 300, keepAlive: item == 0 || item > 400),
      );
      await list.jumpTo(60000);

      // Index 0 always has a layout offset, so item 0 first moves to index 1.
      list.setState(() => list.items.insert(0, 500));
      await tester.pump();
      final double top = list.topOf(400);
      final _WidgetTest0State state402 = tester.state(_findItem(402));
      for (final item in <int>[401, 402]) {
        list.builtItems.clear();
        list.setState(() {
          list.items[list.items.indexOf(item)] = list.items[1];
          list.items[1] = item;
        });
        await tester.pump();
        expect(list.builtItems, hasOnlyVisibleItems);
        expect(list.topOf(400), top);
      }

      await Scrollable.ensureVisible(state402.context);
      await tester.pump();
      expect(find.text('item 402'), findsOneWidget);
    });

    testWidgets('moving kept-alive children to every visible index builds only what is new', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(itemBuilder: (int item) => _buildItem(item, keepAlive: true));
      for (double offset = 35000; offset <= 40000; offset += 500) {
        await list.jumpTo(offset);
      }

      // Layout can start from the new children before the visible indices.
      final int childCount = find.byType(WidgetTest0, skipOffstage: false).evaluate().length;
      list.setState(() {
        list.items.insertAll(0, List<int>.generate(20, (int index) => index + 500));
      });
      await tester.pump();
      expect(list.builtItems.skip(childCount), hasOnlyVisibleItems);
      expect(list.topOf(380), 0);
    });

    testWidgets('moving many far children to the visible indices does not build all items', (
      WidgetTester tester,
    ) async {
      // Only item 392 has no child between the far children and the viewport.
      final list = _TestList(tester);
      await list.pump(
        itemBuilder: (int item) => _buildItem(item, keepAlive: item > 300 && item != 392),
      );
      await list.jumpTo(49400);
      for (double offset = 35000; offset <= 40000; offset += 500) {
        await list.jumpTo(offset);
      }
      expect(_findItem(392), findsNothing);
      expect(_findItem(499), findsOneWidget);

      // There is no visible child left from which layout can start.
      final int childCount = find.byType(WidgetTest0, skipOffstage: false).evaluate().length;
      list.setState(() {
        list.items.insertAll(0, List<int>.generate(30, (int index) => index + 500));
      });
      await tester.pump();
      expect(list.builtItems.skip(childCount), hasOnlyVisibleItems);
    });

    for (final hasItemCount in <bool>[true, false]) {
      testWidgets(
        'moving it in a list that gets shorter does not build all items, item count: $hasItemCount',
        (WidgetTester tester) async {
          final list = _TestList(tester);
          await list.pump(
            bottomPadding: 2000,
            hasItemCount: hasItemCount,
            itemBuilder: (int item) => _buildItem(item, keepAlive: item == 490),
          );
          await list.jumpTo(49000);
          await list.jumpTo(51000);
          expect(_findItem(490), findsOneWidget);

          // Layout cannot start from the last child because its index does not exist
          // anymore.
          list.setState(() => list.items.removeAt(0));
          await tester.pump();
          expect(list.builtItems, hasOnlyVisibleItems);
        },
      );
    }

    testWidgets('children that are kept alive next to the visible ones are still replaced', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        itemBuilder: (int item) =>
            _buildItem(item, height: item < 500 ? 100 : 300, keepAlive: item < 500),
      );
      // The first items are far away until the list is scrolled back.
      await list.jumpTo(40000);
      list.setState(() => list.items.insert(0, 500));
      await tester.pump();
      for (double offset = 0; offset <= 5000; offset += 500) {
        await list.jumpTo(offset);
      }
      expect(list.topOf(47), 0);

      list.setState(() => list.items.insert(0, 501));
      await tester.pump();
      // Layout starts from the new child at index 1.
      expect(list.topOf(44), 0);
    });

    testWidgets('children on screen are still replaced', (WidgetTester tester) async {
      double height = 100;
      final list = _TestList(tester);
      await list.pump(cacheExtent: 0, itemBuilder: (int item) => _buildItem(item, height: height));
      await list.jumpTo(39950);
      expect(list.topOf(399), -50);

      list.setState(() {
        height = 150;
        list.items.insert(0, 500);
      });
      await tester.pump();
      // The first child gets the layout offset of the child that it replaces.
      expect(list.topOf(398), -50);
    });

    testWidgets('an item that is added while it moves can be scrolled into view', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump();
      await list.jumpTo(list.controller.position.maxScrollExtent);
      final double maxScrollExtent = list.controller.position.maxScrollExtent;

      // The visible items keep their indices.
      list.setState(() {
        list.items
          ..insert(5, list.items.removeAt(0))
          ..add(500);
      });
      await tester.pump();
      expect(list.builtItems, hasOnlyVisibleItems);
      expect(list.controller.position.maxScrollExtent, maxScrollExtent + 100);
    });

    testWidgets('can be revealed after it was moved', (WidgetTester tester) async {
      final list = _TestList(tester);
      await list.pump(
        itemBuilder: (int item) =>
            _buildItem(item, height: item < 300 ? 100 : 300, keepAlive: item == 200),
      );
      await list.jumpTo(20000);
      final _WidgetTest0State state200 = tester.state(_findItem(200));
      await list.jumpTo(60000);

      list.setState(() => list.items.insert(0, 500));
      await tester.pump();
      await Scrollable.ensureVisible(state200.context);
      await tester.pump();
      expect(find.text('item 200'), findsOneWidget);
    });

    testWidgets('can be revealed after it was moved next to the visible items and moved again', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump();
      final _WidgetTest0State state0 = tester.state(_findItem(0));
      await list.jumpTo(40000);

      // Index 394 is directly before the first index that is laid out.
      list.setState(() => list.items.insert(394, list.items.removeAt(0)));
      await tester.pump();
      list.setState(() => list.items.removeAt(0));
      await tester.pump();
      await Scrollable.ensureVisible(state0.context);
      await tester.pump();
      expect(find.text('item 0'), findsOneWidget);
    });

    testWidgets('the last child can be revealed after it was moved in a list that is not visible', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        bottomPadding: 2000,
        itemBuilder: (int item) => _buildItem(item, keepAlive: item == 10 || item == 499),
      );
      await list.jumpTo(1000);
      await list.jumpTo(51000);
      final _WidgetTest0State state499 = tester.state(_findItem(499));

      // The last child only becomes kept alive in the next layout.
      list.setState(() => list.items.insert(10, list.items.removeAt(499)));
      await tester.pump();
      await Scrollable.ensureVisible(state499.context);
      await tester.pump();
      expect(list.topOf(499), 0);
    });

    testWidgets('moving it again after it was moved next to the visible items does not move them', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        itemBuilder: (int item) =>
            _buildItem(item, height: item < 100 ? 300 : 100, keepAlive: item == 50),
      );
      await list.jumpTo(15000);
      await list.jumpTo(60000);
      expect(list.topOf(400), 0);

      // Index 394 is directly before the first index that is laid out.
      list.setState(() => list.items.insert(394, list.items.removeAt(50)));
      await tester.pump();
      list.setState(() => list.items.insert(0, 500));
      await tester.pump();
      expect(list.topOf(399), 0);
    });

    testWidgets('replacing it after it was moved next to the visible items does not move them', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        itemBuilder: (int item) =>
            _buildItem(item, height: item < 100 ? 300 : 100, keepAlive: item == 402),
      );
      await list.jumpTo(60000);
      expect(list.topOf(400), 0);

      // Index 394 is directly before the first index that is laid out.
      list.setState(() => list.items.insert(394, list.items.removeAt(402)));
      await tester.pump();
      expect(list.topOf(399), 0);
      list.setState(() => list.items[394] = 500);
      await tester.pump();
      expect(list.topOf(399), 0);
    });

    testWidgets(
      'swapping out its render object after it was moved does not move the visible items',
      (WidgetTester tester) async {
        var isPadded = false;
        final list = _TestList(tester);
        await list.pump(
          // The render object cannot change if it is in a [RepaintBoundary].
          wrapItems: false,
          itemBuilder: (int item) {
            final Widget child = SizedBox(
              height: item < 300 ? 100 : 300,
              child: Text('item $item'),
            );
            return KeepAlive(
              key: ValueKey<int>(item),
              keepAlive: item == 0,
              child: isPadded ? Padding(padding: EdgeInsets.zero, child: child) : child,
            );
          },
        );
        await list.jumpTo(60000);
        list.setState(() => list.items.insert(0, 500));
        await tester.pump();
        expect(list.topOf(399), 0);

        list.setState(() => isPadded = true);
        await tester.pump();
        expect(list.builtItems, hasOnlyVisibleItems);
        expect(list.topOf(399), 0);
      },
    );

    testWidgets('removing it after it was moved does not move the visible items', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        itemBuilder: (int item) => _buildItem(
          item,
          key: item == 10 ? const GlobalObjectKey(10) : null,
          height: item < 300 ? 100 : 300,
          keepAlive: item == 10,
        ),
      );
      await list.jumpTo(1000);
      await list.jumpTo(60000);
      list.setState(() => list.items.insert(0, 500));
      await tester.pump();
      expect(list.topOf(399), 0);

      list.setState(() => list.items.remove(10));
      await tester.pump();
      expect(list.topOf(400), 0);
    });

    testWidgets('moving it twice updates the extent of a list that is not visible', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        bottomPadding: 2000,
        itemBuilder: (int item) =>
            _buildItem(item, height: item < 300 ? 100 : 300, keepAlive: item == 10),
      );
      await list.jumpTo(1000);
      await list.jumpTo(91000);
      final double maxScrollExtent = list.controller.position.maxScrollExtent;

      for (var i = 1; i <= 2; i += 1) {
        // Layout cannot start from the last child because its index does not exist anymore.
        list.setState(() => list.items.removeAt(0));
        await tester.pump();
        expect(list.controller.position.maxScrollExtent, maxScrollExtent - 100 * i);
      }
    });

    testWidgets('can be revealed after it was moved to the start of the list', (
      WidgetTester tester,
    ) async {
      final list = _TestList(tester);
      await list.pump(
        topPadding: 2000,
        itemBuilder: (int item) =>
            _buildItem(item, height: item < 300 ? 100 : 300, keepAlive: item == 100),
      );
      await list.jumpTo(12000);
      final _WidgetTest0State state100 = tester.state(_findItem(100));
      await list.jumpTo(62000);

      // The items before item 100 are smaller than the average item.
      list.setState(() => list.items.insert(1, list.items.removeAt(100)));
      await tester.pump();
      await Scrollable.ensureVisible(state100.context);
      await tester.pump();
      expect(find.text('item 100'), findsOneWidget);
    });

    testWidgets('is laid out after it was moved', (WidgetTester tester) async {
      double height = 100;
      final list = _TestList(tester);
      await list.pump(itemBuilder: (int item) => _buildItem(item, height: height));
      await list.jumpTo(40000);

      list.setState(() {
        height = 150;
        list.items.insert(0, 500);
      });
      await tester.pump();
      expect(tester.getSize(_findItem(0)).height, 150);

      // The items can still change.
      list.setState(() => height = 200);
      await tester.pump();
      list.setState(() => height = 250);
      await tester.pump();
      expect(tester.getSize(_findItem(0)).height, 250);
      expect(list.topOf(398), list.topOf(397) + 250);
    });

    testWidgets('is laid out after it was moved in a list that is not visible', (
      WidgetTester tester,
    ) async {
      double height = 100;
      final list = _TestList(tester);
      await list.pump(
        bottomPadding: 2000,
        itemBuilder: (int item) => _buildItem(item, height: height),
      );
      await list.jumpTo(51000);
      expect(find.byType(WidgetTest0), findsNothing);

      list.setState(() {
        height = 150;
        list.items.insert(0, 500);
      });
      await tester.pump();
      expect(tester.getSize(_findItem(0)).height, 150);
    });

    testWidgets('is not laid out off screen if nothing moves', (WidgetTester tester) async {
      double height = 100;
      final list = _TestList(tester);
      await list.pump(
        itemBuilder: (int item) =>
            _buildItem(item, height: height, keepAlive: item == 0 || item == 400),
      );
      await list.jumpTo(40000);
      list.setState(() => height = 150);
      await tester.pump();
      expect(tester.getSize(_findItem(0)).height, 100);

      list.setState(() => list.items.insert(0, 500));
      await tester.pump();
      expect(tester.getSize(_findItem(0)).height, 150);

      await list.jumpTo(10000);
      list.setState(() => height = 200);
      await tester.pump();
      expect(tester.getSize(_findItem(400)).height, 150);
    });

    testWidgets('is not onstage after it was moved', (WidgetTester tester) async {
      final list = _TestList(tester);
      await list.pump(
        cacheExtent: 0,
        itemBuilder: (int item) => _buildItem(item, height: item < 300 ? 100 : 300),
      );
      await list.jumpTo(60000);

      // The new index is below the viewport, but its estimated offset is not.
      list.setState(() => list.items.insert(402, list.items.removeAt(0)));
      await tester.pump();
      expect(_findItem(0), findsOneWidget);
      expect(find.text('item 0'), findsNothing);
    });

    for (final missingIndex in <int?>[null, -1]) {
      testWidgets(
        'keeps its state if it has a GlobalKey that is not found, missing index: $missingIndex',
        (WidgetTester tester) async {
          final list = _TestList(tester);
          await list.pump(
            missingIndex: missingIndex,
            // Item 0 is const because a widget that is rebuilt with its parent is only
            // kept alive after the layout.
            itemBuilder: (int item) => item == 0
                ? const SizedBox(
                    key: GlobalObjectKey('unknown'),
                    height: 100,
                    child: WidgetTest0(text: 'item 0', keepAlive: true),
                  )
                : _buildItem(item),
          );
          final _WidgetTest0State state0 = tester.state(_findItem(0));
          await list.jumpTo(40000);

          list.setState(() => list.items.insert(0, 500));
          await tester.pump();
          expect(tester.state(_findItem(0)), same(state0));
        },
      );
    }

    for (final isWrapped in <bool>[false, true]) {
      testWidgets(
        'keeps its state if a custom delegate returns it with a GlobalKey, wrapped: $isWrapped',
        (WidgetTester tester) async {
          const Widget child = AutomaticKeepAlive(
            key: GlobalObjectKey(0),
            child: SizedBox(height: 100, child: WidgetTest0(text: 'item 0', keepAlive: true)),
          );
          final Widget item0 = isWrapped ? KeyedSubtree.wrap(child, 0) : child;
          final list = _TestList(tester);
          await list.pump(
            hasCustomDelegate: true,
            itemBuilder: (int item) => item == 0 ? item0 : _buildItem(item),
          );
          final _WidgetTest0State state0 = tester.state(_findItem(0));
          await list.jumpTo(40000);

          list.setState(() => list.items.insert(0, 500));
          await tester.pump();
          expect(tester.state(_findItem(0)), same(state0));
        },
      );
    }

    for (final missingIndex in <int?>[null, -1]) {
      testWidgets(
        'replacing it does not affect a list with a fixed item extent, missing index: $missingIndex',
        (WidgetTester tester) async {
          final list = _TestList(tester);
          await list.pump(
            itemExtent: 100,
            missingIndex: missingIndex,
            // This requires a finite maximum height.
            itemBuilder: (int item) =>
                _buildItem(item, height: double.infinity, keepAlive: item < 2),
          );
          await list.jumpTo(40000);

          list.setState(() => list.items[0] = 500);
          await tester.pump();
          expect(tester.getSize(_findItem(1)).height, 100);
        },
      );
    }
  });
}

List<Widget> createSwitchedChildList(List<Widget> childList, int i, int j) {
  final Widget w = childList[i];
  childList[i] = childList[j];
  childList[j] = w;
  return List<Widget>.of(childList);
}

class SwitchingChildBuilderTest extends StatefulWidget {
  const SwitchingChildBuilderTest({required this.children, super.key});

  final List<Widget> children;

  @override
  State<SwitchingChildBuilderTest> createState() => _SwitchingChildBuilderTest();
}

class _SwitchingChildBuilderTest extends State<SwitchingChildBuilderTest> {
  late List<Widget> children;
  late Map<Key, int> _mapKeyToIndex;

  @override
  void initState() {
    super.initState();
    children = widget.children;
    _mapKeyToIndex = <Key, int>{};
    for (var index = 0; index < children.length; index += 1) {
      final Key? key = children[index].key;
      if (key != null) {
        _mapKeyToIndex[key] = index;
      }
    }
  }

  @override
  void didUpdateWidget(SwitchingChildBuilderTest oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.children != widget.children) {
      children = widget.children;
      _mapKeyToIndex = <Key, int>{};
      for (var index = 0; index < children.length; index += 1) {
        final Key? key = children[index].key;
        if (key != null) {
          _mapKeyToIndex[key] = index;
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          height: 100,
          child: CustomScrollView(
            cacheExtent: 0,
            slivers: <Widget>[
              SliverFillViewport(
                delegate: SliverChildBuilderDelegate(
                  (BuildContext context, int index) {
                    return children[index];
                  },
                  childCount: children.length,
                  findChildIndexCallback: (Key key) => _mapKeyToIndex[key] ?? -1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SwitchingChildListTest extends StatelessWidget {
  const SwitchingChildListTest({required this.children, this.viewportFraction = 1.0, super.key});

  final List<Widget> children;
  final double viewportFraction;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          height: 100,
          child: CustomScrollView(
            cacheExtent: 0,
            slivers: <Widget>[
              SliverFillViewport(
                viewportFraction: viewportFraction,
                delegate: SliverChildListDelegate(children),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SwitchingSliverListTest extends StatelessWidget {
  const SwitchingSliverListTest({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          height: 100,
          child: CustomScrollView(
            cacheExtent: 0,
            slivers: <Widget>[SliverList.list(children: children)],
          ),
        ),
      ),
    );
  }
}

class WidgetTest0 extends StatefulWidget {
  const WidgetTest0({required this.text, this.keepAlive = false, super.key});

  final String text;
  final bool keepAlive;

  @override
  State<WidgetTest0> createState() => _WidgetTest0State();
}

class _WidgetTest0State extends State<WidgetTest0> with AutomaticKeepAliveClientMixin {
  bool hasBeenDisposed = false;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Text(widget.text);
  }

  @override
  void dispose() {
    hasBeenDisposed = true;
    super.dispose();
  }

  @override
  bool get wantKeepAlive => widget.keepAlive;
}

class WidgetTest1 extends StatefulWidget {
  const WidgetTest1({required this.text, this.keepAlive = false, super.key});

  final String text;
  final bool keepAlive;

  @override
  State<WidgetTest1> createState() => _WidgetTest1State();
}

class _WidgetTest1State extends State<WidgetTest1> with AutomaticKeepAliveClientMixin {
  bool hasBeenDisposed = false;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Text(widget.text);
  }

  @override
  void dispose() {
    hasBeenDisposed = true;
    super.dispose();
  }

  @override
  bool get wantKeepAlive => widget.keepAlive;
}

class WidgetTest2 extends StatefulWidget {
  const WidgetTest2({required this.text, this.keepAlive = false, super.key});

  final String text;
  final bool keepAlive;

  @override
  State<WidgetTest2> createState() => _WidgetTest2State();
}

class _WidgetTest2State extends State<WidgetTest2> with AutomaticKeepAliveClientMixin {
  bool hasBeenDisposed = false;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Text(widget.text);
  }

  @override
  void dispose() {
    hasBeenDisposed = true;
    super.dispose();
  }

  @override
  bool get wantKeepAlive => widget.keepAlive;
}

// By default, only item 0 is kept alive.
Widget _buildItem(int item, {Key? key, double height = 100, bool? keepAlive}) {
  return SizedBox(
    key: key ?? ValueKey<int>(item),
    height: height,
    child: WidgetTest0(text: 'item $item', keepAlive: keepAlive ?? item == 0),
  );
}

Finder _findItem(int item) => find.widgetWithText(WidgetTest0, 'item $item', skipOffstage: false);

// Returns the items with their own keys, unlike [SliverChildBuilderDelegate], and
// does not find them.
class _TestDelegate extends SliverChildDelegate {
  const _TestDelegate(this.itemBuilder, this.items);

  final Widget Function(int item) itemBuilder;
  final List<int> items;

  @override
  int get estimatedChildCount => items.length;

  @override
  Widget? build(BuildContext context, int index) {
    if (index < 0 || index >= items.length) {
      return null;
    }
    return itemBuilder(items[index]);
  }

  @override
  bool shouldRebuild(_TestDelegate oldDelegate) => true;
}

// Shows the items 0 to 499 in a [ListView].
class _TestList {
  _TestList(this.tester);

  final WidgetTester tester;
  final ScrollController controller = ScrollController();
  List<int> items = List<int>.generate(500, (int index) => index);
  late StateSetter setState;

  // The items that were built since the last call to [jumpTo].
  final List<int> builtItems = <int>[];

  Future<void> pump({
    Widget Function(int item) itemBuilder = _buildItem,
    double? cacheExtent,
    double? itemExtent,
    double topPadding = 0,
    double bottomPadding = 0,
    bool hasItemCount = true,
    bool wrapItems = true,
    bool hasCallback = true,
    int? missingIndex,
    bool hasCustomDelegate = false,
  }) async {
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setter) {
            setState = setter;
            if (hasCustomDelegate) {
              return ListView.custom(
                controller: controller,
                childrenDelegate: _TestDelegate(itemBuilder, items),
              );
            }
            return ListView.builder(
              controller: controller,
              scrollCacheExtent: cacheExtent == null ? null : ScrollCacheExtent.pixels(cacheExtent),
              itemExtent: itemExtent,
              padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
              itemCount: hasItemCount ? items.length : null,
              addAutomaticKeepAlives: wrapItems,
              addRepaintBoundaries: wrapItems,
              addSemanticIndexes: wrapItems,
              findChildIndexCallback: !hasCallback
                  ? null
                  : (Key key) {
                      final int index = items.indexWhere(
                        (int item) => key == ValueKey<int>(item) || key == GlobalObjectKey(item),
                      );
                      return index == -1 ? missingIndex : index;
                    },
              itemBuilder: (BuildContext context, int index) {
                if (index >= items.length) {
                  return null;
                }
                builtItems.add(items[index]);
                return itemBuilder(items[index]);
              },
            );
          },
        ),
      ),
    );
  }

  Future<void> jumpTo(double offset) async {
    controller.jumpTo(offset);
    await tester.pump();
    builtItems.clear();
  }

  double topOf(int item) => tester.getTopLeft(find.text('item $item')).dy;
}
