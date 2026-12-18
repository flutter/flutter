// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:collection/collection.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../rendering/rendering_tester.dart' show TestClipPaintingContext;

class TestSliverChildListDelegate extends SliverChildListDelegate {
  TestSliverChildListDelegate(super.children);

  final List<String> log = <String>[];

  @override
  void didFinishLayout(int firstIndex, int lastIndex) {
    log.add('didFinishLayout firstIndex=$firstIndex lastIndex=$lastIndex');
  }
}

class Alive extends StatefulWidget {
  const Alive(this.alive, this.index, {super.key});
  final bool alive;
  final int index;

  @override
  AliveState createState() => AliveState();

  @override
  String toString({DiagnosticLevel minLevel = DiagnosticLevel.info}) => '$index $alive';
}

class AliveState extends State<Alive> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.alive;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Text('${widget.index}:$wantKeepAlive');
  }
}

typedef WhetherToKeepAlive = bool Function(int);

class _StatefulListView extends StatefulWidget {
  const _StatefulListView(this.aliveCallback);

  final WhetherToKeepAlive aliveCallback;
  @override
  _StatefulListViewState createState() => _StatefulListViewState();
}

class _StatefulListViewState extends State<_StatefulListView> {
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      // force a rebuild - the test(s) using this are verifying that the list is
      // still correct after rebuild
      onTap: () => setState,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          children: List<Widget>.generate(200, (int i) {
            return Builder(
              builder: (BuildContext context) {
                return Alive(widget.aliveCallback(i), i);
              },
            );
          }),
        ),
      ),
    );
  }
}

void main() {
  // Regression test for https://github.com/flutter/flutter/issues/100451
  testWidgets('ListView.builder respects findChildIndexCallback', (WidgetTester tester) async {
    var finderCalled = false;
    var itemCount = 7;
    late StateSetter stateSetter;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            stateSetter = setState;
            return ListView.builder(
              itemCount: itemCount,
              itemBuilder: (BuildContext _, int index) =>
                  Container(key: Key('$index'), height: 2000.0),
              findChildIndexCallback: (Key key) {
                finderCalled = true;
                return null;
              },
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

  // Regression test for https://github.com/flutter/flutter/issues/100451
  testWidgets('ListView.separated respects findChildIndexCallback', (WidgetTester tester) async {
    var finderCalled = false;
    var itemCount = 7;
    late StateSetter stateSetter;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            stateSetter = setState;
            return ListView.separated(
              itemCount: itemCount,
              itemBuilder: (BuildContext _, int index) =>
                  Container(key: Key('$index'), height: 2000.0),
              findChildIndexCallback: (Key key) {
                finderCalled = true;
                return null;
              },
              separatorBuilder: (BuildContext _, int _) => const SizedBox(),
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

  testWidgets('ListView default control', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: ListView(itemExtent: 100.0)),
      ),
    );
  });

  testWidgets('ListView itemExtent control test', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          itemExtent: 200.0,
          children: List<Widget>.generate(20, (int i) {
            return ColoredBox(color: const Color(0xFF00FF00), child: Text('$i'));
          }),
        ),
      ),
    );

    final RenderBox box = tester.renderObject<RenderBox>(find.byType(ColoredBox).first);
    expect(box.size.height, equals(200.0));

    expect(find.text('0'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsNothing);
    expect(find.text('4'), findsNothing);

    await tester.drag(find.byType(ListView), const Offset(0.0, -250.0));
    await tester.pump();

    expect(find.text('0'), findsNothing);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
    expect(find.text('5'), findsNothing);
    expect(find.text('6'), findsNothing);

    await tester.drag(find.byType(ListView), const Offset(0.0, 200.0));
    await tester.pump();

    expect(find.text('0'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('4'), findsNothing);
    expect(find.text('5'), findsNothing);
  });

  testWidgets('ListView large scroll jump', (WidgetTester tester) async {
    final log = <int>[];

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          itemExtent: 200.0,
          children: List<Widget>.generate(20, (int i) {
            return Builder(
              builder: (BuildContext context) {
                log.add(i);
                return Text('$i');
              },
            );
          }),
        ),
      ),
    );

    expect(log, equals(<int>[0, 1, 2, 3, 4, 5]));
    log.clear();

    final ScrollableState state = tester.state(find.byType(Scrollable));
    final ScrollPosition position = state.position;
    position.jumpTo(2025.0);

    expect(log, isEmpty);
    await tester.pump();

    expect(log, equals(<int>[7, 8, 9, 10, 11, 12, 13, 14, 15]));
    log.clear();

    position.jumpTo(975.0);

    expect(log, isEmpty);
    await tester.pump();

    expect(log, equals(<int>[6, 5, 4, 3, 2]));
    log.clear();
  });

  testWidgets('ListView large scroll jump and keepAlive first child not keepAlive', (
    WidgetTester tester,
  ) async {
    Future<void> checkAndScroll([String zero = '0:false']) async {
      expect(find.text(zero), findsOneWidget);
      expect(find.text('1:false'), findsOneWidget);
      expect(find.text('2:false'), findsOneWidget);
      expect(find.text('3:true'), findsOneWidget);
      expect(find.text('116:false'), findsNothing);
      final ScrollableState state = tester.state(find.byType(Scrollable));
      final ScrollPosition position = state.position;
      position.jumpTo(1025.0);

      await tester.pump();

      expect(find.text(zero), findsNothing);
      expect(find.text('1:false'), findsNothing);
      expect(find.text('2:false'), findsNothing);
      expect(find.text('3:true', skipOffstage: false), findsOneWidget);
      expect(find.text('116:false'), findsOneWidget);

      await tester.tapAt(const Offset(100.0, 100.0));
      position.jumpTo(0.0);
      await tester.pump();
      await tester.pump();

      expect(find.text(zero), findsOneWidget);
      expect(find.text('1:false'), findsOneWidget);
      expect(find.text('2:false'), findsOneWidget);
      expect(find.text('3:true'), findsOneWidget);
    }

    await tester.pumpWidget(_StatefulListView((int i) => i > 2 && i % 3 == 0));
    await checkAndScroll();

    await tester.pumpWidget(_StatefulListView((int i) => i % 3 == 0));
    await checkAndScroll('0:true');
  });

  testWidgets('ListView can build out of underflow', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(textDirection: TextDirection.ltr, child: ListView(itemExtent: 100.0)),
    );

    expect(find.text('0'), findsNothing);
    expect(find.text('1'), findsNothing);
    expect(find.text('2'), findsNothing);
    expect(find.text('3'), findsNothing);
    expect(find.text('4'), findsNothing);
    expect(find.text('5'), findsNothing);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          itemExtent: 100.0,
          children: List<Widget>.generate(2, (int i) {
            return Text('$i');
          }),
        ),
      ),
    );

    expect(find.text('0'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsNothing);
    expect(find.text('3'), findsNothing);
    expect(find.text('4'), findsNothing);
    expect(find.text('5'), findsNothing);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          itemExtent: 100.0,
          children: List<Widget>.generate(5, (int i) {
            return Text('$i');
          }),
        ),
      ),
    );

    expect(find.text('0'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
    expect(find.text('5'), findsNothing);
  });

  testWidgets('ListView can build out of overflow padding', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox.shrink(
            child: ListView(
              padding: const EdgeInsets.all(8.0),
              children: const <Widget>[Text('padded', textDirection: TextDirection.ltr)],
            ),
          ),
        ),
      ),
    );
    expect(find.text('padded', skipOffstage: false), findsOneWidget);
  });

  testWidgets('ListView with itemExtent in unbounded context', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SingleChildScrollView(
          child: ListView(
            itemExtent: 100.0,
            shrinkWrap: true,
            children: List<Widget>.generate(20, (int i) {
              return Text('$i');
            }),
          ),
        ),
      ),
    );

    expect(find.text('0'), findsOneWidget);
    expect(find.text('19'), findsOneWidget);
  });

  testWidgets('ListView with shrink wrap in bounded context correctly uses cache extent', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          height: 400,
          child: ListView(
            itemExtent: 100.0,
            shrinkWrap: true,
            children: List<Widget>.generate(20, (int i) {
              return Text('Text $i');
            }),
          ),
        ),
      ),
    );
    expect(tester.getSemantics(find.text('Text 5')), matchesSemantics());
    expect(
      tester.getSemantics(find.text('Text 6', skipOffstage: false)),
      matchesSemantics(isHidden: true),
    );
    expect(
      tester.getSemantics(find.text('Text 7', skipOffstage: false)),
      matchesSemantics(isHidden: true),
    );
    expect(
      tester.getSemantics(find.text('Text 8', skipOffstage: false)),
      matchesSemantics(isHidden: true),
    );
    handle.dispose();
  });

  testWidgets('ListView hidden items should stay hidden if their semantics are updated', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          height: 400,
          child: ListView(
            itemExtent: 100.0,
            shrinkWrap: true,
            children: List<Widget>.generate(20, (int i) {
              return Text('Text $i');
            }),
          ),
        ),
      ),
    );
    // Scrollable maybe be marked dirty after layout.
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.text('Text 5')), matchesSemantics());
    expect(
      tester.getSemantics(find.text('Text 6', skipOffstage: false)),
      matchesSemantics(isHidden: true),
    );
    expect(
      tester.getSemantics(find.text('Text 7', skipOffstage: false)),
      matchesSemantics(isHidden: true),
    );
    expect(
      tester.getSemantics(find.text('Text 8', skipOffstage: false)),
      matchesSemantics(isHidden: true),
    );

    // Marks Text 6 semantics as dirty.
    final RenderObject text6 = tester.renderObject(find.text('Text 6', skipOffstage: false));
    text6.markNeedsSemanticsUpdate();

    // Verify the semantics is still hidden.
    await tester.pump();
    expect(
      tester.getSemantics(find.text('Text 6', skipOffstage: false)),
      matchesSemantics(isHidden: true),
    );

    handle.dispose();
  });

  testWidgets('didFinishLayout has correct indices', (WidgetTester tester) async {
    final delegate = TestSliverChildListDelegate(
      List<Widget>.generate(20, (int i) {
        return Text('$i', textDirection: TextDirection.ltr);
      }),
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.custom(itemExtent: 110.0, childrenDelegate: delegate),
      ),
    );

    expect(delegate.log, equals(<String>['didFinishLayout firstIndex=0 lastIndex=9']));
    delegate.log.clear();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.custom(itemExtent: 210.0, childrenDelegate: delegate),
      ),
    );

    expect(delegate.log, equals(<String>['didFinishLayout firstIndex=0 lastIndex=5']));
    delegate.log.clear();

    await tester.drag(find.byType(ListView), const Offset(0.0, -600.0));

    expect(delegate.log, isEmpty);

    await tester.pump();

    expect(delegate.log, equals(<String>['didFinishLayout firstIndex=0 lastIndex=7']));
    delegate.log.clear();
  });

  testWidgets('ListView automatically pad MediaQuery on axis', (WidgetTester tester) async {
    EdgeInsets? innerMediaQueryPadding;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(padding: EdgeInsets.all(30.0)),
          child: ListView(
            children: <Widget>[
              const Text('top', textDirection: TextDirection.ltr),
              Builder(
                builder: (BuildContext context) {
                  innerMediaQueryPadding = MediaQuery.paddingOf(context);
                  return Container();
                },
              ),
            ],
          ),
        ),
      ),
    );
    // Automatically apply the top/bottom padding into sliver.
    expect(tester.getTopLeft(find.text('top')).dy, 30.0);
    // Leave left/right padding as is for children.
    expect(innerMediaQueryPadding, const EdgeInsets.symmetric(horizontal: 30.0));
  });

  testWidgets('ListView clips if overflow is smaller than cacheExtent', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/17426.

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            height: 200.0,
            child: ListView(
              cacheExtent: 500.0,
              children: <Widget>[
                Container(height: 90.0),
                Container(height: 110.0),
                Container(height: 80.0),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.byType(Viewport), paints..clipRect());
  });

  testWidgets(
    'ListView allows touch on children when reaching an edge and over-scrolling / settling',
    (WidgetTester tester) async {
      var tapped = false;
      final controller = ScrollController();
      addTearDown(controller.dispose);

      const frame = Duration(milliseconds: 16);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ListView.builder(
            controller: controller,
            physics: const BouncingScrollPhysics(),
            itemCount: 15,
            itemBuilder: (BuildContext context, int index) {
              return GestureDetector(
                onTap: () {
                  tapped = true;
                },
                child: SizedBox(height: 100.0, child: Text('Item $index')),
              );
            },
          ),
        ),
      );

      // Tapping on an item in an idle scrollable should register the tap
      await tester.tap(find.text('Item 0'));
      expect(tapped, isTrue);
      tapped = false;

      await tester.fling(find.byType(ListView), const Offset(0.0, 80.0), 1000.0);
      // Pump a few frames to ensure the scrollable is in an over-scrolled state
      for (var i = 0; i < 5; i++) {
        await tester.pump(frame);
      }

      expect(controller.offset, lessThan(0.0));

      // Tapping on an item in an over-scrolled state should register the tap
      await tester.tap(find.text('Item 1'));
      expect(tapped, isTrue);
      tapped = false;

      await tester.pumpAndSettle();
      expect(controller.offset, 0.0);

      // Tapping on an item in an idle scrollable should register the tap
      await tester.tap(find.text('Item 2'));
      expect(tapped, isTrue);
      tapped = false;

      // Jump somewhere in the middle of the list
      controller.jumpTo(101.0);
      expect(controller.offset, equals(101.0));

      await tester.tap(find.text('Item 3'));
      expect(tapped, isTrue);
      tapped = false;

      await tester.pumpAndSettle();

      // Strong fling down, to over-scroll the list at the top
      await tester.fling(find.byType(ListView), const Offset(0.0, 500.0), 5000.0);

      for (var i = 0; i < 5; i++) {
        await tester.pump(frame);
      }

      // Ensure the scrollable is over-scrolled
      expect(controller.offset, lessThan(0.0));

      // Now we are settling, all taps should be registered
      await tester.tap(find.text('Item 2'));
      expect(tapped, isTrue);
      tapped = false;

      await tester.pump(frame);

      await tester.tap(find.text('Item 2'));
      expect(tapped, isTrue);
      tapped = false;

      await tester.pumpAndSettle();

      await tester.tap(find.text('Item 2'));
      expect(tapped, isTrue);
      tapped = false;
    },
  );

  testWidgets('ListView absorbs touch to stop scrolling when not at the edge', (
    WidgetTester tester,
  ) async {
    var tapped = false;
    final controller = ScrollController();
    addTearDown(controller.dispose);

    const frame = Duration(milliseconds: 16);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          controller: controller,
          physics: const BouncingScrollPhysics(),
          itemCount: 15,
          itemBuilder: (BuildContext context, int index) {
            return GestureDetector(
              onTap: () {
                tapped = true;
              },
              child: SizedBox(height: 100.0, child: Text('Item $index')),
            );
          },
        ),
      ),
    );

    // Jump somewhere in the middle of the list
    controller.jumpTo(101.0);
    expect(controller.offset, equals(101.0));

    // Tap on an item, it should register the tap
    await tester.tap(find.text('Item 3'));
    expect(tapped, isTrue);
    tapped = false;

    // Fling the list, it should start scrolling. Bot not to the edge
    await tester.fling(find.byType(ListView), const Offset(0.0, 100.0), 1000.0);

    await tester.pump(frame);

    final double offset = controller.offset;

    // Ensure we are somewhere between 0 and the starting offset
    expect(controller.offset, lessThan(101.0));
    expect(controller.offset, greaterThan(0.0));

    await tester.tap(
      find.text('Item 2'),
      warnIfMissed: false,
    ); // The tap should be absorbed by the ListView. Therefore warnIfMissed is set to false
    expect(tapped, isFalse);

    // Ensure the scrollable stops in place and doesn't scroll further
    await tester.pump(frame);
    expect(offset, equals(controller.offset));
    await tester.pumpAndSettle();
    expect(offset, equals(controller.offset));

    // Tapping on an item should register the tap normally, as the scrollable is idle
    await tester.tap(find.text('Item 2'));
    expect(tapped, isTrue);
    tapped = false;
  });

  testWidgets('Horizontal ListView, when over-scrolled at the end allows touches on children', (
    WidgetTester tester,
  ) async {
    var tapped = false;
    final controller = ScrollController();
    addTearDown(controller.dispose);

    const frame = Duration(milliseconds: 16);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          itemExtent: 100.0,
          controller: controller,
          physics: const BouncingScrollPhysics(),
          scrollDirection: Axis.horizontal,
          itemCount: 15,
          itemBuilder: (BuildContext context, int index) {
            return GestureDetector(
              onTap: () {
                tapped = true;
              },
              child: SizedBox(width: 100.0, child: Text('Item $index')),
            );
          },
        ),
      ),
    );

    // Tap on an item, it should register the tap
    await tester.tap(find.text('Item 3'));
    expect(tapped, isTrue);
    tapped = false;

    // Fling the list, it should start scrolling
    await tester.fling(find.byType(ListView), const Offset(-500.0, 0.0), 10000.0);

    for (var i = 0; i < 5; i++) {
      await tester.pump(frame);
    }

    // Ensure the scrollable is over-scrolled at the end
    expect(controller.offset, greaterThan(controller.position.maxScrollExtent));

    // Tap on an item, it should register the tap
    await tester.tap(find.text('Item 14'));
    expect(tapped, isTrue);
    tapped = false;

    await tester.pumpAndSettle();

    // Tap on an item, it should register the tap
    await tester.tap(find.text('Item 14'));
    expect(tapped, isTrue);
  });

  testWidgets('ListView does not clips if no overflow', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            height: 200.0,
            child: ListView(cacheExtent: 500.0, children: const <Widget>[SizedBox(height: 100.0)]),
          ),
        ),
      ),
    );

    expect(find.byType(Viewport), isNot(paints..clipRect()));
  });

  testWidgets('ListView (fixed extent) clips if overflow is smaller than cacheExtent', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/17426.

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            height: 200.0,
            child: ListView(
              itemExtent: 100.0,
              cacheExtent: 500.0,
              children: const <Widget>[
                SizedBox(height: 100.0),
                SizedBox(height: 100.0),
                SizedBox(height: 100.0),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.byType(Viewport), paints..clipRect());
  });

  testWidgets('ListView (fixed extent) does not clips if no overflow', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            height: 200.0,
            child: ListView(
              itemExtent: 100.0,
              cacheExtent: 500.0,
              children: const <Widget>[SizedBox(height: 100.0)],
            ),
          ),
        ),
      ),
    );

    expect(find.byType(Viewport), isNot(paints..clipRect()));
  });

  testWidgets('ListView.horizontal has implicit scrolling by default', (WidgetTester tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            height: 200.0,
            child: ListView(
              scrollDirection: Axis.horizontal,
              itemExtent: 100.0,
              children: const <Widget>[SizedBox(height: 100.0)],
            ),
          ),
        ),
      ),
    );
    expect(
      tester.getSemantics(find.byType(Scrollable)),
      matchesSemantics(
        children: <Matcher>[
          matchesSemantics(children: <Matcher>[matchesSemantics(hasImplicitScrolling: true)]),
        ],
      ),
    );
    handle.dispose();
  });

  testWidgets('Updates viewport dimensions when scroll direction changes', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/43380.
    final controller = ScrollController();
    addTearDown(controller.dispose);

    Widget buildListView({required Axis scrollDirection}) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            height: 200.0,
            width: 100.0,
            child: ListView(
              controller: controller,
              scrollDirection: scrollDirection,
              itemExtent: 50.0,
              children: const <Widget>[SizedBox(height: 50.0, width: 50.0)],
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildListView(scrollDirection: Axis.horizontal));
    expect(controller.position.viewportDimension, 100.0);

    await tester.pumpWidget(buildListView(scrollDirection: Axis.vertical));
    expect(controller.position.viewportDimension, 200.0);

    await tester.pumpWidget(buildListView(scrollDirection: Axis.horizontal));
    expect(controller.position.viewportDimension, 100.0);
  });

  testWidgets('ListView respects clipBehavior', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(children: <Widget>[Container(height: 2000.0)]),
      ),
    );

    // 1st, check that the render object has received the default clip behavior.
    final RenderViewport renderObject = tester.allRenderObjects.whereType<RenderViewport>().first;
    expect(renderObject.clipBehavior, equals(Clip.hardEdge));

    // 2nd, check that the painting context has received the default clip behavior.
    final context = TestClipPaintingContext();
    renderObject.paint(context, Offset.zero);
    expect(context.clipBehavior, equals(Clip.hardEdge));

    // 3rd, pump a new widget to check that the render object can update its clip behavior.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          clipBehavior: Clip.antiAlias,
          children: <Widget>[Container(height: 2000.0)],
        ),
      ),
    );
    expect(renderObject.clipBehavior, equals(Clip.antiAlias));

    // 4th, check that a non-default clip behavior can be sent to the painting context.
    renderObject.paint(context, Offset.zero);
    expect(context.clipBehavior, equals(Clip.antiAlias));
    context.dispose();
  });

  testWidgets('ListView.builder respects clipBehavior', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          itemCount: 10,
          itemBuilder: (BuildContext _, int _) => Container(height: 2000.0),
          clipBehavior: Clip.antiAlias,
        ),
      ),
    );
    final RenderViewport renderObject = tester.allRenderObjects.whereType<RenderViewport>().first;
    expect(renderObject.clipBehavior, equals(Clip.antiAlias));
  });

  testWidgets('ListView.custom respects clipBehavior', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.custom(
          childrenDelegate: SliverChildBuilderDelegate(
            (BuildContext context, int index) => Container(height: 2000.0),
            childCount: 1,
          ),
          clipBehavior: Clip.antiAlias,
        ),
      ),
    );
    final RenderViewport renderObject = tester.allRenderObjects.whereType<RenderViewport>().first;
    expect(renderObject.clipBehavior, equals(Clip.antiAlias));
  });

  testWidgets('ListView.separated respects clipBehavior', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.separated(
          itemCount: 10,
          itemBuilder: (BuildContext _, int _) => Container(height: 2000.0),
          separatorBuilder: (BuildContext _, int _) => const SizedBox(),
          clipBehavior: Clip.antiAlias,
        ),
      ),
    );
    final RenderViewport renderObject = tester.allRenderObjects.whereType<RenderViewport>().first;
    expect(renderObject.clipBehavior, equals(Clip.antiAlias));
  });

  // Regression test for https://github.com/flutter/flutter/pull/138912
  testWidgets('itemExtentBuilder should respect item count', (WidgetTester tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final numbers = <double>[10, 20, 30, 40, 50];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          controller: controller,
          itemCount: numbers.length,
          itemExtentBuilder: (int index, SliverLayoutDimensions dimensions) {
            return numbers[index];
          },
          itemBuilder: (BuildContext context, int index) {
            return SizedBox(height: numbers[index], child: Text('Item $index'));
          },
        ),
      ),
    );

    expect(find.text('Item 0'), findsOneWidget);
    expect(find.text('Item 4'), findsOneWidget);
    expect(find.text('Item 5'), findsNothing);
  });

  testWidgets('itemExtentBuilder memoizes terminal index when itemCount is null', (
    WidgetTester tester,
  ) async {
    final calledIndices = <int>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          itemExtentBuilder: (int index, SliverLayoutDimensions dimensions) {
            calledIndices.add(index);
            if (index >= 5) {
              return null;
            }
            return 50.0;
          },
          itemBuilder: (BuildContext context, int index) {
            if (index >= 5) {
              return null;
            }
            return SizedBox(height: 50.0, child: Text('Item $index'));
          },
        ),
      ),
    );

    expect(find.text('Item 0'), findsOneWidget);
    expect(find.text('Item 4'), findsOneWidget);
    expect(find.text('Item 5'), findsNothing);

    // Each evaluated index, including the terminal index 5, must be called at most once during layout.
    expect(calledIndices.toSet().length, calledIndices.length);
    expect(calledIndices.contains(5), isTrue);
  });

  testWidgets(
    'ListView.builder with shrinkWrap and itemExtentBuilder inside SingleChildScrollView',
    (WidgetTester tester) async {
      final heights = <double>[40.0, 50.0, 60.0, 70.0, 80.0];
      final calledIndices = <int>[];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SingleChildScrollView(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: heights.length,
              itemExtentBuilder: (int index, SliverLayoutDimensions dimensions) {
                calledIndices.add(index);
                return heights[index];
              },
              itemBuilder: (BuildContext context, int index) {
                return SizedBox(height: heights[index], child: Text('Item $index'));
              },
            ),
          ),
        ),
      );

      expect(find.text('Item 0'), findsOneWidget);
      expect(find.text('Item 4'), findsOneWidget);
      expect(find.text('Item 5'), findsNothing);
      expect(calledIndices, <int>[0, 1, 2, 3, 4]);
    },
  );

  // Regression test for https://github.com/flutter/flutter/pull/131393
  testWidgets('itemExtentBuilder test', (WidgetTester tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final buildLog = <int>[];
    late SliverLayoutDimensions sliverLayoutDimensions;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          controller: controller,
          itemExtentBuilder: (int index, SliverLayoutDimensions dimensions) {
            sliverLayoutDimensions = dimensions;
            return 100.0;
          },
          itemBuilder: (BuildContext context, int index) {
            buildLog.insert(0, index);
            return Text('Item $index');
          },
        ),
      ),
    );

    expect(find.text('Item 0'), findsOneWidget);
    expect(find.text('Item 5'), findsOneWidget);
    expect(find.text('Item 6'), findsNothing);
    expect(
      sliverLayoutDimensions,
      const SliverLayoutDimensions(
        scrollOffset: 0.0,
        precedingScrollExtent: 0.0,
        viewportMainAxisExtent: 600.0,
        crossAxisExtent: 800.0,
      ),
    );
    // viewport(600.0) + cache extent after(250.0)
    expect(buildLog.length, 11);
    expect(buildLog.min, 0);
    expect(buildLog.max, 10);

    buildLog.clear();

    // Scrolling drastically.
    controller.jumpTo(10000.0);
    await tester.pump();

    expect(find.text('Item 99'), findsNothing);
    expect(find.text('Item 100'), findsOneWidget);
    expect(find.text('Item 105'), findsOneWidget);
    expect(find.text('Item 106'), findsNothing);
    expect(
      sliverLayoutDimensions,
      const SliverLayoutDimensions(
        scrollOffset: 10000.0,
        precedingScrollExtent: 0.0,
        viewportMainAxisExtent: 600.0,
        crossAxisExtent: 800.0,
      ),
    );
    // Scrolling drastically only loading the visible and cached area items.
    // cache extent before(250.0) + viewport(600.0) + cache extent after(250.0)
    expect(buildLog.length, 16);
    expect(buildLog.min, 95);
    expect(buildLog.max, 110);

    buildLog.clear();
    controller.jumpTo(5000.0);
    await tester.pump();

    expect(find.text('Item 49'), findsNothing);
    expect(find.text('Item 50'), findsOneWidget);
    expect(find.text('Item 55'), findsOneWidget);
    expect(find.text('Item 56'), findsNothing);
    expect(
      sliverLayoutDimensions,
      const SliverLayoutDimensions(
        scrollOffset: 5000.0,
        precedingScrollExtent: 0.0,
        viewportMainAxisExtent: 600.0,
        crossAxisExtent: 800.0,
      ),
    );
    // cache extent before(250.0) + viewport(600.0) + cache extent after(250.0)
    expect(buildLog.length, 16);
    expect(buildLog.min, 45);
    expect(buildLog.max, 60);

    buildLog.clear();
    controller.jumpTo(4700.0);
    await tester.pump();

    expect(find.text('Item 46'), findsNothing);
    expect(find.text('Item 47'), findsOneWidget);
    expect(find.text('Item 52'), findsOneWidget);
    expect(find.text('Item 53'), findsNothing);
    expect(
      sliverLayoutDimensions,
      const SliverLayoutDimensions(
        scrollOffset: 4700.0,
        precedingScrollExtent: 0.0,
        viewportMainAxisExtent: 600.0,
        crossAxisExtent: 800.0,
      ),
    );
    // Only newly entered cached area items need to be loaded.
    expect(buildLog.length, 3);
    expect(buildLog.min, 42);
    expect(buildLog.max, 44);

    buildLog.clear();
    controller.jumpTo(5300.0);
    await tester.pump();

    expect(find.text('Item 52'), findsNothing);
    expect(find.text('Item 53'), findsOneWidget);
    expect(find.text('Item 58'), findsOneWidget);
    expect(find.text('Item 59'), findsNothing);
    expect(
      sliverLayoutDimensions,
      const SliverLayoutDimensions(
        scrollOffset: 5300.0,
        precedingScrollExtent: 0.0,
        viewportMainAxisExtent: 600.0,
        crossAxisExtent: 800.0,
      ),
    );
    // Only newly entered cached area items need to be loaded.
    expect(buildLog.length, 6);
    expect(buildLog.min, 58);
    expect(buildLog.max, 63);
  });

  testWidgets('itemExtent, prototypeItem and itemExtentBuilder conflicts test', (
    WidgetTester tester,
  ) async {
    await expectLater(
      () => tester.pumpWidget(
        ListView.builder(
          itemExtentBuilder: (int index, SliverLayoutDimensions dimensions) {
            return 100.0;
          },
          itemExtent: 100.0,
          itemBuilder: (BuildContext context, int index) {
            return Text('Item $index');
          },
        ),
      ),
      throwsAssertionError,
    );

    await expectLater(
      () => tester.pumpWidget(
        ListView.builder(
          itemExtentBuilder: (int index, SliverLayoutDimensions dimensions) {
            return 100.0;
          },
          prototypeItem: Container(),
          itemBuilder: (BuildContext context, int index) {
            return Text('Item $index');
          },
        ),
      ),
      throwsAssertionError,
    );

    await expectLater(
      () => tester.pumpWidget(
        ListView.builder(
          itemExtent: 100.0,
          prototypeItem: Container(),
          itemBuilder: (BuildContext context, int index) {
            return Text('Item $index');
          },
        ),
      ),
      throwsAssertionError,
    );
  });

  testWidgets('ListView does not crash at zero area', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox.shrink(child: ListView(children: const <Widget>[Placeholder()])),
        ),
      ),
    );
    expect(tester.getSize(find.byType(ListView)), Size.zero);
  });

  testWidgets(
    'ListView.separated itemExtentBuilder works with different extents for items and separators',
    (WidgetTester tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ListView.separated(
            controller: controller,
            itemCount: 10,
            itemExtentBuilder: (int index, SliverLayoutDimensions dimensions) {
              return index.isEven ? 100.0 : 10.0; // 100 for items, 10 for separators
            },
            itemBuilder: (BuildContext context, int index) {
              return SizedBox(height: 100.0, child: Text('Item $index'));
            },
            separatorBuilder: (BuildContext context, int index) {
              return SizedBox(height: 10.0, child: Text('Separator $index'));
            },
          ),
        ),
      );

      expect(find.text('Item 0'), findsOneWidget);
      expect(find.text('Separator 0'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(find.text('Item 6'), findsNothing);

      controller.jumpTo(200.0);
      await tester.pump();
      expect(find.text('Item 0'), findsNothing);
      expect(find.text('Item 1'), findsOneWidget);
    },
  );

  testWidgets('ListView with spacing positions children and computes maxScrollExtent', (
    WidgetTester tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          controller: controller,
          spacing: 20.0,
          children: List<Widget>.generate(
            10,
            (int i) => SizedBox(height: 100.0, child: Text('Item $i')),
          ),
        ),
      ),
    );

    expect(tester.getTopLeft(find.text('Item 0')).dy, 0.0);
    expect(tester.getTopLeft(find.text('Item 1')).dy, 120.0);
    expect(tester.getTopLeft(find.text('Item 2')).dy, 240.0);
    expect(tester.getTopLeft(find.text('Item 3')).dy, 360.0);
    expect(tester.getTopLeft(find.text('Item 4')).dy, 480.0);

    // Total extent: 10 * 100 + 9 * 20 = 1180.0.
    // Viewport height: 600.0.
    // Exact maxScrollExtent once the end is reached: 1180.0 - 600.0 = 580.0.
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(controller.offset, 580.0);
    expect(tester.getBottomLeft(find.text('Item 9')).dy, 600.0);
  });

  testWidgets('ListView.builder with spacing across all extent modes', (WidgetTester tester) async {
    // 1. Standard SliverList
    final controller1 = ScrollController();
    addTearDown(controller1.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          controller: controller1,
          spacing: 20.0,
          itemCount: 10,
          itemBuilder: (BuildContext context, int index) {
            return SizedBox(height: 100.0, child: Text('Item $index'));
          },
        ),
      ),
    );
    expect(tester.getTopLeft(find.text('Item 0')).dy, 0.0);
    expect(tester.getTopLeft(find.text('Item 1')).dy, 120.0);
    expect(tester.getTopLeft(find.text('Item 2')).dy, 240.0);

    // 2. Fixed itemExtent
    final controller2 = ScrollController();
    addTearDown(controller2.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          controller: controller2,
          spacing: 20.0,
          itemExtent: 100.0,
          itemCount: 10,
          itemBuilder: (BuildContext context, int index) => Text('Fixed $index'),
        ),
      ),
    );
    expect(tester.getTopLeft(find.text('Fixed 0')).dy, 0.0);
    expect(tester.getTopLeft(find.text('Fixed 1')).dy, 120.0);
    expect(controller2.position.maxScrollExtent, 580.0);

    // 3. itemExtentBuilder
    final controller3 = ScrollController();
    addTearDown(controller3.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          controller: controller3,
          spacing: 10.0,
          itemExtentBuilder: (int index, SliverLayoutDimensions dimensions) {
            return index.isEven ? 50.0 : 80.0;
          },
          itemCount: 6,
          itemBuilder: (BuildContext context, int index) => Text('Varied $index'),
        ),
      ),
    );
    // 0: 0..50, 1: 60..140, 2: 150..200, 3: 210..290
    expect(tester.getTopLeft(find.text('Varied 0')).dy, 0.0);
    expect(tester.getTopLeft(find.text('Varied 1')).dy, 60.0);
    expect(tester.getTopLeft(find.text('Varied 2')).dy, 150.0);
    expect(tester.getTopLeft(find.text('Varied 3')).dy, 210.0);

    // 4. prototypeItem
    final controller4 = ScrollController();
    addTearDown(controller4.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          controller: controller4,
          spacing: 20.0,
          prototypeItem: const SizedBox(height: 100.0),
          itemCount: 10,
          itemBuilder: (BuildContext context, int index) => Text('Proto $index'),
        ),
      ),
    );
    expect(tester.getTopLeft(find.text('Proto 0')).dy, 0.0);
    expect(tester.getTopLeft(find.text('Proto 1')).dy, 120.0);
    expect(controller4.position.maxScrollExtent, 580.0);
  });

  testWidgets('ListView horizontal with spacing and dynamic updates', (WidgetTester tester) async {
    var spacing = 15.0;
    late StateSetter stateSetter;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            stateSetter = setState;
            return ListView(
              scrollDirection: Axis.horizontal,
              spacing: spacing,
              children: const <Widget>[
                SizedBox(width: 100.0, child: Text('A')),
                SizedBox(width: 100.0, child: Text('B')),
                SizedBox(width: 100.0, child: Text('C')),
              ],
            );
          },
        ),
      ),
    );

    expect(tester.getTopLeft(find.text('A')).dx, 0.0);
    expect(tester.getTopLeft(find.text('B')).dx, 115.0);
    expect(tester.getTopLeft(find.text('C')).dx, 230.0);

    stateSetter(() {
      spacing = 30.0;
    });
    await tester.pump();

    expect(tester.getTopLeft(find.text('A')).dx, 0.0);
    expect(tester.getTopLeft(find.text('B')).dx, 130.0);
    expect(tester.getTopLeft(find.text('C')).dx, 260.0);
  });

  testWidgets('ListView with spacing and reverse: true', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          reverse: true,
          spacing: 20.0,
          children: const <Widget>[
            SizedBox(height: 100.0, child: Text('First')),
            SizedBox(height: 100.0, child: Text('Second')),
          ],
        ),
      ),
    );

    expect(tester.getBottomLeft(find.text('First')).dy, 600.0);
    expect(tester.getBottomLeft(find.text('Second')).dy, 480.0);
  });

  testWidgets('ListView with spacing and Scrollable.ensureVisible', (WidgetTester tester) async {
    final GlobalKey targetKey = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          spacing: 20.0,
          children: List<Widget>.generate(15, (int i) {
            return SizedBox(key: i == 6 ? targetKey : null, height: 100.0, child: Text('Item $i'));
          }),
        ),
      ),
    );

    // Item 6 is at offset 720..820, which is outside the 600px viewport
    // but within the 250px cacheExtent so it is built.
    expect(tester.getTopLeft(find.text('Item 6', skipOffstage: false)).dy, 720.0);
    await Scrollable.ensureVisible(targetKey.currentContext!);
    await tester.pumpAndSettle();

    expect(find.text('Item 6'), findsOneWidget);
    // Item 6 is brought into view at the top of the viewport (alignment 0.0).
    expect(tester.getTopLeft(find.text('Item 6')).dy, 0.0);
    expect(tester.getBottomLeft(find.text('Item 6')).dy, 100.0);
  });
}
