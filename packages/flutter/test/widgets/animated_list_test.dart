// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Regression test for https://github.com/flutter/flutter/issues/100451
  testWidgets('SliverAnimatedList.builder respects findChildIndexCallback', (
    WidgetTester tester,
  ) async {
    var finderCalled = false;
    var itemCount = 7;
    late StateSetter stateSetter;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            stateSetter = setState;
            return CustomScrollView(
              slivers: <Widget>[
                SliverAnimatedList(
                  initialItemCount: itemCount,
                  itemBuilder: (BuildContext context, int index, Animation<double> animation) =>
                      Container(key: Key('$index'), height: 2000.0),
                  findChildIndexCallback: (Key key) {
                    finderCalled = true;
                    return null;
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
    expect(finderCalled, false);

    // Trigger update.
    stateSetter(() => itemCount = 77);
    await tester.pump();

    expect(finderCalled, true);
  });

  testWidgets('AnimatedList', (WidgetTester tester) async {
    Widget builder(BuildContext context, int index, Animation<double> animation) {
      return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
    }

    final listKey = GlobalKey<AnimatedListState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(key: listKey, initialItemCount: 2, itemBuilder: builder),
      ),
    );

    expect(
      find.byWidgetPredicate((Widget widget) {
        return widget is SliverAnimatedList &&
            widget.initialItemCount == 2 &&
            widget.itemBuilder == builder;
      }),
      findsOneWidget,
    );

    listKey.currentState!.insertItem(0);
    await tester.pump();
    expect(find.text('item 2'), findsOneWidget);

    listKey.currentState!.removeItem(2, (BuildContext context, Animation<double> animation) {
      return const SizedBox(height: 100.0, child: Center(child: Text('removing item')));
    }, duration: const Duration(milliseconds: 100));

    await tester.pump();
    expect(find.text('removing item'), findsOneWidget);
    expect(find.text('item 2'), findsNothing);

    await tester.pumpAndSettle();
    expect(find.text('removing item'), findsNothing);

    // Test for insertAllItems
    listKey.currentState!.insertAllItems(0, 2);
    await tester.pump();
    expect(find.text('item 2'), findsOneWidget);
    expect(find.text('item 3'), findsOneWidget);

    // Test for removeAllItems
    listKey.currentState!.removeAllItems((BuildContext context, Animation<double> animation) {
      return const SizedBox(height: 100.0, child: Center(child: Text('removing item')));
    }, duration: const Duration(milliseconds: 100));

    await tester.pump();
    expect(find.text('removing item'), findsWidgets);
    expect(find.text('item 0'), findsNothing);
    expect(find.text('item 1'), findsNothing);
    expect(find.text('item 2'), findsNothing);
    expect(find.text('item 3'), findsNothing);

    await tester.pumpAndSettle();
    expect(find.text('removing item'), findsNothing);
  });

  testWidgets('AnimatedList should safely execute removeAllItems during long removal of one item', (
    WidgetTester tester,
  ) async {
    Widget builder(BuildContext context, int index, Animation<double> animation) {
      return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
    }

    final listKey = GlobalKey<AnimatedListState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(key: listKey, initialItemCount: 2, itemBuilder: builder),
      ),
    );

    // Check that one AnimatedList with 2 items (item 0, item 1).
    expect(
      find.byWidgetPredicate((Widget widget) {
        return widget is SliverAnimatedList &&
            widget.initialItemCount == 2 &&
            widget.itemBuilder == builder;
      }),
      findsOneWidget,
    );
    expect(find.byType(Text), findsExactly(2));
    expect(find.text('item 0'), findsOne);
    expect(find.text('item 1'), findsOne);

    // Insert 1 item and check state (item 0, item 1, item 2).
    listKey.currentState!.insertItem(0, duration: const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(Text), findsExactly(3));
    expect(find.text('item 0'), findsOne);
    expect(find.text('item 1'), findsOne);
    expect(find.text('item 2'), findsOne);

    // Removing item 2 and check state (item 0, item 1, removing item 2).
    listKey.currentState!.removeItem(2, (BuildContext context, Animation<double> animation) {
      return const SizedBox(height: 100.0, child: Center(child: Text('removing item 2')));
    }, duration: const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(Text), findsExactly(3));
    expect(find.text('item 0'), findsOne);
    expect(find.text('item 1'), findsOne);
    expect(find.text('removing item 2'), findsOne);
    expect(find.text('item 2'), findsNothing);

    // Call removeAllItems and check state (removing all items, removing all items, removing item 2).
    listKey.currentState!.removeAllItems((BuildContext context, Animation<double> animation) {
      return const SizedBox(height: 100.0, child: Center(child: Text('removing all items')));
    }, duration: const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(Text), findsExactly(3));
    expect(find.text('removing all items'), findsExactly(2));
    expect(find.text('removing item 2'), findsWidgets);
    expect(find.text('item 0'), findsNothing);
    expect(find.text('item 1'), findsNothing);
    expect(find.text('item 2'), findsNothing);

    // After animation is done completed, list should be empty.
    await tester.pumpAndSettle();
    expect(find.byType(Text), findsNothing);
    expect(find.text('removing one item'), findsNothing);
    expect(find.text('removing all items'), findsNothing);
  });

  group('SliverAnimatedList', () {
    testWidgets('initialItemCount', (WidgetTester tester) async {
      final animations = <int, Animation<double>>{};

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverAnimatedList(
                initialItemCount: 2,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  animations[index] = animation;
                  return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
                },
              ),
            ],
          ),
        ),
      );

      expect(find.text('item 0'), findsOneWidget);
      expect(find.text('item 1'), findsOneWidget);
      expect(animations.containsKey(0), true);
      expect(animations.containsKey(1), true);
      expect(animations[0]!.value, 1.0);
      expect(animations[1]!.value, 1.0);
    });

    testWidgets('insert', (WidgetTester tester) async {
      final listKey = GlobalKey<SliverAnimatedListState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverAnimatedList(
                key: listKey,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return SizeTransition(
                    key: ValueKey<int>(index),
                    sizeFactor: animation,
                    child: SizedBox(height: 100.0, child: Center(child: Text('item $index'))),
                  );
                },
              ),
            ],
          ),
        ),
      );

      double itemHeight(int index) =>
          tester.getSize(find.byKey(ValueKey<int>(index), skipOffstage: false)).height;
      double itemTop(int index) =>
          tester.getTopLeft(find.byKey(ValueKey<int>(index), skipOffstage: false)).dy;
      double itemBottom(int index) =>
          tester.getBottomLeft(find.byKey(ValueKey<int>(index), skipOffstage: false)).dy;

      listKey.currentState!.insertItem(0, duration: const Duration(milliseconds: 100));
      await tester.pump();

      // Newly inserted item 0's height should animate from 0 to 100
      expect(itemHeight(0), 0.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemHeight(0), 50.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemHeight(0), 100.0);

      // The list now contains one fully expanded item at the top:
      expect(find.text('item 0'), findsOneWidget);
      expect(itemTop(0), 0.0);
      expect(itemBottom(0), 100.0);

      listKey.currentState!.insertItem(0, duration: const Duration(milliseconds: 100));
      listKey.currentState!.insertItem(0, duration: const Duration(milliseconds: 100));
      await tester.pump();

      // The height of the newly inserted items at index 0 and 1 should animate
      // from 0 to 100.
      // The height of the original item, now at index 2, should remain 100.
      expect(itemHeight(0), 0.0);
      expect(itemHeight(1), 0.0);
      expect(itemHeight(2), 100.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemHeight(0), 50.0);
      expect(itemHeight(1), 50.0);
      expect(itemHeight(2), 100.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemHeight(0), 100.0);
      expect(itemHeight(1), 100.0);
      expect(itemHeight(2), 100.0);

      // The newly inserted "item 1" and "item 2" appear above "item 0"
      expect(find.text('item 0'), findsOneWidget);
      expect(find.text('item 1'), findsOneWidget);
      expect(find.text('item 2'), findsOneWidget);
      expect(itemTop(0), 0.0);
      expect(itemBottom(0), 100.0);
      expect(itemTop(1), 100.0);
      expect(itemBottom(1), 200.0);
      expect(itemTop(2), 200.0);
      expect(itemBottom(2), 300.0);
    });

    // Test for insertAllItems with SliverAnimatedList
    testWidgets('insertAll', (WidgetTester tester) async {
      final listKey = GlobalKey<SliverAnimatedListState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverAnimatedList(
                key: listKey,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return SizeTransition(
                    key: ValueKey<int>(index),
                    sizeFactor: animation,
                    child: SizedBox(height: 100.0, child: Center(child: Text('item $index'))),
                  );
                },
              ),
            ],
          ),
        ),
      );

      double itemHeight(int index) =>
          tester.getSize(find.byKey(ValueKey<int>(index), skipOffstage: false)).height;
      double itemTop(int index) =>
          tester.getTopLeft(find.byKey(ValueKey<int>(index), skipOffstage: false)).dy;
      double itemBottom(int index) =>
          tester.getBottomLeft(find.byKey(ValueKey<int>(index), skipOffstage: false)).dy;

      listKey.currentState!.insertAllItems(0, 2, duration: const Duration(milliseconds: 100));
      await tester.pump();

      // Newly inserted item 0 & 1's height should animate from 0 to 100
      expect(itemHeight(0), 0.0);
      expect(itemHeight(1), 0.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemHeight(0), 50.0);
      expect(itemHeight(1), 50.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemHeight(0), 100.0);
      expect(itemHeight(1), 100.0);

      // The list now contains two fully expanded items at the top:
      expect(find.text('item 0'), findsOneWidget);
      expect(find.text('item 1'), findsOneWidget);
      expect(itemTop(0), 0.0);
      expect(itemBottom(0), 100.0);
      expect(itemTop(1), 100.0);
      expect(itemBottom(1), 200.0);
    });

    // Test for removeAllItems with SliverAnimatedList
    testWidgets('remove', (WidgetTester tester) async {
      final listKey = GlobalKey<SliverAnimatedListState>();
      final items = <int>[0, 1, 2];

      Widget buildItem(BuildContext context, int item, Animation<double> animation) {
        return SizeTransition(
          key: ValueKey<int>(item),
          sizeFactor: animation,
          child: SizedBox(
            height: 100.0,
            child: Center(child: Text('item $item', textDirection: TextDirection.ltr)),
          ),
        );
      }

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverAnimatedList(
                key: listKey,
                initialItemCount: 3,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return buildItem(context, items[index], animation);
                },
              ),
            ],
          ),
        ),
      );

      double itemTop(int index) => tester.getTopLeft(find.byKey(ValueKey<int>(index))).dy;
      double itemBottom(int index) => tester.getBottomLeft(find.byKey(ValueKey<int>(index))).dy;

      expect(find.text('item 0'), findsOneWidget);
      expect(find.text('item 1'), findsOneWidget);
      expect(find.text('item 2'), findsOneWidget);

      items.removeAt(0);
      listKey.currentState!.removeItem(
        0,
        (BuildContext context, Animation<double> animation) => buildItem(context, 0, animation),
        duration: const Duration(milliseconds: 100),
      );

      // Items 0, 1, 2 at 0, 100, 200. All heights 100.
      expect(itemTop(0), 0.0);
      expect(itemBottom(0), 100.0);
      expect(itemTop(1), 100.0);
      expect(itemBottom(1), 200.0);
      expect(itemTop(2), 200.0);
      expect(itemBottom(2), 300.0);

      // Newly removed item 0's height should animate from 100 to 0 over 100ms

      // Items 0, 1, 2 at 0, 50, 150. Item 0's height is 50.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemTop(0), 0.0);
      expect(itemBottom(0), 50.0);
      expect(itemTop(1), 50.0);
      expect(itemBottom(1), 150.0);
      expect(itemTop(2), 150.0);
      expect(itemBottom(2), 250.0);

      // Items 1, 2 at 0, 100.
      await tester.pumpAndSettle();
      expect(itemTop(1), 0.0);
      expect(itemBottom(1), 100.0);
      expect(itemTop(2), 100.0);
      expect(itemBottom(2), 200.0);
    });

    // Test for removeAllItems with SliverAnimatedList
    testWidgets('removeAll', (WidgetTester tester) async {
      final listKey = GlobalKey<SliverAnimatedListState>();
      final items = <int>[0, 1, 2];

      Widget buildItem(BuildContext context, int item, Animation<double> animation) {
        return SizeTransition(
          key: ValueKey<int>(item),
          sizeFactor: animation,
          child: SizedBox(
            height: 100.0,
            child: Center(child: Text('item $item', textDirection: TextDirection.ltr)),
          ),
        );
      }

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverAnimatedList(
                key: listKey,
                initialItemCount: 3,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return buildItem(context, items[index], animation);
                },
              ),
            ],
          ),
        ),
      );

      expect(find.text('item 0'), findsOneWidget);
      expect(find.text('item 1'), findsOneWidget);
      expect(find.text('item 2'), findsOneWidget);

      items.clear();
      listKey.currentState!.removeAllItems(
        (BuildContext context, Animation<double> animation) => buildItem(context, 0, animation),
        duration: const Duration(milliseconds: 100),
      );

      await tester.pumpAndSettle();

      expect(find.text('item 0'), findsNothing);
      expect(find.text('item 1'), findsNothing);
      expect(find.text('item 2'), findsNothing);
    });

    testWidgets('works in combination with other slivers', (WidgetTester tester) async {
      final listKey = GlobalKey<SliverAnimatedListState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverList.list(
                children: const <Widget>[SizedBox(height: 100), SizedBox(height: 100)],
              ),
              SliverAnimatedList(
                key: listKey,
                initialItemCount: 3,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return SizedBox(height: 100, child: Text('item $index'));
                },
              ),
            ],
          ),
        ),
      );

      expect(tester.getTopLeft(find.text('item 0')).dy, 200);
      expect(tester.getTopLeft(find.text('item 1')).dy, 300);

      listKey.currentState!.insertItem(3);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('item 3')).dy, 500);

      listKey.currentState!.removeItem(0, (BuildContext context, Animation<double> animation) {
        return SizeTransition(
          sizeFactor: animation,
          key: const ObjectKey('removing'),
          child: const SizedBox(height: 100, child: Text('removing')),
        );
      }, duration: const Duration(seconds: 1));

      await tester.pump();
      expect(find.text('item 3'), findsNothing);

      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.getSize(find.byKey(const ObjectKey('removing'))).height, 50);
      expect(tester.getTopLeft(find.text('item 0')).dy, 250);

      await tester.pumpAndSettle();
      expect(find.text('removing'), findsNothing);
      expect(tester.getTopLeft(find.text('item 0')).dy, 200);
    });

    testWidgets(
      'passes correctly derived index of findChildIndexCallback to the inner SliverChildBuilderDelegate',
      (WidgetTester tester) async {
        final items = <int>[0, 1, 2, 3];
        final listKey = GlobalKey<SliverAnimatedListState>();

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: CustomScrollView(
              slivers: <Widget>[
                SliverAnimatedList(
                  key: listKey,
                  initialItemCount: items.length,
                  itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                    return _StatefulListItem(key: ValueKey<int>(items[index]), index: index);
                  },
                  findChildIndexCallback: (Key key) {
                    final int index = items.indexOf((key as ValueKey<int>).value);
                    return index == -1 ? null : index;
                  },
                ),
              ],
            ),
          ),
        );

        // get all list entries in order
        final List<Text> listEntries = find
            .byType(Text)
            .evaluate()
            .map((Element e) => e.widget as Text)
            .toList();

        // check that the list is rendered in the correct order
        expect(listEntries[0].data, equals('item 0'));
        expect(listEntries[1].data, equals('item 1'));
        expect(listEntries[2].data, equals('item 2'));
        expect(listEntries[3].data, equals('item 3'));

        // delete one item
        listKey.currentState?.removeItem(0, (BuildContext context, Animation<double> animation) {
          return Container();
        });

        // delete from list
        items.removeAt(0);

        // reorder list
        items.insert(0, items.removeLast());

        // render with new list order
        await tester.pumpAndSettle();

        // get all list entries in order
        final List<Text> reorderedListEntries = find
            .byType(Text)
            .evaluate()
            .map((Element e) => e.widget as Text)
            .toList();

        // check that the stateful items of the list are rendered in the order provided by findChildIndexCallback
        expect(reorderedListEntries[0].data, equals('item 3'));
        expect(reorderedListEntries[1].data, equals('item 1'));
        expect(reorderedListEntries[2].data, equals('item 2'));
      },
    );
  });

  testWidgets(
    'AnimatedList.of() and maybeOf called with a context that does not contain AnimatedList',
    (WidgetTester tester) async {
      final GlobalKey key = GlobalKey();
      await tester.pumpWidget(Container(key: key));
      late FlutterError error;
      expect(AnimatedList.maybeOf(key.currentContext!), isNull);
      try {
        AnimatedList.of(key.currentContext!);
      } on FlutterError catch (e) {
        error = e;
      }
      expect(error.diagnostics.length, 4);
      expect(error.diagnostics[2].level, DiagnosticLevel.hint);
      expect(
        error.diagnostics[2].toStringDeep(),
        equalsIgnoringHashCodes(
          'This can happen when the context provided is from the same\n'
          'StatefulWidget that built the AnimatedList. Please see the\n'
          'AnimatedList documentation for examples of how to refer to an\n'
          'AnimatedListState object:\n'
          '  https://api.flutter.dev/flutter/widgets/AnimatedListState-class.html\n',
        ),
      );
      expect(error.diagnostics[3], isA<DiagnosticsProperty<Element>>());
      expect(
        error.toStringDeep(),
        equalsIgnoringHashCodes(
          'FlutterError\n'
          '   AnimatedList.of() called with a context that does not contain an\n'
          '   AnimatedList.\n'
          '   No AnimatedList ancestor could be found starting from the context\n'
          '   that was passed to AnimatedList.of().\n'
          '   This can happen when the context provided is from the same\n'
          '   StatefulWidget that built the AnimatedList. Please see the\n'
          '   AnimatedList documentation for examples of how to refer to an\n'
          '   AnimatedListState object:\n'
          '     https://api.flutter.dev/flutter/widgets/AnimatedListState-class.html\n'
          '   The context used was:\n'
          '     Container-[GlobalKey#32cc6]\n',
        ),
      );
    },
  );

  testWidgets('AnimatedList.clipBehavior is forwarded to its inner CustomScrollView', (
    WidgetTester tester,
  ) async {
    const Clip clipBehavior = Clip.none;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(
          initialItemCount: 2,
          clipBehavior: clipBehavior,
          itemBuilder: (BuildContext context, int index, Animation<double> _) {
            return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
          },
        ),
      ),
    );

    expect(
      tester.widget<CustomScrollView>(find.byType(CustomScrollView)).clipBehavior,
      clipBehavior,
    );
  });

  testWidgets('AnimatedList.shrinkwrap is forwarded to its inner CustomScrollView', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/115040
    final controller = ScrollController();

    addTearDown(controller.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(
          controller: controller,
          initialItemCount: 2,
          shrinkWrap: true,
          itemBuilder: (BuildContext context, int index, Animation<double> _) {
            return SizedBox(height: 100.0, child: Center(child: Text('Item $index')));
          },
        ),
      ),
    );

    expect(tester.widget<CustomScrollView>(find.byType(CustomScrollView)).shrinkWrap, true);
  });

  testWidgets('AnimatedList.scrollCacheExtent is forwarded to its inner CustomScrollView', (
    WidgetTester tester,
  ) async {
    const scrollCacheExtent = ScrollCacheExtent.viewport(2.0);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(
          initialItemCount: 2,
          scrollCacheExtent: scrollCacheExtent,
          itemBuilder: (BuildContext context, int index, Animation<double> _) {
            return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
          },
        ),
      ),
    );

    expect(
      tester.widget<CustomScrollView>(find.byType(CustomScrollView)).scrollCacheExtent,
      scrollCacheExtent,
    );
  });

  testWidgets('AnimatedList.scrollCacheExtent defaults to null', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(
          initialItemCount: 2,
          itemBuilder: (BuildContext context, int index, Animation<double> _) {
            return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
          },
        ),
      ),
    );

    expect(
      tester.widget<CustomScrollView>(find.byType(CustomScrollView)).scrollCacheExtent,
      isNull,
    );
  });

  testWidgets('AnimatedList applies MediaQuery padding', (WidgetTester tester) async {
    const padding = EdgeInsets.all(30.0);
    EdgeInsets? innerMediaQueryPadding;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(padding: EdgeInsets.all(30.0)),
          child: AnimatedList(
            initialItemCount: 3,
            itemBuilder: (BuildContext context, int index, Animation<double> animation) {
              innerMediaQueryPadding = MediaQuery.paddingOf(context);
              return const Placeholder();
            },
          ),
        ),
      ),
    );
    final Offset topLeft = tester.getTopLeft(find.byType(Placeholder).first);
    // Automatically apply the top padding into sliver.
    expect(topLeft, Offset(0.0, padding.top));

    // Scroll to the bottom.
    await tester.drag(find.byType(AnimatedList), const Offset(0.0, -1000.0));
    await tester.pumpAndSettle();

    final Offset bottomLeft = tester.getBottomLeft(find.byType(Placeholder).last);
    // Automatically apply the bottom padding into sliver.
    expect(bottomLeft, Offset(0.0, 600.0 - padding.bottom));

    // Verify that the left/right padding is not applied.
    expect(innerMediaQueryPadding, const EdgeInsets.symmetric(horizontal: 30.0));
  });

  testWidgets('AnimatedList.separated', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(600, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Widget builder(BuildContext context, int index, Animation<double> animation) {
      return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
    }

    Widget separatorBuilder(BuildContext context, int index, Animation<double> animation) {
      return SizedBox(height: 100.0, child: Center(child: Text('separator after item $index')));
    }

    Widget itemRemovalBuilder(BuildContext context, int? index, Animation<double> animation) {
      final text = index != null ? 'removing item $index' : 'removing item';
      return SizedBox(height: 100.0, child: Center(child: Text(text)));
    }

    // Helper function to wrap itemRemovalBuilder with index
    // to allow testing removal of an item at the expected index.
    // Null index is necessary for removeAllItems.
    AnimatedRemovedItemBuilder itemRemovalBuilderWrapper({int? index}) {
      return (BuildContext context, Animation<double> animation) {
        return itemRemovalBuilder(context, index, animation);
      };
    }

    Widget separatorRemovalBuilder(BuildContext context, int index, Animation<double> animation) {
      return SizedBox(
        height: 100.0,
        child: Center(child: Text('removing separator after item $index')),
      );
    }

    List<Text> getItemsSeparatorsTexts(WidgetTester tester) {
      final Finder itemsSeparators = find.descendant(
        of: find.byType(SliverAnimatedList),
        matching: find.byType(Text),
      );
      return itemsSeparators.allCandidates.map((Element e) => e.widget).whereType<Text>().toList();
    }

    final listKey = GlobalKey<AnimatedListState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList.separated(
          key: listKey,
          initialItemCount: 2,
          itemBuilder: builder,
          separatorBuilder: separatorBuilder,
          removedSeparatorBuilder: separatorRemovalBuilder,
        ),
      ),
    );

    final Finder sliverAnimatedList = find.byType(SliverAnimatedList);
    expect(sliverAnimatedList, findsOneWidget);
    expect(
      (sliverAnimatedList.evaluate().first.widget as SliverAnimatedList).initialItemCount,
      3,
    ); // 2 items + 1 separator

    List<Text> itemsSeparatorsTexts;

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 3);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');

    await tester.pumpAndSettle();

    // Begin testing

    // insertItem - Insert at beginning of list
    listKey.currentState!.insertItem(0);
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 5);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');
    expect(itemsSeparatorsTexts[3].data, 'separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'item 2');

    await tester.pumpAndSettle();

    // insertItem - Insert at end of list
    listKey.currentState!.insertItem(3);
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 7);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');
    expect(itemsSeparatorsTexts[3].data, 'separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'item 2');
    expect(itemsSeparatorsTexts[5].data, 'separator after item 2');
    expect(itemsSeparatorsTexts[6].data, 'item 3');

    await tester.pumpAndSettle();

    // insertItem - Insert in middle of list
    listKey.currentState!.insertItem(2);
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 9);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');
    expect(itemsSeparatorsTexts[3].data, 'separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'item 2');
    expect(itemsSeparatorsTexts[5].data, 'separator after item 2');
    expect(itemsSeparatorsTexts[6].data, 'item 3');
    expect(itemsSeparatorsTexts[7].data, 'separator after item 3');
    expect(itemsSeparatorsTexts[8].data, 'item 4');

    await tester.pumpAndSettle();

    // insertItem - Insert at negative index
    expect(() => listKey.currentState!.insertItem(-1), throwsAssertionError);

    // insertItem - Insert at index greater than itemCount
    expect(() => listKey.currentState!.insertItem(42), throwsAssertionError);

    // removeItem - Remove at beginning of list
    listKey.currentState!.removeItem(
      0,
      itemRemovalBuilderWrapper(index: 0),
      duration: const Duration(milliseconds: 100),
    );
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 9);
    expect(itemsSeparatorsTexts[0].data, 'removing item 0');
    expect(itemsSeparatorsTexts[1].data, 'removing separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 0');
    expect(itemsSeparatorsTexts[3].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[4].data, 'item 1');
    expect(itemsSeparatorsTexts[5].data, 'separator after item 1');
    expect(itemsSeparatorsTexts[6].data, 'item 2');
    expect(itemsSeparatorsTexts[7].data, 'separator after item 2');
    expect(itemsSeparatorsTexts[8].data, 'item 3');

    await tester.pumpAndSettle();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 7);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');
    expect(itemsSeparatorsTexts[3].data, 'separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'item 2');
    expect(itemsSeparatorsTexts[5].data, 'separator after item 2');
    expect(itemsSeparatorsTexts[6].data, 'item 3');

    // removeItem - Remove at end of list
    listKey.currentState!.removeItem(
      3,
      itemRemovalBuilderWrapper(index: 3),
      duration: const Duration(milliseconds: 100),
    );

    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 7);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');
    expect(itemsSeparatorsTexts[3].data, 'separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'item 2');
    expect(itemsSeparatorsTexts[5].data, 'removing separator after item 2');
    expect(itemsSeparatorsTexts[6].data, 'removing item 3');

    await tester.pumpAndSettle();

    // removeItem - Remove in middle of list
    listKey.currentState!.removeItem(
      1,
      itemRemovalBuilderWrapper(index: 1),
      duration: const Duration(milliseconds: 100),
    );

    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 5);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'removing item 1');
    expect(itemsSeparatorsTexts[3].data, 'removing separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'item 1');

    await tester.pumpAndSettle();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 3);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');

    // removeItem - Remove at negative index
    expect(
      () => listKey.currentState!.removeItem(
        -1,
        itemRemovalBuilderWrapper(index: -1),
        duration: const Duration(milliseconds: 100),
      ),
      throwsAssertionError,
    );

    // removeItem - Remove at index greater than itemCount
    expect(
      () => listKey.currentState!.removeItem(
        42,
        itemRemovalBuilderWrapper(index: 42),
        duration: const Duration(milliseconds: 100),
      ),
      throwsAssertionError,
    );

    // insertAllItems - Insert no items
    listKey.currentState!.insertAllItems(0, 0);
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 3);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');

    await tester.pumpAndSettle();

    // insertAllItems - Insert negative number of items
    listKey.currentState!.insertAllItems(0, -1);
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 3);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');

    await tester.pumpAndSettle();

    // insertAllItems - Insert at beginning of list
    listKey.currentState!.insertAllItems(0, 2);
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 7);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');
    expect(itemsSeparatorsTexts[3].data, 'separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'item 2');
    expect(itemsSeparatorsTexts[5].data, 'separator after item 2');
    expect(itemsSeparatorsTexts[6].data, 'item 3');

    await tester.pumpAndSettle();

    // insertAllItems - Insert at end of list
    listKey.currentState!.insertAllItems(4, 2);
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 11);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');
    expect(itemsSeparatorsTexts[3].data, 'separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'item 2');
    expect(itemsSeparatorsTexts[5].data, 'separator after item 2');
    expect(itemsSeparatorsTexts[6].data, 'item 3');
    expect(itemsSeparatorsTexts[7].data, 'separator after item 3');
    expect(itemsSeparatorsTexts[8].data, 'item 4');
    expect(itemsSeparatorsTexts[9].data, 'separator after item 4');
    expect(itemsSeparatorsTexts[10].data, 'item 5');

    await tester.pumpAndSettle();

    // insertAllItems - Insert in middle of list
    listKey.currentState!.insertAllItems(3, 2);
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 15);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');
    expect(itemsSeparatorsTexts[3].data, 'separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'item 2');
    expect(itemsSeparatorsTexts[5].data, 'separator after item 2');
    expect(itemsSeparatorsTexts[6].data, 'item 3');
    expect(itemsSeparatorsTexts[7].data, 'separator after item 3');
    expect(itemsSeparatorsTexts[8].data, 'item 4');
    expect(itemsSeparatorsTexts[9].data, 'separator after item 4');
    expect(itemsSeparatorsTexts[10].data, 'item 5');
    expect(itemsSeparatorsTexts[11].data, 'separator after item 5');
    expect(itemsSeparatorsTexts[12].data, 'item 6');
    expect(itemsSeparatorsTexts[13].data, 'separator after item 6');
    expect(itemsSeparatorsTexts[14].data, 'item 7');

    await tester.pumpAndSettle();

    // insertAllItems - Insert at negative index
    expect(() => listKey.currentState!.insertAllItems(-1, 2), throwsAssertionError);

    // insertAllItems - Insert at index greater than itemCount
    expect(() => listKey.currentState!.insertAllItems(42, 2), throwsAssertionError);

    // removeAllItems - Remove all items from list with multiple items
    listKey.currentState!.removeAllItems(
      itemRemovalBuilderWrapper(),
      duration: const Duration(milliseconds: 100),
    );

    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 15);
    expect(itemsSeparatorsTexts[0].data, 'removing item');
    expect(itemsSeparatorsTexts[1].data, 'removing separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'removing item');
    expect(itemsSeparatorsTexts[3].data, 'removing separator after item 1');
    expect(itemsSeparatorsTexts[4].data, 'removing item');
    expect(itemsSeparatorsTexts[5].data, 'removing separator after item 2');
    expect(itemsSeparatorsTexts[6].data, 'removing item');
    expect(itemsSeparatorsTexts[7].data, 'removing separator after item 3');
    expect(itemsSeparatorsTexts[8].data, 'removing item');
    expect(itemsSeparatorsTexts[9].data, 'removing separator after item 4');
    expect(itemsSeparatorsTexts[10].data, 'removing item');
    expect(itemsSeparatorsTexts[11].data, 'removing separator after item 5');
    expect(itemsSeparatorsTexts[12].data, 'removing item');
    expect(itemsSeparatorsTexts[13].data, 'removing separator after item 6');
    expect(itemsSeparatorsTexts[14].data, 'removing item');

    await tester.pumpAndSettle();

    // removeItem - Remove from empty list
    expect(
      () => listKey.currentState!.removeItem(
        0,
        itemRemovalBuilderWrapper(index: 0),
        duration: const Duration(milliseconds: 100),
      ),
      throwsAssertionError,
    );

    // removeItem - Remove item from list with single item
    // Prepare
    listKey.currentState!.insertItem(0);

    await tester.pumpAndSettle();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 1);
    expect(itemsSeparatorsTexts[0].data, 'item 0');

    // Test
    listKey.currentState!.removeItem(
      0,
      itemRemovalBuilderWrapper(index: 0),
      duration: const Duration(milliseconds: 100),
    );

    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 1);
    expect(itemsSeparatorsTexts[0].data, 'removing item 0');

    await tester.pumpAndSettle();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 0);

    // removeAllItems - Remove all items from empty list
    listKey.currentState!.removeAllItems(
      itemRemovalBuilderWrapper(),
      duration: const Duration(milliseconds: 100),
    );

    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 0);

    await tester.pumpAndSettle();

    // removeAllItems - Remove all items from list with single item
    // Prepare
    listKey.currentState!.insertItem(0);
    await tester.pumpAndSettle();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 1);
    expect(itemsSeparatorsTexts[0].data, 'item 0');

    // Test
    listKey.currentState!.removeAllItems(
      itemRemovalBuilderWrapper(),
      duration: const Duration(milliseconds: 100),
    );

    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 1);
    expect(itemsSeparatorsTexts[0].data, 'removing item');

    await tester.pumpAndSettle();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 0);

    // insertAllItems - Insert into empty list
    listKey.currentState!.insertAllItems(0, 2);
    await tester.pump();

    itemsSeparatorsTexts = getItemsSeparatorsTexts(tester);

    expect(itemsSeparatorsTexts.length, 3);
    expect(itemsSeparatorsTexts[0].data, 'item 0');
    expect(itemsSeparatorsTexts[1].data, 'separator after item 0');
    expect(itemsSeparatorsTexts[2].data, 'item 1');
  });

  // Regression test for https://github.com/flutter/flutter/issues/186361
  testWidgets(
    'AnimatedList.separated can remove the last item while another item is still animating out',
    (WidgetTester tester) async {
      Widget itemBuilder(BuildContext context, int index, Animation<double> animation) {
        return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
      }

      Widget separatorBuilder(BuildContext context, int index, Animation<double> animation) {
        return SizedBox(height: 10.0, child: Center(child: Text('separator $index')));
      }

      Widget removedSeparatorBuilder(BuildContext context, int index, Animation<double> animation) {
        return SizedBox(height: 10.0, child: Center(child: Text('removing separator $index')));
      }

      AnimatedRemovedItemBuilder removedItemBuilder(int index) {
        return (BuildContext context, Animation<double> animation) {
          return SizedBox(height: 100.0, child: Center(child: Text('removing item $index')));
        };
      }

      final listKey = GlobalKey<AnimatedListState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: AnimatedList.separated(
            key: listKey,
            initialItemCount: 3,
            itemBuilder: itemBuilder,
            separatorBuilder: separatorBuilder,
            removedSeparatorBuilder: removedSeparatorBuilder,
          ),
        ),
      );

      // Start removing a non-last item (index 0) with a long animation.
      listKey.currentState!.removeItem(
        0,
        removedItemBuilder(0),
        duration: const Duration(seconds: 10),
      );
      await tester.pump(const Duration(milliseconds: 50));

      // While the first removal is still animating, remove the new last item.
      // Before the fix this triggered an "itemIndex >= 0 && itemIndex < _itemsCount"
      // assertion inside _SliverAnimatedMultiBoxAdaptorState.removeItem.
      listKey.currentState!.removeItem(
        1,
        removedItemBuilder(2),
        duration: const Duration(milliseconds: 100),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('removing item 0'), findsOneWidget);
      expect(find.text('removing item 2'), findsOneWidget);
      // The surviving item is the originally-middle item. The itemBuilder
      // rebuilds with its current user-facing index, which is 0 now.
      expect(find.text('item 0'), findsOneWidget);
      expect(find.text('item 1'), findsNothing);
      expect(find.text('item 2'), findsNothing);

      await tester.pumpAndSettle();

      // All removal animations finished and the surviving item is alone.
      expect(find.text('removing item 0'), findsNothing);
      expect(find.text('removing item 2'), findsNothing);
      expect(find.text('item 0'), findsOneWidget);
      expect(find.text('item 1'), findsNothing);
      expect(find.text('item 2'), findsNothing);
    },
  );

  testWidgets('AnimatedList does not crash at zero area', (WidgetTester tester) async {
    tester.view.physicalSize = Size.zero;
    final controller = ScrollController();
    addTearDown(tester.view.reset);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: AnimatedList(controller: controller, itemBuilder: (_, i, _) => Text('$i')),
        ),
      ),
    );
    expect(tester.getSize(find.byType(AnimatedList)), Size.zero);
    await controller.animateTo(
      0,
      duration: const Duration(milliseconds: 250),
      curve: Curves.bounceIn,
    );
    await tester.pump();
  });

  // Regression test for https://github.com/flutter/flutter/issues/63185.
  testWidgets('AnimatedList keeps the State of keyed items below a removed item', (
    WidgetTester tester,
  ) async {
    const removeDuration = Duration(milliseconds: 100);
    final items = <int>[0, 1, 2];
    final listKey = GlobalKey<AnimatedListState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(
          key: listKey,
          initialItemCount: items.length,
          itemBuilder: _keyedItemBuilder(items),
          findChildIndexCallback: _findIndexIn(items),
        ),
      ),
    );

    final State stateOfItem1 = _stateOfItem(tester, 1);
    final State stateOfItem2 = _stateOfItem(tester, 2);

    final int removedItem = items.removeAt(0);
    listKey.currentState!.removeItem(
      0,
      _keyedRemovedItemBuilder(removedItem),
      duration: removeDuration,
    );
    await tester.pump();
    // An animation only completes on the first frame after its duration.
    await tester.pump(removeDuration + const Duration(milliseconds: 1));

    const textsAfterRemoval = <String>['item 1', 'item 2'];
    expect(_textsFromTop(tester), textsAfterRemoval);
    expect(_stateOfItem(tester, 1), same(stateOfItem1));
    expect(_stateOfItem(tester, 2), same(stateOfItem2));
  });

  // Regression test for https://github.com/flutter/flutter/issues/63185.
  testWidgets('AnimatedList keeps the State of keyed items below an inserted item', (
    WidgetTester tester,
  ) async {
    const insertDuration = Duration(milliseconds: 100);
    const insertedItem = 3;
    final items = <int>[0, 1, 2];
    final listKey = GlobalKey<AnimatedListState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(
          key: listKey,
          initialItemCount: items.length,
          itemBuilder: _keyedItemBuilder(items),
          findChildIndexCallback: _findIndexIn(items),
        ),
      ),
    );

    final State stateOfItem0 = _stateOfItem(tester, 0);
    final State stateOfItem1 = _stateOfItem(tester, 1);
    final State stateOfItem2 = _stateOfItem(tester, 2);

    items.insert(0, insertedItem);
    listKey.currentState!.insertItem(0, duration: insertDuration);
    await tester.pump();
    // An animation only completes on the first frame after its duration.
    await tester.pump(insertDuration + const Duration(milliseconds: 1));

    const textsAfterInsertion = <String>['item 3', 'item 0', 'item 1', 'item 2'];
    expect(_textsFromTop(tester), textsAfterInsertion);
    expect(_stateOfItem(tester, 0), same(stateOfItem0));
    expect(_stateOfItem(tester, 1), same(stateOfItem1));
    expect(_stateOfItem(tester, 2), same(stateOfItem2));
  });

  // Regression test for https://github.com/flutter/flutter/issues/63185.
  testWidgets('AnimatedList consults findChildIndexCallback while a removal is still animating', (
    WidgetTester tester,
  ) async {
    const removeDuration = Duration(seconds: 10);
    const partOfRemoveDuration = Duration(milliseconds: 50);
    const insertedItem = 3;
    final items = <int>[0, 1, 2];
    final listKey = GlobalKey<AnimatedListState>();
    final consultedKeys = <Key>[];
    final ChildIndexGetter findIndex = _findIndexIn(items);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(
          key: listKey,
          initialItemCount: items.length,
          itemBuilder: _keyedItemBuilder(items),
          findChildIndexCallback: (Key key) {
            consultedKeys.add(key);
            return findIndex(key);
          },
        ),
      ),
    );

    final State stateOfItem1 = _stateOfItem(tester, 1);
    final State stateOfItem2 = _stateOfItem(tester, 2);

    final int removedItem = items.removeAt(0);
    listKey.currentState!.removeItem(
      0,
      _keyedRemovedItemBuilder(removedItem),
      duration: removeDuration,
    );
    await tester.pump();
    await tester.pump(partOfRemoveDuration);
    consultedKeys.clear();

    // Insert an item at the top while the removed item is still animating out.
    // The removed item is still a child of the sliver, so the indices returned
    // by the callback have to be shifted past it.
    items.insert(0, insertedItem);
    listKey.currentState!.insertItem(0);
    await tester.pump();

    const textsDuringRemoval = <String>['item 0', 'item 3', 'item 1', 'item 2'];
    const keysOfShiftedItems = <Key>[ValueKey<int>(1), ValueKey<int>(2)];
    expect(_textsFromTop(tester), textsDuringRemoval);
    expect(consultedKeys, containsAll(keysOfShiftedItems));
    expect(_stateOfItem(tester, 1), same(stateOfItem1));
    expect(_stateOfItem(tester, 2), same(stateOfItem2));
  });

  testWidgets('AnimatedList tolerates findChildIndexCallback returning null', (
    WidgetTester tester,
  ) async {
    const removeDuration = Duration(milliseconds: 100);
    final items = <int>[0, 1, 2];
    final listKey = GlobalKey<AnimatedListState>();
    final consultedKeys = <Key>[];

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedList(
          key: listKey,
          initialItemCount: items.length,
          itemBuilder: _keyedItemBuilder(items),
          findChildIndexCallback: (Key key) {
            consultedKeys.add(key);
            return null;
          },
        ),
      ),
    );

    final int removedItem = items.removeAt(0);
    listKey.currentState!.removeItem(
      0,
      _keyedRemovedItemBuilder(removedItem),
      duration: removeDuration,
    );
    await tester.pump();
    // An animation only completes on the first frame after its duration.
    await tester.pump(removeDuration + const Duration(milliseconds: 1));

    const textsAfterRemoval = <String>['item 1', 'item 2'];
    const keyOfItem1 = ValueKey<int>(1);
    expect(_textsFromTop(tester), textsAfterRemoval);
    expect(consultedKeys, contains(keyOfItem1));
  });

  // Regression test for https://github.com/flutter/flutter/issues/63185.
  testWidgets(
    'AnimatedList.separated keeps the State of keyed items when items are removed or inserted',
    (WidgetTester tester) async {
      const animationDuration = Duration(milliseconds: 100);
      const insertedItem = 5;
      final items = <int>[0, 1, 2, 3, 4];
      final listKey = GlobalKey<AnimatedListState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: AnimatedList.separated(
            key: listKey,
            initialItemCount: items.length,
            itemBuilder: _keyedItemBuilder(items),
            separatorBuilder: (BuildContext context, int index, Animation<double> animation) {
              return Text('separator $index');
            },
            removedSeparatorBuilder:
                (BuildContext context, int index, Animation<double> animation) {
                  return Text('removed separator $index');
                },
            findItemIndexCallback: _findIndexIn(items),
          ),
        ),
      );

      final states = <int, State>{for (final int item in items) item: _stateOfItem(tester, item)};

      void expectStatesKept(List<int> keptItems) {
        for (final item in keptItems) {
          expect(_stateOfItem(tester, item), same(states[item]), reason: 'item $item');
        }
      }

      Future<void> removeItemAt(int index) async {
        final int removedItem = items.removeAt(index);
        listKey.currentState!.removeItem(
          index,
          _keyedRemovedItemBuilder(removedItem),
          duration: animationDuration,
        );
        await tester.pump();
        // An animation only completes on the first frame after its duration.
        await tester.pump(animationDuration + const Duration(milliseconds: 1));
      }

      // Remove the first item.
      const textsAfterRemovingFirst = <String>[
        'item 1',
        'separator 0',
        'item 2',
        'separator 1',
        'item 3',
        'separator 2',
        'item 4',
      ];
      await removeItemAt(0);
      expect(_textsFromTop(tester), textsAfterRemovingFirst);
      expectStatesKept(const <int>[1, 2, 3, 4]);

      // Remove an item from the middle.
      const textsAfterRemovingMiddle = <String>[
        'item 1',
        'separator 0',
        'item 3',
        'separator 1',
        'item 4',
      ];
      await removeItemAt(1);
      expect(_textsFromTop(tester), textsAfterRemovingMiddle);
      expectStatesKept(const <int>[1, 3, 4]);

      // Remove the last item.
      const textsAfterRemovingLast = <String>['item 1', 'separator 0', 'item 3'];
      await removeItemAt(2);
      expect(_textsFromTop(tester), textsAfterRemovingLast);
      expectStatesKept(const <int>[1, 3]);

      // Insert an item at the top.
      const textsAfterInserting = <String>[
        'item 5',
        'separator 0',
        'item 1',
        'separator 1',
        'item 3',
      ];
      items.insert(0, insertedItem);
      listKey.currentState!.insertItem(0, duration: animationDuration);
      await tester.pump();
      // An animation only completes on the first frame after its duration.
      await tester.pump(animationDuration + const Duration(milliseconds: 1));
      expect(_textsFromTop(tester), textsAfterInserting);
      expectStatesKept(const <int>[1, 3]);
    },
  );

  // Regression test for https://github.com/flutter/flutter/issues/63185.
  testWidgets(
    'AnimatedList.separated keeps the State of keyed items when an item is inserted while a removal is still animating',
    (WidgetTester tester) async {
      const removeDuration = Duration(seconds: 10);
      const partOfRemoveDuration = Duration(milliseconds: 50);
      const insertedItem = 3;
      final items = <int>[0, 1, 2];
      final listKey = GlobalKey<AnimatedListState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: AnimatedList.separated(
            key: listKey,
            initialItemCount: items.length,
            itemBuilder: _keyedItemBuilder(items),
            separatorBuilder: (BuildContext context, int index, Animation<double> animation) {
              return Text('separator $index');
            },
            removedSeparatorBuilder:
                (BuildContext context, int index, Animation<double> animation) {
                  return Text('removed separator $index');
                },
            findItemIndexCallback: _findIndexIn(items),
          ),
        ),
      );

      final State stateOfItem1 = _stateOfItem(tester, 1);
      final State stateOfItem2 = _stateOfItem(tester, 2);

      final int removedItem = items.removeAt(0);
      listKey.currentState!.removeItem(
        0,
        _keyedRemovedItemBuilder(removedItem),
        duration: removeDuration,
      );
      await tester.pump();
      await tester.pump(partOfRemoveDuration);

      // Insert an item at the top while the removed item and its separator are
      // still animating out. Both are still children of the sliver, so the
      // child indices derived from the callback have to be shifted past them.
      items.insert(0, insertedItem);
      listKey.currentState!.insertItem(0);
      await tester.pump();

      const textsDuringRemoval = <String>[
        'item 0',
        'removed separator 0',
        'item 3',
        'separator 0',
        'item 1',
        'separator 1',
        'item 2',
      ];
      expect(_textsFromTop(tester), textsDuringRemoval);
      expect(_stateOfItem(tester, 1), same(stateOfItem1));
      expect(_stateOfItem(tester, 2), same(stateOfItem2));

      // Part of the removal has already elapsed, so this frame is past its end.
      await tester.pump(removeDuration);

      const textsAfterRemoval = <String>[
        'item 3',
        'separator 0',
        'item 1',
        'separator 1',
        'item 2',
      ];
      expect(_textsFromTop(tester), textsAfterRemoval);
      expect(_stateOfItem(tester, 1), same(stateOfItem1));
      expect(_stateOfItem(tester, 2), same(stateOfItem2));
    },
  );
}

class _StatefulListItem extends StatefulWidget {
  const _StatefulListItem({super.key, required this.index});

  final int index;

  @override
  _StatefulListItemState createState() => _StatefulListItemState();
}

class _StatefulListItemState extends State<_StatefulListItem> {
  late final int number = widget.index;

  @override
  Widget build(BuildContext context) {
    return Text('item $number');
  }
}

// Builds a keyed [_StatefulListItem] for the item at the given index of `items`.
AnimatedItemBuilder _keyedItemBuilder(List<int> items) {
  return (BuildContext context, int index, Animation<double> animation) {
    return _StatefulListItem(key: ValueKey<int>(items[index]), index: items[index]);
  };
}

// Builds the keyed [_StatefulListItem] for `item` while it animates out.
AnimatedRemovedItemBuilder _keyedRemovedItemBuilder(int item) {
  return (BuildContext context, Animation<double> animation) {
    return _StatefulListItem(key: ValueKey<int>(item), index: item);
  };
}

// Returns a callback that maps the key of a [_StatefulListItem] to the index
// of its item in `items`, or to null if that item is no longer in `items`.
ChildIndexGetter _findIndexIn(List<int> items) {
  return (Key key) {
    final int index = items.indexOf((key as ValueKey<int>).value);
    return index == -1 ? null : index;
  };
}

// The [State] of the [_StatefulListItem] that was built for `item`.
State _stateOfItem(WidgetTester tester, int item) {
  return tester.state(find.byKey(ValueKey<int>(item)));
}

// The strings of all [Text] widgets, ordered from the top of the screen down.
List<String?> _textsFromTop(WidgetTester tester) {
  double top(Element element) {
    return (element.renderObject! as RenderBox).localToGlobal(Offset.zero).dy;
  }

  final List<Element> elements = find.byType(Text).evaluate().toList()
    ..sort((Element a, Element b) => top(a).compareTo(top(b)));
  return elements.map((Element element) => (element.widget as Text).data).toList();
}
