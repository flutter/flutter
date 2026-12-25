// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Regression test for https://github.com/flutter/flutter/issues/100451
  testWidgets('SliverAnimatedGrid.builder respects findChildIndexCallback', (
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
                SliverAnimatedGrid(
                  initialItemCount: itemCount,
                  itemBuilder: (BuildContext context, int index, Animation<double> animation) =>
                      Container(key: Key('$index'), height: 2000.0),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 100.0,
                    mainAxisSpacing: 10.0,
                    crossAxisSpacing: 10.0,
                  ),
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

  testWidgets('AnimatedGrid', (WidgetTester tester) async {
    Widget builder(BuildContext context, int index, Animation<double> animation) {
      return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
    }

    final listKey = GlobalKey<AnimatedGridState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedGrid(
          key: listKey,
          initialItemCount: 2,
          itemBuilder: builder,
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 100.0,
            mainAxisSpacing: 10.0,
            crossAxisSpacing: 10.0,
          ),
        ),
      ),
    );

    expect(
      find.byWidgetPredicate((Widget widget) {
        return widget is SliverAnimatedGrid &&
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

    listKey.currentState!.insertAllItems(0, 2);
    await tester.pump();
    expect(find.text('item 2'), findsOneWidget);
    expect(find.text('item 3'), findsOneWidget);

    // Test for removeAllItems.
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

  group('SliverAnimatedGrid', () {
    testWidgets('initialItemCount', (WidgetTester tester) async {
      final animations = <int, Animation<double>>{};

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverAnimatedGrid(
                initialItemCount: 2,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  animations[index] = animation;
                  return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
                },
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 100.0,
                  mainAxisSpacing: 10.0,
                  crossAxisSpacing: 10.0,
                ),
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
      final listKey = GlobalKey<SliverAnimatedGridState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverAnimatedGrid(
                key: listKey,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return ScaleTransition(
                    key: ValueKey<int>(index),
                    scale: animation,
                    child: SizedBox(height: 100.0, child: Center(child: Text('item $index'))),
                  );
                },
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 100.0,
                ),
              ),
            ],
          ),
        ),
      );

      double itemScale(int index) => tester
          .widget<ScaleTransition>(find.byKey(ValueKey<int>(index), skipOffstage: false))
          .scale
          .value;
      double itemLeft(int index) =>
          tester.getTopLeft(find.byKey(ValueKey<int>(index), skipOffstage: false)).dx;
      double itemRight(int index) =>
          tester.getTopRight(find.byKey(ValueKey<int>(index), skipOffstage: false)).dx;

      listKey.currentState!.insertItem(0, duration: const Duration(milliseconds: 100));
      await tester.pump();

      // Newly inserted item 0's scale should animate from 0 to 1
      expect(itemScale(0), 0.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemScale(0), 0.5);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemScale(0), 1.0);

      // The list now contains one fully expanded item at the top:
      expect(find.text('item 0'), findsOneWidget);
      expect(itemLeft(0), 0.0);
      expect(itemRight(0), 100.0);

      listKey.currentState!.insertItem(0, duration: const Duration(milliseconds: 100));
      listKey.currentState!.insertItem(0, duration: const Duration(milliseconds: 100));
      await tester.pump();

      // The scale of the newly inserted items at index 0 and 1 should animate
      // from 0 to 1.
      // The scale of the original item, now at index 2, should remain 1.
      expect(itemScale(0), 0.0);
      expect(itemScale(1), 0.0);
      expect(itemScale(2), 1.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemScale(0), 0.5);
      expect(itemScale(1), 0.5);
      expect(itemScale(2), 1.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemScale(0), 1.0);
      expect(itemScale(1), 1.0);
      expect(itemScale(2), 1.0);

      // The newly inserted "item 1" and "item 2" appear above "item 0"
      expect(find.text('item 0'), findsOneWidget);
      expect(find.text('item 1'), findsOneWidget);
      expect(find.text('item 2'), findsOneWidget);
      expect(itemLeft(0), 0.0);
      expect(itemRight(0), 100.0);
      expect(itemLeft(1), 100.0);
      expect(itemRight(1), 200.0);
      expect(itemLeft(2), 200.0);
      expect(itemRight(2), 300.0);
    });

    testWidgets('insertAll', (WidgetTester tester) async {
      final listKey = GlobalKey<SliverAnimatedGridState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverAnimatedGrid(
                key: listKey,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return ScaleTransition(
                    key: ValueKey<int>(index),
                    scale: animation,
                    child: SizedBox(height: 100.0, child: Center(child: Text('item $index'))),
                  );
                },
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 100.0,
                ),
              ),
            ],
          ),
        ),
      );

      double itemScale(int index) => tester
          .widget<ScaleTransition>(find.byKey(ValueKey<int>(index), skipOffstage: false))
          .scale
          .value;
      double itemLeft(int index) =>
          tester.getTopLeft(find.byKey(ValueKey<int>(index), skipOffstage: false)).dx;
      double itemRight(int index) =>
          tester.getTopRight(find.byKey(ValueKey<int>(index), skipOffstage: false)).dx;

      listKey.currentState!.insertAllItems(0, 2, duration: const Duration(milliseconds: 100));
      await tester.pump();

      // Newly inserted items 0 & 1's scale should animate from 0 to 1
      expect(itemScale(0), 0.0);
      expect(itemScale(1), 0.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemScale(0), 0.5);
      expect(itemScale(1), 0.5);
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemScale(0), 1.0);
      expect(itemScale(1), 1.0);

      // The list now contains two fully expanded items at the top:
      expect(find.text('item 0'), findsOneWidget);
      expect(find.text('item 1'), findsOneWidget);
      expect(itemLeft(0), 0.0);
      expect(itemRight(0), 100.0);
      expect(itemLeft(1), 100.0);
      expect(itemRight(1), 200.0);
    });

    testWidgets('remove', (WidgetTester tester) async {
      final listKey = GlobalKey<SliverAnimatedGridState>();
      final items = <int>[0, 1, 2];

      Widget buildItem(BuildContext context, int item, Animation<double> animation) {
        return ScaleTransition(
          key: ValueKey<int>(item),
          scale: animation,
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
              SliverAnimatedGrid(
                key: listKey,
                initialItemCount: 3,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return buildItem(context, items[index], animation);
                },
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 100.0,
                ),
              ),
            ],
          ),
        ),
      );

      double itemScale(int index) => tester
          .widget<ScaleTransition>(find.byKey(ValueKey<int>(index), skipOffstage: false))
          .scale
          .value;
      double itemLeft(int index) =>
          tester.getTopLeft(find.byKey(ValueKey<int>(index), skipOffstage: false)).dx;
      double itemRight(int index) =>
          tester.getTopRight(find.byKey(ValueKey<int>(index), skipOffstage: false)).dx;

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
      expect(itemLeft(0), 0.0);
      expect(itemRight(0), 100.0);
      expect(itemLeft(1), 100.0);
      expect(itemRight(1), 200.0);
      expect(itemLeft(2), 200.0);
      expect(itemRight(2), 300.0);

      // Newly removed item 0's height should animate from 100 to 0 over 100ms

      // Items 0, 1, 2 at 0, 50, 150. Item 0's height is 50.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(itemScale(0), 0.5);
      expect(itemScale(1), 1.0);
      expect(itemScale(2), 1.0);

      // Items 1, 2 at 0, 100.
      await tester.pumpAndSettle();
      expect(itemLeft(1), 0.0);
      expect(itemRight(1), 100.0);
      expect(itemLeft(2), 100.0);
      expect(itemRight(2), 200.0);
    });

    testWidgets('removeAll', (WidgetTester tester) async {
      final listKey = GlobalKey<SliverAnimatedGridState>();
      final items = <int>[0, 1, 2];

      Widget buildItem(BuildContext context, int item, Animation<double> animation) {
        return ScaleTransition(
          key: ValueKey<int>(item),
          scale: animation,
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
              SliverAnimatedGrid(
                key: listKey,
                initialItemCount: 3,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return buildItem(context, items[index], animation);
                },
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 100.0,
                ),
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
      final listKey = GlobalKey<SliverAnimatedGridState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverList.list(
                children: const <Widget>[SizedBox(height: 100), SizedBox(height: 100)],
              ),
              SliverAnimatedGrid(
                key: listKey,
                initialItemCount: 3,
                itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                  return SizedBox(height: 100, child: Text('item $index'));
                },
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 100.0,
                ),
              ),
            ],
          ),
        ),
      );

      expect(tester.getTopLeft(find.text('item 0')).dx, 0);
      expect(tester.getTopLeft(find.text('item 1')).dx, 100);

      listKey.currentState!.insertItem(3);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('item 3')).dx, 300);

      listKey.currentState!.removeItem(0, (BuildContext context, Animation<double> animation) {
        return ScaleTransition(
          scale: animation,
          key: const ObjectKey('removing'),
          child: const SizedBox(height: 100, child: Text('removing')),
        );
      }, duration: const Duration(seconds: 1));

      await tester.pump();
      expect(find.text('item 3'), findsNothing);

      await tester.pump(const Duration(milliseconds: 500));
      expect(
        tester
            .widget<ScaleTransition>(find.byKey(const ObjectKey('removing'), skipOffstage: false))
            .scale
            .value,
        0.5,
      );
      expect(tester.getTopLeft(find.text('item 0')).dx, 100);

      await tester.pumpAndSettle();
      expect(find.text('removing'), findsNothing);
      expect(tester.getTopLeft(find.text('item 0')).dx, 0);
    });

    testWidgets(
      'passes correctly derived index of findChildIndexCallback to the inner SliverChildBuilderDelegate',
      (WidgetTester tester) async {
        final items = <int>[0, 1, 2, 3];
        final listKey = GlobalKey<SliverAnimatedGridState>();

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: CustomScrollView(
              slivers: <Widget>[
                SliverAnimatedGrid(
                  key: listKey,
                  initialItemCount: items.length,
                  itemBuilder: (BuildContext context, int index, Animation<double> animation) {
                    return _StatefulListItem(key: ValueKey<int>(items[index]), index: index);
                  },
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 100.0,
                    mainAxisSpacing: 10.0,
                    crossAxisSpacing: 10.0,
                  ),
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
    'AnimatedGrid.of() and maybeOf called with a context that does not contain AnimatedGrid',
    (WidgetTester tester) async {
      final GlobalKey key = GlobalKey();
      await tester.pumpWidget(Container(key: key));
      late FlutterError error;
      expect(AnimatedGrid.maybeOf(key.currentContext!), isNull);
      try {
        AnimatedGrid.of(key.currentContext!);
      } on FlutterError catch (e) {
        error = e;
      }
      expect(error.diagnostics.length, 4);
      expect(error.diagnostics[2].level, DiagnosticLevel.hint);
      expect(
        error.diagnostics[2].toStringDeep(),
        equalsIgnoringHashCodes(
          'This can happen when the context provided is from the same\n'
          'StatefulWidget that built the AnimatedGrid. Please see the\n'
          'AnimatedGrid documentation for examples of how to refer to an\n'
          'AnimatedGridState object:\n'
          '  https://api.flutter.dev/flutter/widgets/AnimatedGridState-class.html\n',
        ),
      );
      expect(error.diagnostics[3], isA<DiagnosticsProperty<Element>>());
      expect(
        error.toStringDeep(),
        equalsIgnoringHashCodes(
          'FlutterError\n'
          '   AnimatedGrid.of() called with a context that does not contain an\n'
          '   AnimatedGrid.\n'
          '   No AnimatedGrid ancestor could be found starting from the context\n'
          '   that was passed to AnimatedGrid.of().\n'
          '   This can happen when the context provided is from the same\n'
          '   StatefulWidget that built the AnimatedGrid. Please see the\n'
          '   AnimatedGrid documentation for examples of how to refer to an\n'
          '   AnimatedGridState object:\n'
          '     https://api.flutter.dev/flutter/widgets/AnimatedGridState-class.html\n'
          '   The context used was:\n'
          '     Container-[GlobalKey#32cc6]\n',
        ),
      );
    },
  );

  testWidgets('AnimatedGrid.clipBehavior is forwarded to its inner CustomScrollView', (
    WidgetTester tester,
  ) async {
    const Clip clipBehavior = Clip.none;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedGrid(
          initialItemCount: 2,
          clipBehavior: clipBehavior,
          itemBuilder: (BuildContext context, int index, Animation<double> _) {
            return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
          },
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 100.0,
            mainAxisSpacing: 10.0,
            crossAxisSpacing: 10.0,
          ),
        ),
      ),
    );

    expect(
      tester.widget<CustomScrollView>(find.byType(CustomScrollView)).clipBehavior,
      clipBehavior,
    );
  });

  testWidgets('AnimatedGrid.scrollCacheExtent is forwarded to its inner CustomScrollView', (
    WidgetTester tester,
  ) async {
    const scrollCacheExtent = ScrollCacheExtent.viewport(2.0);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedGrid(
          initialItemCount: 2,
          scrollCacheExtent: scrollCacheExtent,
          itemBuilder: (BuildContext context, int index, Animation<double> _) {
            return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
          },
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 100.0,
            mainAxisSpacing: 10.0,
            crossAxisSpacing: 10.0,
          ),
        ),
      ),
    );

    expect(
      tester.widget<CustomScrollView>(find.byType(CustomScrollView)).scrollCacheExtent,
      scrollCacheExtent,
    );
  });

  testWidgets('AnimatedGrid.scrollCacheExtent defaults to null', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedGrid(
          initialItemCount: 2,
          itemBuilder: (BuildContext context, int index, Animation<double> _) {
            return SizedBox(height: 100.0, child: Center(child: Text('item $index')));
          },
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 100.0,
            mainAxisSpacing: 10.0,
            crossAxisSpacing: 10.0,
          ),
        ),
      ),
    );

    expect(
      tester.widget<CustomScrollView>(find.byType(CustomScrollView)).scrollCacheExtent,
      isNull,
    );
  });

  testWidgets('AnimatedGrid applies MediaQuery padding', (WidgetTester tester) async {
    const padding = EdgeInsets.all(30.0);
    EdgeInsets? innerMediaQueryPadding;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(padding: EdgeInsets.all(30.0)),
          child: AnimatedGrid(
            initialItemCount: 6,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2),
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
    await tester.drag(find.byType(AnimatedGrid), const Offset(0.0, -1000.0));
    await tester.pumpAndSettle();

    final Offset bottomRight = tester.getBottomRight(find.byType(Placeholder).last);
    // Automatically apply the bottom padding into sliver.
    expect(bottomRight, Offset(800.0, 600.0 - padding.bottom));

    // Verify that the left/right padding is not applied.
    expect(innerMediaQueryPadding, const EdgeInsets.symmetric(horizontal: 30.0));
  });

  testWidgets('AnimatedGrid does not crash at zero area', (WidgetTester tester) async {
    tester.view.physicalSize = Size.zero;
    final controller = ScrollController();
    addTearDown(tester.view.reset);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: AnimatedGrid(
            controller: controller,
            itemBuilder: (_, int index, _) => Text('$index'),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(AnimatedGrid)), Size.zero);
    await controller.animateTo(
      0,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeIn,
    );
    await tester.pump();
  });

  // Regression test for https://github.com/flutter/flutter/issues/63185.
  testWidgets('AnimatedGrid keeps the State of keyed items after a removed item', (
    WidgetTester tester,
  ) async {
    const removeDuration = Duration(milliseconds: 100);
    final items = <int>[0, 1, 2];
    final gridKey = GlobalKey<AnimatedGridState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedGrid(
          key: gridKey,
          initialItemCount: items.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2),
          itemBuilder: _keyedItemBuilder(items),
        ),
      ),
    );

    final State stateOfItem1 = _stateOfItem(tester, 1);
    final State stateOfItem2 = _stateOfItem(tester, 2);

    final int removedItem = items.removeAt(0);
    gridKey.currentState!.removeItem(
      0,
      _keyedRemovedItemBuilder(removedItem),
      duration: removeDuration,
    );
    await tester.pump();
    // An animation only completes on the first frame after its duration.
    await tester.pump(removeDuration + const Duration(milliseconds: 1));

    expect(find.byKey(ValueKey<int>(removedItem)), findsNothing);
    // Item 1 has moved into the first cell of the grid.
    expect(tester.getTopLeft(find.byKey(const ValueKey<int>(1))), Offset.zero);
    expect(_stateOfItem(tester, 1), same(stateOfItem1));
    expect(_stateOfItem(tester, 2), same(stateOfItem2));
  });

  // Regression test for https://github.com/flutter/flutter/issues/63185.
  testWidgets('AnimatedGrid keeps the State of keyed items after an inserted item', (
    WidgetTester tester,
  ) async {
    const insertDuration = Duration(milliseconds: 100);
    const insertedItem = 3;
    final items = <int>[0, 1, 2];
    final gridKey = GlobalKey<AnimatedGridState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedGrid(
          key: gridKey,
          initialItemCount: items.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2),
          itemBuilder: _keyedItemBuilder(items),
        ),
      ),
    );

    final State stateOfItem0 = _stateOfItem(tester, 0);
    final State stateOfItem1 = _stateOfItem(tester, 1);
    final State stateOfItem2 = _stateOfItem(tester, 2);

    items.insert(0, insertedItem);
    gridKey.currentState!.insertItem(0, duration: insertDuration);
    await tester.pump();
    // An animation only completes on the first frame after its duration.
    await tester.pump(insertDuration + const Duration(milliseconds: 1));

    // The inserted item has taken the first cell of the grid.
    expect(tester.getTopLeft(find.byKey(const ValueKey<int>(insertedItem))), Offset.zero);
    expect(_stateOfItem(tester, 0), same(stateOfItem0));
    expect(_stateOfItem(tester, 1), same(stateOfItem1));
    expect(_stateOfItem(tester, 2), same(stateOfItem2));
  });

  // Regression test for https://github.com/flutter/flutter/issues/104078.
  testWidgets('AnimatedGrid keeps the State of unkeyed items when items are inserted or removed', (
    WidgetTester tester,
  ) async {
    const animationDuration = Duration(milliseconds: 100);
    const insertedItem = 3;
    final items = <int>[0, 1, 2];
    final gridKey = GlobalKey<AnimatedGridState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedGrid(
          key: gridKey,
          initialItemCount: items.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2),
          itemBuilder: (BuildContext context, int index, Animation<double> animation) {
            return _StatefulListItem(index: items[index]);
          },
        ),
      ),
    );

    final State stateOfItem0 = _stateShowingItem(tester, 0);
    final State stateOfItem1 = _stateShowingItem(tester, 1);
    final State stateOfItem2 = _stateShowingItem(tester, 2);

    items.insert(0, insertedItem);
    gridKey.currentState!.insertItem(0, duration: animationDuration);
    await tester.pump();
    // An animation only completes on the first frame after its duration.
    await tester.pump(animationDuration + const Duration(milliseconds: 1));

    // A State shows the item that it was created for, so the new State was
    // created for the inserted item, which has taken the first cell of the
    // grid.
    expect(tester.getTopLeft(find.text('item $insertedItem')), Offset.zero);
    expect(_stateShowingItem(tester, 0), same(stateOfItem0));
    expect(_stateShowingItem(tester, 1), same(stateOfItem1));
    expect(_stateShowingItem(tester, 2), same(stateOfItem2));

    items.removeAt(0);
    gridKey.currentState!.removeItem(0, (BuildContext context, Animation<double> animation) {
      return const _StatefulListItem(index: insertedItem);
    }, duration: animationDuration);
    await tester.pump();
    await tester.pump(animationDuration + const Duration(milliseconds: 1));

    expect(find.text('item $insertedItem'), findsNothing);
    // Item 0 has moved back into the first cell of the grid.
    expect(tester.getTopLeft(find.text('item 0')), Offset.zero);
    expect(_stateShowingItem(tester, 0), same(stateOfItem0));
    expect(_stateShowingItem(tester, 1), same(stateOfItem1));
    expect(_stateShowingItem(tester, 2), same(stateOfItem2));
  });

  testWidgets('AnimatedGrid creates a new State for items keyed by their index when they shift', (
    WidgetTester tester,
  ) async {
    const insertDuration = Duration(milliseconds: 100);
    const insertedItem = 3;
    final items = <int>[0, 1, 2];
    final gridKey = GlobalKey<AnimatedGridState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedGrid(
          key: gridKey,
          initialItemCount: items.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2),
          itemBuilder: (BuildContext context, int index, Animation<double> animation) {
            return _StatefulListItem(key: ValueKey<int>(index), index: items[index]);
          },
        ),
      ),
    );

    final State stateOfItem0 = _stateShowingItem(tester, 0);
    final State stateOfItem1 = _stateShowingItem(tester, 1);
    final State stateOfItem2 = _stateShowingItem(tester, 2);

    items.insert(0, insertedItem);
    gridKey.currentState!.insertItem(0, duration: insertDuration);
    await tester.pump();
    // An animation only completes on the first frame after its duration.
    await tester.pump(insertDuration + const Duration(milliseconds: 1));

    // The key of each item changed when the item moved to the next index, so
    // each item has a new State, which shows the item that it was created for.
    expect(tester.getTopLeft(find.text('item $insertedItem')), Offset.zero);
    expect(find.text('item 0'), findsOneWidget);
    expect(find.text('item 1'), findsOneWidget);
    expect(find.text('item 2'), findsOneWidget);
    expect(stateOfItem0.mounted, isFalse);
    expect(stateOfItem1.mounted, isFalse);
    expect(stateOfItem2.mounted, isFalse);
  });

  // Regression test for https://github.com/flutter/flutter/issues/153922.
  testWidgets(
    'SliverAnimatedGrid with findChildIndexCallback can move an item by removing it and inserting it again with the same key',
    (WidgetTester tester) async {
      const removeDuration = Duration(seconds: 10);
      const partOfRemoveDuration = Duration(milliseconds: 50);
      const movedItem = 0;
      const keyOfMovedItem = ValueKey<int>(movedItem);
      final items = <int>[0, 1, 2];
      final gridKey = GlobalKey<SliverAnimatedGridState>();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              SliverAnimatedGrid(
                key: gridKey,
                initialItemCount: items.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2),
                itemBuilder: _keyedItemBuilder(items),
                findChildIndexCallback: _findIndexIn(items),
              ),
            ],
          ),
        ),
      );

      final State stateOfMovedItem = _stateOfItem(tester, movedItem);
      final State stateOfItem1 = _stateOfItem(tester, 1);
      final State stateOfItem2 = _stateOfItem(tester, 2);

      // Move the first item to the end of the grid. The widget that animates
      // out has the same key as the item that is inserted.
      items.removeAt(0);
      gridKey.currentState!.removeItem(
        0,
        _keyedRemovedItemBuilder(movedItem),
        duration: removeDuration,
      );
      await tester.pump();
      await tester.pump(partOfRemoveDuration);
      items.add(movedItem);
      gridKey.currentState!.insertItem(items.length - 1);
      await tester.pump();

      // The child that animates out keeps the State of the item. The inserted
      // item is another child, with a new State.
      expect(tester.takeException(), isNull);
      final List<State> statesOfMovedItem = tester.stateList(find.byKey(keyOfMovedItem)).toList();
      expect(statesOfMovedItem, hasLength(2));
      expect(statesOfMovedItem.first, same(stateOfMovedItem));
      final State stateOfInsertedItem = statesOfMovedItem.last;
      expect(_stateOfItem(tester, 1), same(stateOfItem1));
      expect(_stateOfItem(tester, 2), same(stateOfItem2));

      // Part of the removal has already elapsed, so this frame is past its end.
      await tester.pump(removeDuration);

      expect(tester.takeException(), isNull);
      expect(stateOfMovedItem.mounted, isFalse);
      expect(_stateOfItem(tester, movedItem), same(stateOfInsertedItem));
      // Item 1 has moved into the first cell of the grid.
      expect(tester.getTopLeft(find.byKey(const ValueKey<int>(1))), Offset.zero);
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

// The [State] of the [_StatefulListItem] that shows `item`, which is the item
// that the State was created for.
State _stateShowingItem(WidgetTester tester, int item) {
  return tester.state(
    find.ancestor(of: find.text('item $item'), matching: find.byType(_StatefulListItem)),
  );
}
