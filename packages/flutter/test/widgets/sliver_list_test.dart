// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('SliverList reverse children (with keys)', (WidgetTester tester) async {
    final items = List<int>.generate(20, (int i) => i);
    const itemHeight = 300.0;
    const viewportHeight = 500.0;

    const double scrollPosition = 18 * itemHeight;
    final controller = ScrollController(initialScrollOffset: scrollPosition);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _buildSliverList(
        items: items,
        controller: controller,
        itemHeight: itemHeight,
        viewportHeight: viewportHeight,
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.offset, scrollPosition);
    expect(find.text('Tile 0'), findsNothing);
    expect(find.text('Tile 1'), findsNothing);
    expect(find.text('Tile 18'), findsOneWidget);
    expect(find.text('Tile 19'), findsOneWidget);

    await tester.pumpWidget(
      _buildSliverList(
        items: items.reversed.toList(),
        controller: controller,
        itemHeight: itemHeight,
        viewportHeight: viewportHeight,
      ),
    );
    final int frames = await tester.pumpAndSettle();
    expect(frames, 1); // ensures that there is no (animated) bouncing of the scrollable

    expect(controller.offset, scrollPosition);
    expect(find.text('Tile 19'), findsNothing);
    expect(find.text('Tile 18'), findsNothing);
    expect(find.text('Tile 1'), findsOneWidget);
    expect(find.text('Tile 0'), findsOneWidget);

    controller.jumpTo(0.0);
    await tester.pumpAndSettle();

    expect(controller.offset, 0.0);
    expect(find.text('Tile 19'), findsOneWidget);
    expect(find.text('Tile 18'), findsOneWidget);
    expect(find.text('Tile 1'), findsNothing);
    expect(find.text('Tile 0'), findsNothing);
  });

  testWidgets('SliverList replace children (with keys)', (WidgetTester tester) async {
    final items = List<int>.generate(20, (int i) => i);
    const itemHeight = 300.0;
    const viewportHeight = 500.0;

    const double scrollPosition = 18 * itemHeight;
    final controller = ScrollController(initialScrollOffset: scrollPosition);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _buildSliverList(
        items: items,
        controller: controller,
        itemHeight: itemHeight,
        viewportHeight: viewportHeight,
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.offset, scrollPosition);
    expect(find.text('Tile 0'), findsNothing);
    expect(find.text('Tile 1'), findsNothing);
    expect(find.text('Tile 18'), findsOneWidget);
    expect(find.text('Tile 19'), findsOneWidget);

    await tester.pumpWidget(
      _buildSliverList(
        items: items.map<int>((int i) => i + 100).toList(),
        controller: controller,
        itemHeight: itemHeight,
        viewportHeight: viewportHeight,
      ),
    );
    final int frames = await tester.pumpAndSettle();
    expect(frames, 1); // ensures that there is no (animated) bouncing of the scrollable

    expect(controller.offset, scrollPosition);
    expect(find.text('Tile 0'), findsNothing);
    expect(find.text('Tile 1'), findsNothing);
    expect(find.text('Tile 18'), findsNothing);
    expect(find.text('Tile 19'), findsNothing);

    expect(find.text('Tile 100'), findsNothing);
    expect(find.text('Tile 101'), findsNothing);
    expect(find.text('Tile 118'), findsOneWidget);
    expect(find.text('Tile 119'), findsOneWidget);

    controller.jumpTo(0.0);
    await tester.pumpAndSettle();

    expect(controller.offset, 0.0);
    expect(find.text('Tile 100'), findsOneWidget);
    expect(find.text('Tile 101'), findsOneWidget);
    expect(find.text('Tile 118'), findsNothing);
    expect(find.text('Tile 119'), findsNothing);
  });

  testWidgets('SliverList replace with shorter children list (with keys)', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(20, (int i) => i);
    const itemHeight = 300.0;
    const viewportHeight = 500.0;

    final double scrollPosition = items.length * itemHeight - viewportHeight;
    final controller = ScrollController(initialScrollOffset: scrollPosition);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _buildSliverList(
        items: items,
        controller: controller,
        itemHeight: itemHeight,
        viewportHeight: viewportHeight,
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.offset, scrollPosition);
    expect(find.text('Tile 0'), findsNothing);
    expect(find.text('Tile 1'), findsNothing);
    expect(find.text('Tile 17'), findsNothing);
    expect(find.text('Tile 18'), findsOneWidget);
    expect(find.text('Tile 19'), findsOneWidget);

    await tester.pumpWidget(
      _buildSliverList(
        items: items.sublist(0, items.length - 1),
        controller: controller,
        itemHeight: itemHeight,
        viewportHeight: viewportHeight,
      ),
    );
    final int frames = await tester.pumpAndSettle();
    expect(frames, 1); // No animation when content shrinks suddenly.

    expect(controller.offset, scrollPosition - itemHeight);
    expect(find.text('Tile 0'), findsNothing);
    expect(find.text('Tile 1'), findsNothing);
    expect(find.text('Tile 17'), findsOneWidget);
    expect(find.text('Tile 18'), findsOneWidget);
    expect(find.text('Tile 19'), findsNothing);
  });

  testWidgets('SliverList should layout first child in case of child reordering', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/35904.
    var items = <String>['1', '2'];
    final controller1 = ScrollController();
    addTearDown(controller1.dispose);
    await tester.pumpWidget(_buildSliverListRenderWidgetChild(items, controller1));
    await tester.pumpAndSettle();

    expect(find.text('Tile 1'), findsOneWidget);
    expect(find.text('Tile 2'), findsOneWidget);

    items = items.reversed.toList();
    final controller2 = ScrollController();
    addTearDown(controller2.dispose);
    await tester.pumpWidget(_buildSliverListRenderWidgetChild(items, controller2));
    await tester.pumpAndSettle();

    expect(find.text('Tile 1'), findsOneWidget);
    expect(find.text('Tile 2'), findsOneWidget);
  });

  testWidgets('SliverList should recalculate inaccurate layout offset case 1', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/42142.
    final items = List<int>.generate(20, (int i) => i);
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _buildSliverList(
        items: List<int>.of(items),
        controller: controller,
        itemHeight: 50,
        viewportHeight: 200,
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.text('Tile 2'), const Offset(0.0, -1000.0));
    await tester.pumpAndSettle();

    // Viewport should be scrolled to the end of list.
    expect(controller.offset, 800.0);
    expect(find.text('Tile 15'), findsNothing);
    expect(find.text('Tile 16'), findsOneWidget);
    expect(find.text('Tile 17'), findsOneWidget);
    expect(find.text('Tile 18'), findsOneWidget);
    expect(find.text('Tile 19'), findsOneWidget);

    // Prepends item to the list.
    items.insert(0, -1);
    await tester.pumpWidget(
      _buildSliverList(
        items: List<int>.of(items),
        controller: controller,
        itemHeight: 50,
        viewportHeight: 200,
      ),
    );
    await tester.pump();
    // We need second pump to ensure the scheduled animation gets run.
    await tester.pumpAndSettle();
    // Scroll offset should stay the same, and the items in viewport should be
    // shifted by one.
    expect(controller.offset, 800.0);
    expect(find.text('Tile 14'), findsNothing);
    expect(find.text('Tile 15'), findsOneWidget);
    expect(find.text('Tile 16'), findsOneWidget);
    expect(find.text('Tile 17'), findsOneWidget);
    expect(find.text('Tile 18'), findsOneWidget);
    expect(find.text('Tile 19'), findsNothing);

    // Drags back to beginning and newly added item is visible.
    await tester.drag(find.text('Tile 16'), const Offset(0.0, 1000.0));
    await tester.pumpAndSettle();
    expect(controller.offset, 0.0);
    expect(find.text('Tile -1'), findsOneWidget);
    expect(find.text('Tile 0'), findsOneWidget);
    expect(find.text('Tile 1'), findsOneWidget);
    expect(find.text('Tile 2'), findsOneWidget);
    expect(find.text('Tile 3'), findsNothing);
  });

  testWidgets('SliverList should recalculate inaccurate layout offset case 2', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/42142.
    final items = List<int>.generate(20, (int i) => i);
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _buildSliverList(
        items: List<int>.of(items),
        controller: controller,
        itemHeight: 50,
        viewportHeight: 200,
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.text('Tile 2'), const Offset(0.0, -1000.0));
    await tester.pumpAndSettle();

    // Viewport should be scrolled to the end of list.
    expect(controller.offset, 800.0);
    expect(find.text('Tile 15'), findsNothing);
    expect(find.text('Tile 16'), findsOneWidget);
    expect(find.text('Tile 17'), findsOneWidget);
    expect(find.text('Tile 18'), findsOneWidget);
    expect(find.text('Tile 19'), findsOneWidget);

    // Reorders item to the front. This should make item 19 to be first child
    // with layout offset = null.
    final int swap = items[19];
    items[19] = items[3];
    items[3] = swap;

    await tester.pumpWidget(
      _buildSliverList(
        items: List<int>.of(items),
        controller: controller,
        itemHeight: 50,
        viewportHeight: 200,
      ),
    );
    await tester.pump();
    // We need second pump to ensure the scheduled animation gets run.
    await tester.pumpAndSettle();
    // Scroll offset should stay the same
    expect(controller.offset, 800.0);
    expect(find.text('Tile 14'), findsNothing);
    expect(find.text('Tile 15'), findsNothing);
    expect(find.text('Tile 16'), findsOneWidget);
    expect(find.text('Tile 17'), findsOneWidget);
    expect(find.text('Tile 18'), findsOneWidget);
    expect(find.text('Tile 3'), findsOneWidget);
  });

  testWidgets(
    'SliverList should start to perform layout from the initial child when there is no valid offset',
    (WidgetTester tester) async {
      // Regression test for https://github.com/flutter/flutter/issues/66198.
      var isShow = true;
      final controller = ScrollController();
      addTearDown(controller.dispose);

      Widget buildSliverList(ScrollController controller) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              height: 200,
              child: ListView(
                controller: controller,
                children: <Widget>[
                  if (isShow)
                    for (int i = 0; i < 20; i++) SizedBox(height: 50, child: Text('Tile $i')),
                  const SizedBox(), // Use this widget to occupy the position where the offset is 0 when rebuild
                  const SizedBox(key: Key('key0'), height: 50.0),
                  const SizedBox(key: Key('key1'), height: 50.0),
                ],
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildSliverList(controller));
      await tester.pumpAndSettle();

      // Scrolling to the bottom.
      await tester.drag(find.text('Tile 2'), const Offset(0.0, -1000.0));
      await tester.pumpAndSettle();

      // Viewport should be scrolled to the end of list.
      expect(controller.offset, 900.0);
      expect(find.text('Tile 17'), findsNothing);
      expect(find.text('Tile 18'), findsOneWidget);
      expect(find.text('Tile 19'), findsOneWidget);
      expect(find.byKey(const Key('key0')), findsOneWidget);
      expect(find.byKey(const Key('key1')), findsOneWidget);

      // Trigger rebuild.
      isShow = false;
      await tester.pumpWidget(buildSliverList(controller));

      // After rebuild, [ContainerRenderObjectMixin] has two children, and
      // neither of them has a valid layout offset.
      // SliverList can layout normally without any assert or dead loop.
      // Only the 'SizeBox' show in the viewport.
      expect(controller.offset, 0.0);
      expect(find.text('Tile 0'), findsNothing);
      expect(find.text('Tile 19'), findsNothing);
      expect(find.byKey(const Key('key0')), findsOneWidget);
      expect(find.byKey(const Key('key1')), findsOneWidget);
    },
  );

  testWidgets('SliverList.builder respects semanticIndexOffset', (WidgetTester tester) async {
    await tester.pumpWidget(_buildSliverListBuilder(semanticIndexOffset: 5));

    IndexedSemantics semanticsForTile(int i) {
      return tester.widget<IndexedSemantics>(
        find.ancestor(of: find.text('Tile $i'), matching: find.byType(IndexedSemantics)).first,
      );
    }

    final IndexedSemantics s0 = semanticsForTile(0);
    final IndexedSemantics s1 = semanticsForTile(1);
    final IndexedSemantics s2 = semanticsForTile(2);

    expect(s0.index, 5);
    expect(s1.index, 6);
    expect(s2.index, 7);
  });

  testWidgets('SliverMultiBoxAdaptorElement.childCount scopes 53-bit cap to JS web', (
    WidgetTester tester,
  ) async {
    const jsMaxSafeInteger = 9007199254740991; // 2^53 - 1
    const jsCap = 9007199254740992; // 2^53
    int? targetCount;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            SliverList.builder(
              itemBuilder: (BuildContext context, int index) {
                if (targetCount case final int count when index >= count) {
                  return null;
                }
                return const SizedBox(height: 10);
              },
            ),
          ],
        ),
      ),
    );

    final SliverMultiBoxAdaptorElement element = tester.element<SliverMultiBoxAdaptorElement>(
      find.byType(SliverList),
    );

    targetCount = jsMaxSafeInteger;
    expect(element.childCount, jsMaxSafeInteger);

    if (kIsWeb && !kIsWasm) {
      targetCount = jsCap;
      expect(() => element.childCount, throwsFlutterError);
    } else {
      targetCount = jsCap;
      expect(element.childCount, jsCap);

      final int above53BitCount = int.parse('18014398509482021'); // 2^54 + 37
      targetCount = above53BitCount;
      expect(element.childCount, above53BitCount);
    }
  });

  testWidgets(
    'SliverList reports clear error when findChildIndexCallback returns duplicate index',
    (WidgetTester tester) async {
      var triggerDuplicateIndex = false;
      late StateSetter setState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setter) {
              setState = setter;
              return CustomScrollView(
                slivers: <Widget>[
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (BuildContext context, int index) {
                        return SizedBox(
                          key: ValueKey<int>(index),
                          height: 50.0,
                          child: Text('Tile $index'),
                        );
                      },
                      childCount: 2,
                      findChildIndexCallback: (Key key) {
                        final int value = (key as ValueKey<int>).value;
                        return triggerDuplicateIndex ? 0 : value;
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );

      expect(tester.takeException(), isNull);

      setState(() {
        triggerDuplicateIndex = true;
      });
      await tester.pump();

      final Object? exception = tester.takeException();
      expect(exception, isA<FlutterError>());
      expect(
        exception.toString(),
        contains('Multiple children returned the same index from findChildIndexCallback.'),
      );
    },
  );

  testWidgets('SliverList reports clear error when findChildIndexCallback returns duplicate index', (
    WidgetTester tester,
  ) async {
    var triggerDuplicateIndex = false;
    late StateSetter setState;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setter) {
            setState = setter;
            return CustomScrollView(
              slivers: <Widget>[
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (BuildContext context, int index) {
                      return SizedBox(
                        key: ValueKey<int>(index),
                        height: 50.0,
                        child: Text('Tile $index'),
                      );
                    },
                    childCount: 2,
                    findChildIndexCallback: (Key key) {
                      final int value = (key as ValueKey<int>).value;
                      return triggerDuplicateIndex ? 0 : value;
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );

    expect(tester.takeException(), isNull);

    setState(() {
      triggerDuplicateIndex = true;
    });
    await tester.pump();

    final Object? exception = tester.takeException();
    expect(exception, isA<FlutterError>());
    expect(
      exception.toString(),
      contains('Multiple children returned the same index from findChildIndexCallback.'),
    );
  });
}

Widget _buildSliverListRenderWidgetChild(List<String> items, ScrollController controller) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: SizedBox(
      height: 500,
      child: CustomScrollView(
        controller: controller,
        slivers: <Widget>[
          SliverList.builder(
            itemCount: items.length,
            itemBuilder: (BuildContext context, int index) {
              return SizedBox(key: Key(items[index]), child: Text('Tile ${items[index]}'));
            },
          ),
        ],
      ),
    ),
  );
}

Widget _buildSliverList({
  List<int> items = const <int>[],
  ScrollController? controller,
  double itemHeight = 500.0,
  double viewportHeight = 300.0,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: SizedBox(
        height: viewportHeight,
        child: CustomScrollView(
          controller: controller,
          slivers: <Widget>[
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (BuildContext context, int i) {
                  return SizedBox(
                    key: ValueKey<int>(items[i]),
                    height: itemHeight,
                    child: Text('Tile ${items[i]}'),
                  );
                },
                findChildIndexCallback: (Key key) {
                  final valueKey = key as ValueKey<int>;
                  final int index = items.indexOf(valueKey.value);
                  return index == -1 ? null : index;
                },
                childCount: items.length,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _buildSliverListBuilder({
  ScrollController? controller,
  int itemCount = 3,
  int semanticIndexOffset = 0,
  double itemHeight = 50.0,
  double viewportHeight = 200.0,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: SizedBox(
        height: viewportHeight,
        child: CustomScrollView(
          controller: controller,
          slivers: <Widget>[
            SliverList.builder(
              itemCount: itemCount,
              semanticIndexOffset: semanticIndexOffset,
              itemBuilder: (BuildContext context, int index) {
                return SizedBox(height: itemHeight, child: Text('Tile $index'));
              },
            ),
          ],
        ),
      ),
    ),
  );
}
