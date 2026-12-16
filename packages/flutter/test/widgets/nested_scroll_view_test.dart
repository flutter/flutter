// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show Drag, DragEndDetails, DragStartBehavior, DragStartDetails, DragUpdateDetails, Velocity;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';

import '../rendering/rendering_tester.dart' show TestClipPaintingContext;
import 'list_tile_tester.dart';

class _CustomPhysics extends ClampingScrollPhysics {
  const _CustomPhysics({super.parent});

  @override
  _CustomPhysics applyTo(ScrollPhysics? ancestor) {
    return _CustomPhysics(parent: buildParent(ancestor));
  }

  @override
  Simulation createBallisticSimulation(ScrollMetrics position, double dragVelocity) {
    return ScrollSpringSimulation(spring, 1000.0, 1000.0, 1000.0);
  }
}

Widget buildTest({
  ScrollController? controller,
  String title = 'TTTTTTTT',
  Key? key,
  bool expanded = true,
}) {
  return MaterialApp(
    home: Scaffold(
      drawerDragStartBehavior: DragStartBehavior.down,
      body: DefaultTabController(
        length: 4,
        child: NestedScrollView(
          key: key,
          dragStartBehavior: DragStartBehavior.down,
          controller: controller,
          headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
            return <Widget>[
              SliverAppBar(
                title: Text(title),
                pinned: true,
                expandedHeight: expanded ? 200.0 : 0.0,
                forceElevated: innerBoxIsScrolled,
                bottom: const TabBar(
                  tabs: <Tab>[
                    Tab(text: 'AA'),
                    Tab(text: 'BB'),
                    Tab(text: 'CC'),
                    Tab(text: 'DD'),
                  ],
                ),
              ),
            ];
          },
          body: TabBarView(
            children: <Widget>[
              ListView(
                children: const <Widget>[
                  SizedBox(height: 300.0, child: Text('aaa1')),
                  SizedBox(height: 200.0, child: Text('aaa2')),
                  SizedBox(height: 100.0, child: Text('aaa3')),
                  SizedBox(height: 50.0, child: Text('aaa4')),
                ],
              ),
              ListView(
                dragStartBehavior: DragStartBehavior.down,
                children: const <Widget>[SizedBox(height: 100.0, child: Text('bbb1'))],
              ),
              const Center(child: Text('ccc1')),
              ListView(
                dragStartBehavior: DragStartBehavior.down,
                children: const <Widget>[SizedBox(height: 10000.0, child: Text('ddd1'))],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('ScrollDirection test', (WidgetTester tester) async {
    // Regression test for https://github.com/flutter/flutter/issues/107101
    final receivedResult = <ScrollDirection>[];
    const expectedReverseResult = <ScrollDirection>[ScrollDirection.reverse, ScrollDirection.idle];
    const expectedForwardResult = <ScrollDirection>[ScrollDirection.forward, ScrollDirection.idle];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationListener<UserScrollNotification>(
            onNotification: (UserScrollNotification notification) {
              if (notification.depth != 1) {
                return true;
              }
              receivedResult.add(notification.direction);
              return true;
            },
            child: NestedScrollView(
              headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
                const SliverAppBar(expandedHeight: 250.0, pinned: true),
              ],
              body: ListView.builder(
                padding: const EdgeInsets.all(8),
                itemCount: 30,
                itemBuilder: (BuildContext context, int index) {
                  return SizedBox(height: 50, child: Center(child: Text('Item $index')));
                },
              ),
            ),
          ),
        ),
      ),
    );

    // Fling down to trigger ballistic activity
    await tester.fling(find.text('Item 3'), const Offset(0.0, -250.0), 10000.0);
    await tester.pumpAndSettle();

    expect(receivedResult, expectedReverseResult);

    receivedResult.clear();

    // Drag forward, without ballistic activity
    await tester.drag(find.text('Item 29'), const Offset(0.0, 20.0));
    await tester.pump();

    expect(receivedResult, expectedForwardResult);
  });

  testWidgets('NestedScrollView respects clipBehavior', (WidgetTester tester) async {
    Widget build(NestedScrollView nestedScrollView) {
      return Localizations(
        locale: const Locale('en', 'US'),
        delegates: const <LocalizationsDelegate<dynamic>>[
          DefaultMaterialLocalizations.delegate,
          DefaultWidgetsLocalizations.delegate,
        ],
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(data: const MediaQueryData(), child: nestedScrollView),
        ),
      );
    }

    await tester.pumpWidget(
      build(
        NestedScrollView(
          headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
            const SliverAppBar(),
          ],
          body: Container(height: 2000.0),
        ),
      ),
    );

    // 1st, check that the render object has received the default clip behavior.
    final RenderNestedScrollViewViewport renderObject = tester.allRenderObjects
        .whereType<RenderNestedScrollViewViewport>()
        .first;
    expect(renderObject.clipBehavior, equals(Clip.hardEdge));

    // 2nd, check that the painting context has received the default clip behavior.
    final context = TestClipPaintingContext();
    renderObject.paint(context, Offset.zero);
    expect(context.clipBehavior, equals(Clip.hardEdge));

    // 3rd, pump a new widget to check that the render object can update its clip behavior.
    await tester.pumpWidget(
      build(
        NestedScrollView(
          headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
            const SliverAppBar(),
          ],
          body: Container(height: 2000.0),
          clipBehavior: Clip.antiAlias,
        ),
      ),
    );
    expect(renderObject.clipBehavior, equals(Clip.antiAlias));

    // 4th, check that a non-default clip behavior can be sent to the painting context.
    renderObject.paint(context, Offset.zero);
    expect(context.clipBehavior, equals(Clip.antiAlias));
  });

  testWidgets('NestedScrollView always scrolls outer scrollable first', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/136199
    final Key innerKey = UniqueKey();
    final GlobalKey<NestedScrollViewState> outerKey = GlobalKey();

    final outerController = ScrollController();
    addTearDown(outerController.dispose);

    Widget build() {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Scaffold(
          body: NestedScrollView(
            key: outerKey,
            controller: outerController,
            physics: const BouncingScrollPhysics(),
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
              SliverToBoxAdapter(child: Container(color: Colors.green, height: 300)),
              SliverOverlapAbsorber(
                handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                sliver: SliverToBoxAdapter(child: Container(color: Colors.blue, height: 64)),
              ),
            ],
            body: SingleChildScrollView(
              key: innerKey,
              physics: const BouncingScrollPhysics(),
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <ui.Color>[Colors.black, Colors.blue],
                    stops: <double>[0, 1],
                  ),
                ),
                height: 800,
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build());

    final ScrollController outer = outerKey.currentState!.outerController;
    final ScrollController inner = outerKey.currentState!.innerController;

    // Assert the initial positions
    expect(outer.offset, 0.0);
    expect(inner.offset, 0.0);

    outerController.addListener(() {
      fail('Outer controller should not be scrolling'); // This should never be called
    });

    await tester.drag(
      find.byKey(innerKey),
      const Offset(0, 2000),
    ); // Over-scroll the inner Scrollable to the bottom

    // Using a precise value to make addition/subtraction possible later in the test
    // Which better conveys the intent of the test
    // The value is not equal to 2000 due to BouncingScrollPhysics of the inner Scrollable
    const endPosition = -1974.0862087158384;
    const nextFrame = Duration(microseconds: 16666);

    // Assert positions after over-scrolling
    expect(outer.offset, 0.0);
    expect(inner.offset, endPosition);

    await tester.fling(
      find.byKey(innerKey),
      const Offset(0, -600),
      2000,
    ); // Fling the inner Scrollable to the top

    // Assert positions after fling
    expect(outer.offset, 0.0);
    expect(inner.offset, endPosition + 600);

    await tester.pump(nextFrame);

    // Assert positions after pump
    expect(outer.offset, 0.0);
    expect(inner.offset, endPosition + 600);

    double currentOffset = inner.offset;
    var maxNumberOfSteps = 100;

    while (inner.offset < 0) {
      maxNumberOfSteps--;
      if (maxNumberOfSteps <= 0) {
        fail('Scrolling did not settle in an expected number of steps.');
      }
      await tester.pump(nextFrame);
      expect(inner.offset, greaterThanOrEqualTo(currentOffset));
      expect(outer.offset, 0.0);

      currentOffset = inner.offset;
    }

    // Assert positions returned to/stayed at 0.0
    expect(outer.offset, 0.0);
    expect(inner.offset, 0.0);

    await tester.pumpAndSettle();

    // Assert values settle at 0.0
    expect(outer.offset, 0.0);
    expect(inner.offset, 0.0);
  });

  testWidgets('NestedScrollView allows taps on children while over-scrolled to the top', (
    WidgetTester tester,
  ) async {
    final Key innerKey = UniqueKey();
    final GlobalKey<NestedScrollViewState> outerKey = GlobalKey();

    final outerController = ScrollController();
    addTearDown(outerController.dispose);

    const frame = Duration(milliseconds: 16);
    var tapped = false;

    Widget build() {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Scaffold(
          body: NestedScrollView(
            key: outerKey,
            controller: outerController,
            physics: const BouncingScrollPhysics(),
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
              SliverToBoxAdapter(child: Container(color: Colors.green, height: 300)),
              SliverOverlapAbsorber(
                handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                sliver: SliverToBoxAdapter(child: Container(color: Colors.blue, height: 64)),
              ),
            ],
            body: ListView.builder(
              key: innerKey,
              physics: const BouncingScrollPhysics(),
              itemCount: 15,
              itemBuilder: (BuildContext context, int index) {
                return TestListTile(
                  title: Text('Item $index'),
                  onTap: () {
                    tapped = true;
                  },
                );
              },
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build());

    final ScrollController outer = outerKey.currentState!.outerController;
    final ScrollController inner = outerKey.currentState!.innerController;

    // Assert the initial positions
    expect(outer.offset, 0.0);
    expect(inner.offset, 0.0);

    // Over-scroll the inner Scrollable to the top
    await tester.fling(find.byKey(innerKey), const Offset(0, 200), 2000);

    for (var i = 0; i < 5; i++) {
      await tester.pump(frame);
    }

    // Ensure the inner Scrollable is over-scrolled
    expect(inner.offset, lessThan(0.0));

    // Tap on the first item in the ListView
    await tester.tap(find.text('Item 0'));
    expect(tapped, isTrue);
    tapped = false;

    await tester.pump(frame);

    await tester.tap(find.text('Item 1'));
    expect(tapped, isTrue);
    tapped = false;

    await tester.pumpAndSettle();

    await tester.tap(find.text('Item 0'));
    expect(tapped, isTrue);
    tapped = false;
  });

  testWidgets('NestedScrollView absorbs touch to stop scrolling when not at the edge', (
    WidgetTester tester,
  ) async {
    final Key innerKey = UniqueKey();
    final GlobalKey<NestedScrollViewState> outerKey = GlobalKey();

    final outerController = ScrollController();
    addTearDown(outerController.dispose);

    const frame = Duration(milliseconds: 16);
    var tapped = false;

    Widget build() {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Scaffold(
          body: NestedScrollView(
            key: outerKey,
            controller: outerController,
            physics: const BouncingScrollPhysics(),
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
              SliverToBoxAdapter(child: Container(color: Colors.green, height: 300)),
              SliverOverlapAbsorber(
                handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                sliver: SliverToBoxAdapter(child: Container(color: Colors.blue, height: 64)),
              ),
            ],
            body: ListView.builder(
              key: innerKey,
              physics: const BouncingScrollPhysics(),
              itemExtent: 56,
              itemCount: 15,
              itemBuilder: (BuildContext context, int index) {
                return TestListTile(
                  title: Text('Item $index'),
                  onTap: () {
                    tapped = true;
                  },
                );
              },
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build());

    final ScrollController outer = outerKey.currentState!.outerController;
    final ScrollController inner = outerKey.currentState!.innerController;

    // Assert the initial positions
    expect(outer.offset, 0.0);
    expect(inner.offset, 0.0);

    // Fling to somewhere in the middle of the outer Scrollable
    await tester.fling(find.byKey(innerKey), const Offset(0, -200), 2000);

    for (var i = 0; i < 3; i++) {
      await tester.pump(frame);
    }

    // Ensure we are not at the edge
    expect(outer.offset, greaterThan(0.0));
    expect(outer.offset, lessThan(outer.position.maxScrollExtent));
    final double offset = outer.offset;

    // Tap on the first item in the ListView
    await tester.tap(find.text('Item 2'), warnIfMissed: false);
    expect(tapped, isFalse);

    await tester.pump(frame);

    // Ensure the outer Scrollable is not moving
    expect(offset, equals(outer.offset));

    await tester.tap(find.text('Item 2'));
    expect(tapped, isTrue);
    tapped = false;

    await tester.pumpAndSettle();

    await tester.tap(find.text('Item 2'));
    expect(tapped, isTrue);
    tapped = false;

    // Fling the scrollable further
    await tester.fling(find.byKey(innerKey), const Offset(0, -200), 2000);

    for (var i = 0; i < 3; i++) {
      await tester.pump(frame);
    }

    // Ensure the outer Scrollable is at edge
    expect(outer.offset, equals(outer.position.maxScrollExtent));
    // Ensure the inner Scrollable is not over-scrolled yet
    expect(inner.offset, lessThan(inner.position.maxScrollExtent));

    final double innerOffset = inner.offset;

    // Tap on an item near the end of the ListView
    await tester.tap(find.text('Item 10'), warnIfMissed: false);
    expect(tapped, isFalse);

    await tester.pump(frame);

    // Ensure the inner Scrollable is not moving
    expect(innerOffset, equals(inner.offset));

    // Tapping on an item should register the tap normally, as the scrollable is idle
    await tester.tap(find.text('Item 10'));
    expect(tapped, isTrue);
  });

  testWidgets('NestedScrollView when over-scrolled at the end allows touches on children', (
    WidgetTester tester,
  ) async {
    final Key innerKey = UniqueKey();
    final GlobalKey<NestedScrollViewState> outerKey = GlobalKey();

    final outerController = ScrollController();
    addTearDown(outerController.dispose);

    const frame = Duration(milliseconds: 16);
    var tapped = false;

    Widget build() {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Scaffold(
          body: NestedScrollView(
            key: outerKey,
            controller: outerController,
            physics: const BouncingScrollPhysics(),
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
              SliverToBoxAdapter(child: Container(color: Colors.green, height: 300)),
              SliverOverlapAbsorber(
                handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                sliver: SliverToBoxAdapter(child: Container(color: Colors.blue, height: 64)),
              ),
            ],
            body: ListView.builder(
              key: innerKey,
              physics: const BouncingScrollPhysics(),
              itemExtent: 56,
              itemCount: 15,
              itemBuilder: (BuildContext context, int index) {
                return TestListTile(
                  title: Text('Item $index'),
                  onTap: () {
                    tapped = true;
                  },
                );
              },
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build());

    final ScrollController outer = outerKey.currentState!.outerController;
    final ScrollController inner = outerKey.currentState!.innerController;

    // Assert the initial positions
    expect(outer.offset, 0.0);
    expect(inner.offset, 0.0);

    // Fling to somewhere in the middle of the outer Scrollable
    await tester.fling(find.byKey(innerKey), const Offset(0, -2000), 2000);

    for (var i = 0; i < 10; i++) {
      await tester.pump(frame);
    }

    // Ensure the outer Scrollable is at edge
    expect(outer.offset, equals(outer.position.maxScrollExtent));
    // Ensure the inner Scrollable is over-scrolled
    expect(inner.offset, greaterThan(inner.position.maxScrollExtent));

    // Tap on an item near the end of the ListView
    await tester.tap(find.text('Item 14'));
    expect(tapped, isTrue);
    tapped = false;

    double settleOffset = inner.offset;

    for (var i = 0; i < 5; i++) {
      await tester.pump(frame);
      await tester.pump(frame); // Pump a second frame to ensure the Scrollable has a chance to move

      await tester.tap(find.text('Item 14'));
      expect(tapped, isTrue);
      tapped = false;
      // Ensure the inner Scrollable is settling
      expect(settleOffset, greaterThan(inner.offset));
      settleOffset = inner.offset;
    }

    await tester.pumpAndSettle();

    await tester.tap(find.text('Item 14'));
    expect(tapped, isTrue);
  });

  testWidgets(
    'NestedScrollView overscroll and release and hold',
    (WidgetTester tester) async {
      await tester.pumpWidget(buildTest());
      expect(find.text('aaa2'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      final Offset point1 = tester.getCenter(find.text('aaa1'));
      if (debugDefaultTargetPlatformOverride == TargetPlatform.macOS) {
        await tester.dragFrom(point1, const Offset(0.0, 400.0));
      } else {
        await tester.dragFrom(point1, const Offset(0.0, 200.0));
      }
      await tester.pump();
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      await tester.flingFrom(point1, const Offset(0.0, -80.0), 50000.0);
      await tester.pump(const Duration(milliseconds: 20));
      final Offset point2 = tester.getCenter(find.text('aaa1'));
      expect(point2.dy, greaterThan(point1.dy));
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'NestedScrollView overscroll and release and hold',
    (WidgetTester tester) async {
      await tester.pumpWidget(buildTest());
      expect(find.text('aaa2'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      final Offset point = tester.getCenter(find.text('aaa1'));
      if (debugDefaultTargetPlatformOverride == TargetPlatform.macOS) {
        await tester.flingFrom(point, const Offset(0.0, 200.0), 15000.0);
      } else {
        await tester.flingFrom(point, const Offset(0.0, 200.0), 5000.0);
      }
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.text('aaa2'), findsNothing);
      final TestGesture gesture1 = await tester.startGesture(point);
      await tester.pump(const Duration(milliseconds: 5000));
      expect(find.text('aaa2'), findsNothing);
      await gesture1.moveBy(const Offset(0.0, 50.0));
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.text('aaa2'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1000));
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'NestedScrollView overscroll and release',
    (WidgetTester tester) async {
      await tester.pumpWidget(buildTest());
      expect(find.text('aaa2'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      final TestGesture gesture1 = await tester.startGesture(tester.getCenter(find.text('aaa1')));
      await gesture1.moveBy(const Offset(0.0, 200.0));
      await tester.pumpAndSettle();
      expect(find.text('aaa2'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await gesture1.up();
      await tester.pumpAndSettle();
      expect(find.text('aaa2'), findsOneWidget);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('NestedScrollView', (WidgetTester tester) async {
    await tester.pumpWidget(buildTest());
    expect(find.text('aaa2'), findsOneWidget);
    expect(find.text('aaa3'), findsNothing);
    expect(find.text('bbb1'), findsNothing);
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);

    await tester.drag(find.text('AA'), const Offset(0.0, -20.0));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 180.0);

    await tester.drag(find.text('AA'), const Offset(0.0, -20.0));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 160.0);

    await tester.drag(find.text('AA'), const Offset(0.0, -20.0));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 140.0);

    expect(find.text('aaa4'), findsNothing);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.fling(find.text('AA'), const Offset(0.0, -50.0), 10000.0);
    await tester.pumpAndSettle(const Duration(milliseconds: 250));
    expect(find.text('aaa4'), findsOneWidget);

    final double minHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
    expect(minHeight, lessThan(140.0));

    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('BB'));
    await tester.pumpAndSettle(const Duration(milliseconds: 250));
    expect(find.text('aaa4'), findsNothing);
    expect(find.text('bbb1'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('CC'));
    await tester.pumpAndSettle(const Duration(milliseconds: 250));
    expect(find.text('bbb1'), findsNothing);
    expect(find.text('ccc1'), findsOneWidget);
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, minHeight);

    await tester.pump(const Duration(milliseconds: 250));
    await tester.fling(find.text('AA'), const Offset(0.0, 50.0), 10000.0);
    await tester.pumpAndSettle(const Duration(milliseconds: 250));
    expect(find.text('ccc1'), findsOneWidget);
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
  });

  testWidgets('NestedScrollView with a ScrollController', (WidgetTester tester) async {
    final controller = ScrollController(initialScrollOffset: 50.0);
    addTearDown(controller.dispose);

    late double scrollOffset;
    controller.addListener(() {
      scrollOffset = controller.offset;
    });

    await tester.pumpWidget(buildTest(controller: controller));
    expect(controller.position.minScrollExtent, 0.0);
    expect(controller.position.pixels, 50.0);
    expect(controller.position.maxScrollExtent, 200.0);

    // The appbar's expandedHeight - initialScrollOffset = 150.
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 150.0);

    // Fully expand the appbar by scrolling (no animation) to 0.0.
    controller.jumpTo(0.0);
    await tester.pumpAndSettle();
    expect(scrollOffset, 0.0);
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);

    // Scroll back to 50.0 animating over 100ms.
    controller.animateTo(50.0, duration: const Duration(milliseconds: 100), curve: Curves.linear);
    await tester.pump();
    await tester.pump();
    expect(scrollOffset, 0.0);
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
    await tester.pump(const Duration(milliseconds: 50)); // 50ms - halfway to scroll offset = 50.0.
    expect(scrollOffset, 25.0);
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 175.0);
    await tester.pump(
      const Duration(milliseconds: 50),
    ); // 100ms - all the way to scroll offset = 50.0.
    expect(scrollOffset, 50.0);
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 150.0);

    // Scroll to the end, (we're not scrolling to the end of the list that contains aaa1,
    // just to the end of the outer scrollview). Verify that the first item in each tab
    // is still visible.
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(scrollOffset, 200.0);
    expect(find.text('aaa1'), findsOneWidget);

    await tester.tap(find.text('BB'));
    await tester.pumpAndSettle();
    expect(find.text('bbb1'), findsOneWidget);

    await tester.tap(find.text('CC'));
    await tester.pumpAndSettle();
    expect(find.text('ccc1'), findsOneWidget);

    await tester.tap(find.text('DD'));
    await tester.pumpAndSettle();
    expect(find.text('ddd1'), findsOneWidget);
  });

  testWidgets('Three NestedScrollViews with one ScrollController', (WidgetTester tester) async {
    final controller = TrackingScrollController();
    addTearDown(controller.dispose);
    expect(controller.mostRecentlyUpdatedPosition, isNull);
    expect(controller.initialScrollOffset, 0.0);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: PageView(
          children: <Widget>[
            buildTest(controller: controller, title: 'Page0'),
            buildTest(controller: controller, title: 'Page1'),
            buildTest(controller: controller, title: 'Page2'),
          ],
        ),
      ),
    );

    // Initially Page0 is visible and Page0's appbar is fully expanded (height = 200.0).
    expect(find.text('Page0'), findsOneWidget);
    expect(find.text('Page1'), findsNothing);
    expect(find.text('Page2'), findsNothing);
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);

    // A scroll collapses Page0's appbar to 150.0.
    controller.jumpTo(50.0);
    await tester.pumpAndSettle();
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 150.0);

    // Fling to Page1. Page1's appbar height is the same as the appbar for Page0.
    await tester.fling(find.text('Page0'), const Offset(-100.0, 0.0), 10000.0);
    await tester.pumpAndSettle();
    expect(find.text('Page0'), findsNothing);
    expect(find.text('Page1'), findsOneWidget);
    expect(find.text('Page2'), findsNothing);
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 150.0);

    // Expand Page1's appbar and then fling to Page2. Page2's appbar appears
    // fully expanded.
    controller.jumpTo(0.0);
    await tester.pumpAndSettle();
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
    await tester.fling(find.text('Page1'), const Offset(-100.0, 0.0), 10000.0);
    await tester.pumpAndSettle();
    expect(find.text('Page0'), findsNothing);
    expect(find.text('Page1'), findsNothing);
    expect(find.text('Page2'), findsOneWidget);
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
  });

  testWidgets('NestedScrollViews with custom physics', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: const Locale('en', 'US'),
          delegates: const <LocalizationsDelegate<dynamic>>[
            DefaultMaterialLocalizations.delegate,
            DefaultWidgetsLocalizations.delegate,
          ],
          child: MediaQuery(
            data: const MediaQueryData(),
            child: NestedScrollView(
              physics: const _CustomPhysics(),
              headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
                return <Widget>[const SliverAppBar(floating: true, title: Text('AA'))];
              },
              body: Container(),
            ),
          ),
        ),
      ),
    );
    expect(find.text('AA'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    final Offset point1 = tester.getCenter(find.text('AA'));
    await tester.dragFrom(point1, const Offset(0.0, 200.0));
    await tester.pump(const Duration(milliseconds: 20));
    final Offset point2 = tester.getCenter(find.text('AA', skipOffstage: false));
    expect(point1.dy, greaterThan(point2.dy));
  });

  testWidgets('NestedScrollViews respect NeverScrollableScrollPhysics', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/113753
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: const Locale('en', 'US'),
          delegates: const <LocalizationsDelegate<dynamic>>[
            DefaultMaterialLocalizations.delegate,
            DefaultWidgetsLocalizations.delegate,
          ],
          child: MediaQuery(
            data: const MediaQueryData(),
            child: NestedScrollView(
              physics: const NeverScrollableScrollPhysics(),
              headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
                return <Widget>[const SliverAppBar(floating: true, title: Text('AA'))];
              },
              body: Container(),
            ),
          ),
        ),
      ),
    );

    expect(find.text('AA'), findsOneWidget);
    final Offset point1 = tester.getCenter(find.text('AA'));

    await tester.dragFrom(point1, const Offset(0.0, -200.0));
    await tester.pump();

    final Offset point2 = tester.getCenter(find.text('AA', skipOffstage: false));
    expect(point1, point2);
  });

  testWidgets('NestedScrollView and internal scrolling', (WidgetTester tester) async {
    debugDisableShadows = false;
    const tabs = <String>['Hello', 'World'];
    var buildCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: false),
        home: Material(
          child:
              // THE FOLLOWING SECTION IS FROM THE NestedScrollView DOCUMENTATION
              // (EXCEPT FOR THE CHANGES TO THE buildCount COUNTER)
              DefaultTabController(
                length: tabs.length, // This is the number of tabs.
                child: NestedScrollView(
                  dragStartBehavior: DragStartBehavior.down,
                  headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
                    buildCount += 1; // THIS LINE IS NOT IN THE ORIGINAL -- ADDED FOR TEST
                    // These are the slivers that show up in the "outer" scroll view.
                    return <Widget>[
                      SliverOverlapAbsorber(
                        // This widget takes the overlapping behavior of the
                        // SliverAppBar, and redirects it to the SliverOverlapInjector
                        // below. If it is missing, then it is possible for the nested
                        // "inner" scroll view below to end up under the SliverAppBar
                        // even when the inner scroll view thinks it has not been
                        // scrolled. This is not necessary if the
                        // "headerSliverBuilder" only builds widgets that do not
                        // overlap the next sliver.
                        handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                        sliver: SliverAppBar(
                          title: const Text('Books'), // This is the title in the app bar.
                          pinned: true,
                          expandedHeight: 150.0,
                          // The "forceElevated" property causes the SliverAppBar to
                          // show a shadow. The "innerBoxIsScrolled" parameter is true
                          // when the inner scroll view is scrolled beyond its "zero"
                          // point, i.e. when it appears to be scrolled below the
                          // SliverAppBar. Without this, there are cases where the
                          // shadow would appear or not appear inappropriately,
                          // because the SliverAppBar is not actually aware of the
                          // precise position of the inner scroll views.
                          forceElevated: innerBoxIsScrolled,
                          bottom: TabBar(
                            // These are the widgets to put in each tab in the tab
                            // bar.
                            tabs: tabs.map<Widget>((String name) => Tab(text: name)).toList(),
                            dragStartBehavior: DragStartBehavior.down,
                          ),
                        ),
                      ),
                    ];
                  },
                  body: TabBarView(
                    dragStartBehavior: DragStartBehavior.down,
                    // These are the contents of the tab views, below the tabs.
                    children: tabs.map<Widget>((String name) {
                      return SafeArea(
                        top: false,
                        bottom: false,
                        child: Builder(
                          // This Builder is needed to provide a BuildContext that is
                          // "inside" the NestedScrollView, so that
                          // sliverOverlapAbsorberHandleFor() can find the
                          // NestedScrollView.
                          builder: (BuildContext context) {
                            return CustomScrollView(
                              // The "controller" and "primary" members should be left
                              // unset, so that the NestedScrollView can control this
                              // inner scroll view.
                              // If the "controller" property is set, then this scroll
                              // view will not be associated with the
                              // NestedScrollView. The PageStorageKey should be unique
                              // to this ScrollView; it allows the list to remember
                              // its scroll position when the tab view is not on the
                              // screen.
                              key: PageStorageKey<String>(name),
                              dragStartBehavior: DragStartBehavior.down,
                              slivers: <Widget>[
                                SliverOverlapInjector(
                                  // This is the flip side of the
                                  // SliverOverlapAbsorber above.
                                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                                ),
                                SliverPadding(
                                  padding: const EdgeInsets.all(8.0),
                                  // In this example, the inner scroll view has
                                  // fixed-height list items, hence the use of
                                  // SliverFixedExtentList. However, one could use any
                                  // sliver widget here, e.g. SliverList or
                                  // SliverGrid.
                                  sliver: SliverFixedExtentList.builder(
                                    // The items in this example are fixed to 48
                                    // pixels high. This matches the Material Design
                                    // spec for ListTile widgets.
                                    itemExtent: 48.0,
                                    // The itemCount of the
                                    // SliverFixedExtentList.builder specifies
                                    // how many children this inner list has. In
                                    // this example, each tab has a list of exactly
                                    // 30 items, but this is arbitrary.
                                    itemCount: 30,
                                    itemBuilder: (BuildContext context, int index) {
                                      // This builder is called for each child.
                                      // In this example, we just number each list
                                      // item.
                                      return TestListTile(title: Text('Item $index'));
                                    },
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
          // END
        ),
      ),
    );

    Object? dfsFindPhysicalLayer(RenderObject object) {
      expect(object, isNotNull);
      if (object is RenderPhysicalModel || object is RenderPhysicalShape) {
        return object;
      }
      final children = <RenderObject>[];
      object.visitChildren(children.add);
      for (final child in children) {
        final Object? result = dfsFindPhysicalLayer(child);
        if (result != null) {
          return result;
        }
      }
      return null;
    }

    final RenderObject nestedScrollViewLayer = find
        .byType(NestedScrollView)
        .evaluate()
        .first
        .renderObject!;
    void checkPhysicalLayer({required double elevation}) {
      final dynamic physicalModel = dfsFindPhysicalLayer(nestedScrollViewLayer);
      expect(physicalModel, isNotNull);
      // ignore: avoid_dynamic_calls
      expect(physicalModel.elevation, equals(elevation));
    }

    var expectedBuildCount = 0;
    expectedBuildCount += 1;
    expect(buildCount, expectedBuildCount);
    expect(find.text('Item 2'), findsOneWidget);
    expect(find.text('Item 18'), findsNothing);
    checkPhysicalLayer(elevation: 0);
    // scroll down
    final TestGesture gesture0 = await tester.startGesture(tester.getCenter(find.text('Item 2')));
    await gesture0.moveBy(
      const Offset(0.0, -120.0),
    ); // tiny bit more than the pinned app bar height (56px * 2)
    await tester.pump();
    expect(buildCount, expectedBuildCount);
    expect(find.text('Item 2'), findsOneWidget);
    expect(find.text('Item 18'), findsNothing);
    await gesture0.up();
    await tester.pump(const Duration(milliseconds: 1)); // start shadow animation
    expectedBuildCount += 1;
    expect(buildCount, expectedBuildCount);
    await tester.pump(const Duration(milliseconds: 1)); // during shadow animation
    expect(buildCount, expectedBuildCount);
    checkPhysicalLayer(elevation: 0.00018262863159179688);
    await tester.pump(const Duration(seconds: 1)); // end shadow animation
    expect(buildCount, expectedBuildCount);
    checkPhysicalLayer(elevation: 4);
    // scroll down
    final TestGesture gesture1 = await tester.startGesture(tester.getCenter(find.text('Item 2')));
    await gesture1.moveBy(const Offset(0.0, -800.0));
    await tester.pump();
    expect(buildCount, expectedBuildCount);
    checkPhysicalLayer(elevation: 4);
    expect(find.text('Item 2'), findsNothing);
    expect(find.text('Item 18'), findsOneWidget);
    await gesture1.up();
    await tester.pump(const Duration(seconds: 1));
    expect(buildCount, expectedBuildCount);
    checkPhysicalLayer(elevation: 4);
    // swipe left to bring in tap on the right
    final TestGesture gesture2 = await tester.startGesture(
      tester.getCenter(find.byType(NestedScrollView)),
    );
    await gesture2.moveBy(const Offset(-400.0, 0.0));
    await tester.pump();
    expect(buildCount, expectedBuildCount);
    expect(find.text('Item 18'), findsOneWidget);
    expect(find.text('Item 2'), findsOneWidget);
    expect(find.text('Item 0'), findsOneWidget);
    expect(
      tester
          .getTopLeft(find.ancestor(of: find.text('Item 0'), matching: find.byType(TestListTile)))
          .dy,
      tester.getBottomLeft(find.byType(AppBar)).dy + 8.0,
    );
    checkPhysicalLayer(elevation: 4);
    await gesture2.up();
    await tester.pump(); // start sideways scroll
    await tester.pump(
      const Duration(seconds: 1),
    ); // end sideways scroll, triggers shadow going away
    expect(buildCount, expectedBuildCount);
    await tester.pump(const Duration(seconds: 1)); // start shadow going away
    expectedBuildCount += 1;
    expect(buildCount, expectedBuildCount);
    await tester.pump(const Duration(seconds: 1)); // end shadow going away
    expect(buildCount, expectedBuildCount);
    expect(find.text('Item 18'), findsNothing);
    expect(find.text('Item 2'), findsOneWidget);
    checkPhysicalLayer(elevation: 0);
    await tester.pump(const Duration(seconds: 1)); // just checking we don't rebuild...
    expect(buildCount, expectedBuildCount);
    // peek left to see it's still in the right place
    final TestGesture gesture3 = await tester.startGesture(
      tester.getCenter(find.byType(NestedScrollView)),
    );
    await gesture3.moveBy(const Offset(400.0, 0.0));
    await tester.pump(); // bring the left page into view
    expect(buildCount, expectedBuildCount);
    await tester.pump(); // shadow comes back starting here
    expectedBuildCount += 1;
    expect(buildCount, expectedBuildCount);
    expect(find.text('Item 18'), findsOneWidget);
    expect(find.text('Item 2'), findsOneWidget);
    checkPhysicalLayer(elevation: 0);
    await tester.pump(const Duration(seconds: 1)); // shadow finishes coming back
    expect(buildCount, expectedBuildCount);
    checkPhysicalLayer(elevation: 4);
    await gesture3.moveBy(const Offset(-400.0, 0.0));
    await gesture3.up();
    await tester.pump(); // left tab view goes away
    expect(buildCount, expectedBuildCount);
    await tester.pump(); // shadow goes away starting here
    expectedBuildCount += 1;
    expect(buildCount, expectedBuildCount);
    checkPhysicalLayer(elevation: 4);
    await tester.pump(const Duration(seconds: 1)); // shadow finishes going away
    expect(buildCount, expectedBuildCount);
    checkPhysicalLayer(elevation: 0);
    // scroll back up
    final TestGesture gesture4 = await tester.startGesture(
      tester.getCenter(find.byType(NestedScrollView)),
    );
    await gesture4.moveBy(const Offset(0.0, 200.0)); // expands the appbar again
    await tester.pump();
    expect(buildCount, expectedBuildCount);
    expect(find.text('Item 2'), findsOneWidget);
    expect(find.text('Item 18'), findsNothing);
    checkPhysicalLayer(elevation: 0);
    await gesture4.up();
    await tester.pump(const Duration(seconds: 1));
    expect(buildCount, expectedBuildCount);
    checkPhysicalLayer(elevation: 0);
    // peek left to see it's now back at zero
    final TestGesture gesture5 = await tester.startGesture(
      tester.getCenter(find.byType(NestedScrollView)),
    );
    await gesture5.moveBy(const Offset(400.0, 0.0));
    await tester.pump(); // bring the left page into view
    await tester.pump(); // shadow would come back starting here, but there's no shadow to show
    expect(buildCount, expectedBuildCount);
    expect(find.text('Item 18'), findsNothing);
    expect(find.text('Item 2'), findsNWidgets(2));
    checkPhysicalLayer(elevation: 0);
    await tester.pump(const Duration(seconds: 1)); // shadow would be finished coming back
    checkPhysicalLayer(elevation: 0);
    await gesture5.up();
    await tester.pump(); // right tab view goes away
    await tester.pumpAndSettle();
    expect(buildCount, expectedBuildCount);
    checkPhysicalLayer(elevation: 0);
    debugDisableShadows = true;
  });

  testWidgets(
    'NestedScrollView and bouncing',
    (WidgetTester tester) async {
      // This verifies that overscroll bouncing works correctly on iOS. For
      // example, this checks that if you pull to overscroll, friction is applied;
      // it also makes sure that if you scroll back the other way, the scroll
      // positions of the inner and outer list don't have a discontinuity.
      const Key key1 = ValueKey<int>(1);
      const Key key2 = ValueKey<int>(2);
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: DefaultTabController(
              length: 1,
              child: NestedScrollView(
                dragStartBehavior: DragStartBehavior.down,
                headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
                  return <Widget>[
                    const SliverPersistentHeader(
                      delegate: TestHeader(key: key1, minExtent: 100.0, maxExtent: 100.0),
                    ),
                  ];
                },
                body: const SingleChildScrollView(
                  dragStartBehavior: DragStartBehavior.down,
                  child: SizedBox(height: 1000.0, child: Placeholder(key: key2)),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.getRect(find.byKey(key1)), const Rect.fromLTWH(0.0, 0.0, 800.0, 100.0));
      expect(tester.getRect(find.byKey(key2)), const Rect.fromLTWH(0.0, 100.0, 800.0, 1000.0));
      final TestGesture gesture = await tester.startGesture(const Offset(10.0, 10.0));
      await gesture.moveBy(const Offset(0.0, -10.0)); // scroll up
      await tester.pump();
      expect(tester.getRect(find.byKey(key1)), const Rect.fromLTWH(0.0, -10.0, 800.0, 100.0));
      expect(tester.getRect(find.byKey(key2)), const Rect.fromLTWH(0.0, 90.0, 800.0, 1000.0));
      await gesture.moveBy(const Offset(0.0, 10.0)); // scroll back to origin
      await tester.pump();
      expect(tester.getRect(find.byKey(key1)), const Rect.fromLTWH(0.0, 0.0, 800.0, 100.0));
      expect(tester.getRect(find.byKey(key2)), const Rect.fromLTWH(0.0, 100.0, 800.0, 1000.0));
      await gesture.moveBy(const Offset(0.0, 10.0)); // overscroll
      await gesture.moveBy(const Offset(0.0, 10.0)); // overscroll
      await gesture.moveBy(const Offset(0.0, 10.0)); // overscroll
      await tester.pump();
      expect(tester.getRect(find.byKey(key1)), const Rect.fromLTWH(0.0, 0.0, 800.0, 100.0));
      expect(tester.getRect(find.byKey(key2)).top, greaterThan(100.0));
      expect(tester.getRect(find.byKey(key2)).top, lessThan(130.0));
      await gesture.moveBy(const Offset(0.0, -1.0)); // scroll back a little
      await tester.pump();
      expect(tester.getRect(find.byKey(key1)), const Rect.fromLTWH(0.0, 0.0, 800.0, 100.0));
      expect(tester.getRect(find.byKey(key2)).top, greaterThan(100.0));
      expect(tester.getRect(find.byKey(key2)).top, lessThan(129.0));
      await gesture.moveBy(const Offset(0.0, -10.0)); // scroll back a lot
      await tester.pump();
      expect(tester.getRect(find.byKey(key1)), const Rect.fromLTWH(0.0, 0.0, 800.0, 100.0));
      await gesture.moveBy(const Offset(0.0, 20.0)); // overscroll again
      await tester.pump();
      expect(tester.getRect(find.byKey(key1)), const Rect.fromLTWH(0.0, 0.0, 800.0, 100.0));
      await gesture.up();
      debugDefaultTargetPlatformOverride = null;
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  group('NestedScrollViewState exposes inner and outer controllers', () {
    testWidgets('Scrolling by less than the outer extent does not scroll the inner body', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NestedScrollViewState> globalKey = GlobalKey();
      await tester.pumpWidget(buildTest(key: globalKey, expanded: false));

      double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      expect(appBarHeight, 104.0);
      final double scrollExtent = appBarHeight - 50.0;
      expect(globalKey.currentState!.outerController.offset, 0.0);
      expect(globalKey.currentState!.innerController.offset, 0.0);

      // The scroll gesture should occur in the inner body, so the whole
      // scroll view is scrolled.
      final TestGesture gesture = await tester.startGesture(Offset(0.0, appBarHeight + 1.0));
      await gesture.moveBy(Offset(0.0, -scrollExtent));
      await tester.pump();

      appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      // This is not an expanded AppBar.
      expect(appBarHeight, 104.0);
      // The outer scroll controller should show an offset of the applied
      // scrollExtent.
      expect(globalKey.currentState!.outerController.offset, 54.0);
      // the inner scroll controller should not have scrolled.
      expect(globalKey.currentState!.innerController.offset, 0.0);
    });

    testWidgets('Scrolling by exactly the outer extent does not scroll the inner body', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NestedScrollViewState> globalKey = GlobalKey();
      await tester.pumpWidget(buildTest(key: globalKey, expanded: false));

      double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      expect(appBarHeight, 104.0);
      final scrollExtent = appBarHeight;
      expect(globalKey.currentState!.outerController.offset, 0.0);
      expect(globalKey.currentState!.innerController.offset, 0.0);

      // The scroll gesture should occur in the inner body, so the whole
      // scroll view is scrolled.
      final TestGesture gesture = await tester.startGesture(Offset(0.0, appBarHeight + 1.0));
      await gesture.moveBy(Offset(0.0, -scrollExtent));
      await tester.pump();

      appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      // This is not an expanded AppBar.
      expect(appBarHeight, 104.0);
      // The outer scroll controller should show an offset of the applied
      // scrollExtent.
      expect(globalKey.currentState!.outerController.offset, 104.0);
      // the inner scroll controller should not have scrolled.
      expect(globalKey.currentState!.innerController.offset, 0.0);
    });

    testWidgets('Scrolling by greater than the outer extent scrolls the inner body', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NestedScrollViewState> globalKey = GlobalKey();
      await tester.pumpWidget(buildTest(key: globalKey, expanded: false));

      double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      expect(appBarHeight, 104.0);
      final double scrollExtent = appBarHeight + 50.0;
      expect(globalKey.currentState!.outerController.offset, 0.0);
      expect(globalKey.currentState!.innerController.offset, 0.0);

      // The scroll gesture should occur in the inner body, so the whole
      // scroll view is scrolled.
      final TestGesture gesture = await tester.startGesture(Offset(0.0, appBarHeight + 1.0));
      await gesture.moveBy(Offset(0.0, -scrollExtent));
      await tester.pump();

      appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      // This is not an expanded AppBar.
      expect(appBarHeight, 104.0);
      // The outer scroll controller should show an offset of the applied
      // scrollExtent.
      expect(globalKey.currentState!.outerController.offset, appBarHeight);
      // the inner scroll controller should have scrolled equivalent to the
      // difference between the applied scrollExtent and the outer extent.
      expect(globalKey.currentState!.innerController.offset, scrollExtent - appBarHeight);
    });

    testWidgets('Inertia-cancel event does not modify either position.', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NestedScrollViewState> globalKey = GlobalKey();
      await tester.pumpWidget(buildTest(key: globalKey, expanded: false));

      double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      expect(appBarHeight, 104.0);
      final double scrollExtent = appBarHeight + 50.0;
      expect(globalKey.currentState!.outerController.offset, 0.0);
      expect(globalKey.currentState!.innerController.offset, 0.0);

      // The scroll gesture should occur in the inner body, so the whole
      // scroll view is scrolled.
      final TestGesture gesture = await tester.startGesture(Offset(0.0, appBarHeight + 1.0));
      await gesture.moveBy(Offset(0.0, -scrollExtent));
      await tester.pump();

      appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      // This is not an expanded AppBar.
      expect(appBarHeight, 104.0);
      // The outer scroll controller should show an offset of the applied
      // scrollExtent.
      expect(globalKey.currentState!.outerController.offset, appBarHeight);
      // the inner scroll controller should have scrolled equivalent to the
      // difference between the applied scrollExtent and the outer extent.
      expect(globalKey.currentState!.innerController.offset, scrollExtent - appBarHeight);

      final testPointer = TestPointer(3, ui.PointerDeviceKind.trackpad);
      await tester.sendEventToBinding(
        testPointer.addPointer(location: Offset(0.0, appBarHeight + 1.0)),
      );
      await tester.sendEventToBinding(testPointer.scrollInertiaCancel());
      // ensure no change.
      expect(globalKey.currentState!.outerController.offset, appBarHeight);
      expect(globalKey.currentState!.innerController.offset, scrollExtent - appBarHeight);
    });

    testWidgets('scrolling by less than the expanded outer extent does not scroll the inner body', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NestedScrollViewState> globalKey = GlobalKey();
      await tester.pumpWidget(buildTest(key: globalKey));

      double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      expect(appBarHeight, 200.0);
      final double scrollExtent = appBarHeight - 50.0;
      expect(globalKey.currentState!.outerController.offset, 0.0);
      expect(globalKey.currentState!.innerController.offset, 0.0);

      // The scroll gesture should occur in the inner body, so the whole
      // scroll view is scrolled.
      final TestGesture gesture = await tester.startGesture(Offset(0.0, appBarHeight + 1.0));
      await gesture.moveBy(Offset(0.0, -scrollExtent));
      await tester.pump();

      appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      // This is an expanding AppBar.
      expect(appBarHeight, 104.0);
      // The outer scroll controller should show an offset of the applied
      // scrollExtent.
      expect(globalKey.currentState!.outerController.offset, 150.0);
      // the inner scroll controller should not have scrolled.
      expect(globalKey.currentState!.innerController.offset, 0.0);
    });

    testWidgets('scrolling by exactly the expanded outer extent does not scroll the inner body', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NestedScrollViewState> globalKey = GlobalKey();
      await tester.pumpWidget(buildTest(key: globalKey));

      double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      expect(appBarHeight, 200.0);
      final scrollExtent = appBarHeight;
      expect(globalKey.currentState!.outerController.offset, 0.0);
      expect(globalKey.currentState!.innerController.offset, 0.0);

      // The scroll gesture should occur in the inner body, so the whole
      // scroll view is scrolled.
      final TestGesture gesture = await tester.startGesture(Offset(0.0, appBarHeight + 1.0));
      await gesture.moveBy(Offset(0.0, -scrollExtent));
      await tester.pump();

      appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      // This is an expanding AppBar.
      expect(appBarHeight, 104.0);
      // The outer scroll controller should show an offset of the applied
      // scrollExtent.
      expect(globalKey.currentState!.outerController.offset, 200.0);
      // the inner scroll controller should not have scrolled.
      expect(globalKey.currentState!.innerController.offset, 0.0);
    });

    testWidgets('scrolling by greater than the expanded outer extent scrolls the inner body', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NestedScrollViewState> globalKey = GlobalKey();
      await tester.pumpWidget(buildTest(key: globalKey));

      double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      expect(appBarHeight, 200.0);
      final double scrollExtent = appBarHeight + 50.0;
      expect(globalKey.currentState!.outerController.offset, 0.0);
      expect(globalKey.currentState!.innerController.offset, 0.0);

      // The scroll gesture should occur in the inner body, so the whole
      // scroll view is scrolled.
      final TestGesture gesture = await tester.startGesture(Offset(0.0, appBarHeight + 1.0));
      await gesture.moveBy(Offset(0.0, -scrollExtent));
      await tester.pump();

      appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;
      // This is an expanding AppBar.
      expect(appBarHeight, 104.0);
      // The outer scroll controller should show an offset of the applied
      // scrollExtent.
      expect(globalKey.currentState!.outerController.offset, 200.0);
      // the inner scroll controller should have scrolled equivalent to the
      // difference between the applied scrollExtent and the outer extent.
      expect(globalKey.currentState!.innerController.offset, 50.0);
    });

    testWidgets(
      'NestedScrollViewState.outerController should correspond to NestedScrollView.controller',
      (WidgetTester tester) async {
        final GlobalKey<NestedScrollViewState> globalKey = GlobalKey();
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(buildTest(controller: scrollController, key: globalKey));

        // Scroll to compare offsets between controllers.
        final TestGesture gesture = await tester.startGesture(const Offset(0.0, 100.0));
        await gesture.moveBy(const Offset(0.0, -100.0));
        await tester.pump();

        expect(scrollController.offset, globalKey.currentState!.outerController.offset);
        expect(
          tester.widget<NestedScrollView>(find.byType(NestedScrollView)).controller!.offset,
          globalKey.currentState!.outerController.offset,
        );
      },
    );

    group('manipulating controllers when', () {
      testWidgets('outer: not scrolled, inner: not scrolled', (WidgetTester tester) async {
        final GlobalKey<NestedScrollViewState> globalKey1 = GlobalKey();
        await tester.pumpWidget(buildTest(key: globalKey1, expanded: false));
        expect(globalKey1.currentState!.outerController.position.pixels, 0.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 0.0);
        final double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;

        // Manipulating Inner
        globalKey1.currentState!.innerController.jumpTo(100.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 100.0);
        expect(globalKey1.currentState!.outerController.position.pixels, appBarHeight);
        globalKey1.currentState!.innerController.jumpTo(0.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey1.currentState!.outerController.position.pixels, appBarHeight);

        // Reset
        final GlobalKey<NestedScrollViewState> globalKey2 = GlobalKey();
        await tester.pumpWidget(buildTest(key: globalKey2, expanded: false));
        expect(globalKey2.currentState!.outerController.position.pixels, 0.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);

        // Manipulating Outer
        globalKey2.currentState!.outerController.jumpTo(100.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 100.0);
        globalKey2.currentState!.outerController.jumpTo(0.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 0.0);
      });

      testWidgets('outer: not scrolled, inner: scrolled', (WidgetTester tester) async {
        final GlobalKey<NestedScrollViewState> globalKey1 = GlobalKey();
        await tester.pumpWidget(buildTest(key: globalKey1, expanded: false));
        expect(globalKey1.currentState!.outerController.position.pixels, 0.0);
        globalKey1.currentState!.innerController.position.setPixels(10.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 10.0);
        final double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;

        // Manipulating Inner
        globalKey1.currentState!.innerController.jumpTo(100.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 100.0);
        expect(globalKey1.currentState!.outerController.position.pixels, appBarHeight);
        globalKey1.currentState!.innerController.jumpTo(0.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey1.currentState!.outerController.position.pixels, appBarHeight);

        // Reset
        final GlobalKey<NestedScrollViewState> globalKey2 = GlobalKey();
        await tester.pumpWidget(buildTest(key: globalKey2, expanded: false));
        expect(globalKey2.currentState!.outerController.position.pixels, 0.0);
        globalKey2.currentState!.innerController.position.setPixels(10.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 10.0);

        // Manipulating Outer
        globalKey2.currentState!.outerController.jumpTo(100.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 100.0);
        globalKey2.currentState!.outerController.jumpTo(0.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 0.0);
      });

      testWidgets('outer: scrolled, inner: not scrolled', (WidgetTester tester) async {
        final GlobalKey<NestedScrollViewState> globalKey1 = GlobalKey();
        await tester.pumpWidget(buildTest(key: globalKey1, expanded: false));
        expect(globalKey1.currentState!.innerController.position.pixels, 0.0);
        globalKey1.currentState!.outerController.position.setPixels(10.0);
        expect(globalKey1.currentState!.outerController.position.pixels, 10.0);
        final double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;

        // Manipulating Inner
        globalKey1.currentState!.innerController.jumpTo(100.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 100.0);
        expect(globalKey1.currentState!.outerController.position.pixels, appBarHeight);
        globalKey1.currentState!.innerController.jumpTo(0.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey1.currentState!.outerController.position.pixels, appBarHeight);

        // Reset
        final GlobalKey<NestedScrollViewState> globalKey2 = GlobalKey();
        await tester.pumpWidget(buildTest(key: globalKey2, expanded: false));
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);
        globalKey2.currentState!.outerController.position.setPixels(10.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 10.0);

        // Manipulating Outer
        globalKey2.currentState!.outerController.jumpTo(100.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 100.0);
        globalKey2.currentState!.outerController.jumpTo(0.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 0.0);
      });

      testWidgets('outer: scrolled, inner: scrolled', (WidgetTester tester) async {
        final GlobalKey<NestedScrollViewState> globalKey1 = GlobalKey();
        await tester.pumpWidget(buildTest(key: globalKey1, expanded: false));
        globalKey1.currentState!.innerController.position.setPixels(10.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 10.0);
        globalKey1.currentState!.outerController.position.setPixels(10.0);
        expect(globalKey1.currentState!.outerController.position.pixels, 10.0);
        final double appBarHeight = tester.renderObject<RenderBox>(find.byType(AppBar)).size.height;

        // Manipulating Inner
        globalKey1.currentState!.innerController.jumpTo(100.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 100.0);
        expect(globalKey1.currentState!.outerController.position.pixels, appBarHeight);
        globalKey1.currentState!.innerController.jumpTo(0.0);
        expect(globalKey1.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey1.currentState!.outerController.position.pixels, appBarHeight);

        // Reset
        final GlobalKey<NestedScrollViewState> globalKey2 = GlobalKey();
        await tester.pumpWidget(buildTest(key: globalKey2, expanded: false));
        globalKey2.currentState!.innerController.position.setPixels(10.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 10.0);
        globalKey2.currentState!.outerController.position.setPixels(10.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 10.0);

        // Manipulating Outer
        globalKey2.currentState!.outerController.jumpTo(100.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 100.0);
        globalKey2.currentState!.outerController.jumpTo(0.0);
        expect(globalKey2.currentState!.innerController.position.pixels, 0.0);
        expect(globalKey2.currentState!.outerController.position.pixels, 0.0);
      });
    });
  });

  // Regression test for https://github.com/flutter/flutter/issues/39963.
  testWidgets('NestedScrollView with SliverOverlapAbsorber in or out of the first screen', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const _TestLayoutExtentIsNegative(1));
    await tester.pumpWidget(const _TestLayoutExtentIsNegative(10));
  });

  group('NestedScrollView can float outer sliver with inner scroll view:', () {
    Widget buildFloatTest({
      GlobalKey? appBarKey,
      GlobalKey? nestedKey,
      ScrollController? controller,
      bool floating = false,
      bool pinned = false,
      bool snap = false,
      bool nestedFloat = false,
      bool expanded = false,
    }) {
      return MaterialApp(
        home: Scaffold(
          body: NestedScrollView(
            key: nestedKey,
            controller: controller,
            floatHeaderSlivers: nestedFloat,
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
              return <Widget>[
                SliverOverlapAbsorber(
                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                  sliver: SliverAppBar(
                    key: appBarKey,
                    title: const Text('Test Title'),
                    floating: floating,
                    pinned: pinned,
                    snap: snap,
                    expandedHeight: expanded ? 200.0 : 0.0,
                  ),
                ),
              ];
            },
            body: Builder(
              builder: (BuildContext context) {
                return CustomScrollView(
                  slivers: <Widget>[
                    SliverOverlapInjector(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                    ),
                    SliverFixedExtentList.builder(
                      itemExtent: 50.0,
                      itemCount: 30,
                      itemBuilder: (BuildContext context, int index) =>
                          TestListTile(title: Text('Item $index')),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }

    double verifyGeometry({
      required GlobalKey key,
      required double paintExtent,
      bool extentGreaterThan = false,
      bool extentLessThan = false,
      required bool visible,
    }) {
      final target = key.currentContext!.findRenderObject()! as RenderSliver;
      final SliverGeometry geometry = target.geometry!;
      expect(target.parent, isA<RenderSliverOverlapAbsorber>());
      expect(geometry.visible, visible);
      if (extentGreaterThan) {
        expect(geometry.paintExtent, greaterThan(paintExtent));
      } else if (extentLessThan) {
        expect(geometry.paintExtent, lessThan(paintExtent));
      } else {
        expect(geometry.paintExtent, paintExtent);
      }
      return geometry.paintExtent;
    }

    testWidgets('float', (WidgetTester tester) async {
      final GlobalKey appBarKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(floating: true, nestedFloat: true, appBarKey: appBarKey),
      );
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      // Scroll away the outer scroll view and some of the inner scroll view.
      // We will not scroll back the same amount to indicate that we are
      // floating in before reaching the top of the inner scrollable.
      final Offset point1 = tester.getCenter(find.text('Item 5'));
      await tester.dragFrom(point1, const Offset(0.0, -300.0));
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);

      // The outer scrollable should float back in, inner should not change
      await tester.dragFrom(point1, const Offset(0.0, 50.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 50.0, visible: true);

      // Float the rest of the way in.
      await tester.dragFrom(point1, const Offset(0.0, 150.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);
    });

    testWidgets('float expanded', (WidgetTester tester) async {
      final GlobalKey appBarKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(floating: true, nestedFloat: true, expanded: true, appBarKey: appBarKey),
      );
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);

      // Scroll away the outer scroll view and some of the inner scroll view.
      // We will not scroll back the same amount to indicate that we are
      // floating in before reaching the top of the inner scrollable.
      final Offset point1 = tester.getCenter(find.text('Item 5'));
      await tester.dragFrom(point1, const Offset(0.0, -300.0));
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);

      // The outer scrollable should float back in, inner should not change
      // On initial float in, the app bar is collapsed.
      await tester.dragFrom(point1, const Offset(0.0, 50.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 50.0, visible: true);

      // The inner scrollable should receive leftover delta after the outer has
      // been scrolled back in fully.
      await tester.dragFrom(point1, const Offset(0.0, 200.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);
    });

    testWidgets('float with pointer signal', (WidgetTester tester) async {
      final GlobalKey appBarKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(floating: true, nestedFloat: true, appBarKey: appBarKey),
      );

      final Offset scrollEventLocation = tester.getCenter(find.byType(NestedScrollView));
      final testPointer = TestPointer(1, ui.PointerDeviceKind.mouse);
      // Create a hover event so that |testPointer| has a location when generating the scroll.
      testPointer.hover(scrollEventLocation);

      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      // Scroll away the outer scroll view and some of the inner scroll view.
      // We will not scroll back the same amount to indicate that we are
      // floating in before reaching the top of the inner scrollable.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 300.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);

      // The outer scrollable should float back in, inner should not change
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -50.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 50.0, visible: true);

      // Float the rest of the way in.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -150.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);
    });

    testWidgets('snap with pointer signal', (WidgetTester tester) async {
      final GlobalKey appBarKey = GlobalKey();
      await tester.pumpWidget(buildFloatTest(floating: true, snap: true, appBarKey: appBarKey));

      final Offset scrollEventLocation = tester.getCenter(find.byType(NestedScrollView));
      final testPointer = TestPointer(1, ui.PointerDeviceKind.mouse);
      // Create a hover event so that |testPointer| has a location when generating the scroll.
      testPointer.hover(scrollEventLocation);

      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      // Scroll away the outer scroll view and some of the inner scroll view.
      // We will not scroll back the same amount to indicate that we are
      // snapping in before reaching the top of the inner scrollable.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 300.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);

      // The snap animation should be triggered to expand the app bar
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -30.0)));
      await tester.pumpAndSettle();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      // Scroll away a bit more to trigger the snap close animation.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 30.0)));
      await tester.pumpAndSettle();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);
    });

    testWidgets('float expanded with pointer signal', (WidgetTester tester) async {
      final GlobalKey appBarKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(floating: true, nestedFloat: true, expanded: true, appBarKey: appBarKey),
      );

      final Offset scrollEventLocation = tester.getCenter(find.byType(NestedScrollView));
      final testPointer = TestPointer(1, ui.PointerDeviceKind.mouse);
      // Create a hover event so that |testPointer| has a location when generating the scroll.
      testPointer.hover(scrollEventLocation);

      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);

      // Scroll away the outer scroll view and some of the inner scroll view.
      // We will not scroll back the same amount to indicate that we are
      // floating in before reaching the top of the inner scrollable.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 300.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);

      // The outer scrollable should float back in, inner should not change
      // On initial float in, the app bar is collapsed.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -50.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 50.0, visible: true);

      // The inner scrollable should receive leftover delta after the outer has
      // been scrolled back in fully.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -200.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);
    });

    testWidgets('only snap', (WidgetTester tester) async {
      final GlobalKey appBarKey = GlobalKey();
      final GlobalKey<NestedScrollViewState> nestedKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(floating: true, snap: true, appBarKey: appBarKey, nestedKey: nestedKey),
      );
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      // Scroll down the list, the app bar should scroll away and no longer be
      // visible.
      final Offset point1 = tester.getCenter(find.text('Item 5'));
      await tester.dragFrom(point1, const Offset(0.0, -300.0));
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);
      // The outer scroll view should be at its full extent, here the size of
      // the app bar.
      expect(nestedKey.currentState!.outerController.offset, 56.0);

      // Animate In

      // Drag the scrollable up and down. The app bar should not snap open, nor
      // should it float in.
      final TestGesture animateInGesture = await tester.startGesture(point1);
      await animateInGesture.moveBy(const Offset(0.0, 100.0)); // Should not float in
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);
      expect(nestedKey.currentState!.outerController.offset, 56.0);

      await animateInGesture.moveBy(const Offset(0.0, -50.0)); // No float out
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);
      expect(nestedKey.currentState!.outerController.offset, 56.0);

      // Trigger the snap open animation: drag down and release
      await animateInGesture.moveBy(const Offset(0.0, 10.0));
      await animateInGesture.up();

      // Now verify that the appbar is animating open
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      double lastExtent = verifyGeometry(
        key: appBarKey,
        paintExtent: 10.0, // >10.0 since 0.0 + 10.0
        extentGreaterThan: true,
        visible: true,
      );
      // The outer scroll offset should remain unchanged.
      expect(nestedKey.currentState!.outerController.offset, 56.0);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(
        key: appBarKey,
        paintExtent: lastExtent,
        extentGreaterThan: true,
        visible: true,
      );
      expect(nestedKey.currentState!.outerController.offset, 56.0);

      // The animation finishes when the appbar is full height.
      await tester.pumpAndSettle();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);
      expect(nestedKey.currentState!.outerController.offset, 56.0);

      // Animate Out

      // Trigger the snap close animation: drag up and release
      final TestGesture animateOutGesture = await tester.startGesture(point1);
      await animateOutGesture.moveBy(const Offset(0.0, -10.0));
      await animateOutGesture.up();

      // Now verify that the appbar is animating closed
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      lastExtent = verifyGeometry(
        key: appBarKey,
        paintExtent: 46.0, // <46.0 since 56.0 - 10.0
        extentLessThan: true,
        visible: true,
      );
      expect(nestedKey.currentState!.outerController.offset, 56.0);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: lastExtent, extentLessThan: true, visible: true);
      expect(nestedKey.currentState!.outerController.offset, 56.0);

      // The animation finishes when the appbar is no longer in view.
      await tester.pumpAndSettle();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);
      expect(nestedKey.currentState!.outerController.offset, 56.0);
    });

    testWidgets('only snap expanded', (WidgetTester tester) async {
      final GlobalKey appBarKey = GlobalKey();
      final GlobalKey<NestedScrollViewState> nestedKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(
          floating: true,
          snap: true,
          expanded: true,
          appBarKey: appBarKey,
          nestedKey: nestedKey,
        ),
      );
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);

      // Scroll down the list, the app bar should scroll away and no longer be
      // visible.
      final Offset point1 = tester.getCenter(find.text('Item 5'));
      await tester.dragFrom(point1, const Offset(0.0, -400.0));
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);
      // The outer scroll view should be at its full extent, here the size of
      // the app bar.
      expect(nestedKey.currentState!.outerController.offset, 200.0);

      // Animate In

      // Drag the scrollable up and down. The app bar should not snap open, nor
      // should it float in.
      final TestGesture animateInGesture = await tester.startGesture(point1);
      await animateInGesture.moveBy(const Offset(0.0, 100.0)); // Should not float in
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);
      expect(nestedKey.currentState!.outerController.offset, 200.0);

      await animateInGesture.moveBy(const Offset(0.0, -50.0)); // No float out
      await tester.pump();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);
      expect(nestedKey.currentState!.outerController.offset, 200.0);

      // Trigger the snap open animation: drag down and release
      await animateInGesture.moveBy(const Offset(0.0, 10.0));
      await animateInGesture.up();

      // Now verify that the appbar is animating open
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      double lastExtent = verifyGeometry(
        key: appBarKey,
        paintExtent: 10.0, // >10.0 since 0.0 + 10.0
        extentGreaterThan: true,
        visible: true,
      );
      // The outer scroll offset should remain unchanged.
      expect(nestedKey.currentState!.outerController.offset, 200.0);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(
        key: appBarKey,
        paintExtent: lastExtent,
        extentGreaterThan: true,
        visible: true,
      );
      expect(nestedKey.currentState!.outerController.offset, 200.0);

      // The animation finishes when the appbar is full height.
      await tester.pumpAndSettle();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);
      expect(nestedKey.currentState!.outerController.offset, 200.0);

      // Animate Out

      // Trigger the snap close animation: drag up and release
      final TestGesture animateOutGesture = await tester.startGesture(point1);
      await animateOutGesture.moveBy(const Offset(0.0, -10.0));
      await animateOutGesture.up();

      // Now verify that the appbar is animating closed
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      lastExtent = verifyGeometry(
        key: appBarKey,
        paintExtent: 190.0, // <190.0 since 200.0 - 10.0
        extentLessThan: true,
        visible: true,
      );
      expect(nestedKey.currentState!.outerController.offset, 200.0);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: lastExtent, extentLessThan: true, visible: true);
      expect(nestedKey.currentState!.outerController.offset, 200.0);

      // The animation finishes when the appbar is no longer in view.
      await tester.pumpAndSettle();
      expect(find.text('Test Title'), findsNothing);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      verifyGeometry(key: appBarKey, paintExtent: 0.0, visible: false);
      expect(nestedKey.currentState!.outerController.offset, 200.0);
    });

    testWidgets('float pinned', (WidgetTester tester) async {
      // This configuration should have the same behavior of a pinned app bar.
      // No floating should happen, and the app bar should persist.
      final GlobalKey appBarKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(floating: true, pinned: true, nestedFloat: true, appBarKey: appBarKey),
      );
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      // Scroll away the outer scroll view and some of the inner scroll view.
      final Offset point1 = tester.getCenter(find.text('Item 5'));
      await tester.dragFrom(point1, const Offset(0.0, -300.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      await tester.dragFrom(point1, const Offset(0.0, 50.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      await tester.dragFrom(point1, const Offset(0.0, 150.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);
    });

    testWidgets('float pinned expanded', (WidgetTester tester) async {
      // Only the expanded portion (flexible space) of the app bar should float
      // in and out.
      final GlobalKey appBarKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(
          floating: true,
          pinned: true,
          expanded: true,
          nestedFloat: true,
          appBarKey: appBarKey,
        ),
      );
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);

      // Scroll away the outer scroll view and some of the inner scroll view.
      // The expanded portion of the app bar should collapse.
      final Offset point1 = tester.getCenter(find.text('Item 5'));
      await tester.dragFrom(point1, const Offset(0.0, -300.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      // Scroll back some, the app bar should expand.
      await tester.dragFrom(point1, const Offset(0.0, 50.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(
        tester.renderObject<RenderBox>(find.byType(AppBar)).size.height,
        106.0, // 56.0 + 50.0
      );
      verifyGeometry(key: appBarKey, paintExtent: 106.0, visible: true);

      // Finish scrolling the rest of the way in.
      await tester.dragFrom(point1, const Offset(0.0, 150.0));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);
    });

    testWidgets('float pinned with pointer signal', (WidgetTester tester) async {
      // This configuration should have the same behavior of a pinned app bar.
      // No floating should happen, and the app bar should persist.
      final GlobalKey appBarKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(floating: true, pinned: true, nestedFloat: true, appBarKey: appBarKey),
      );

      final Offset scrollEventLocation = tester.getCenter(find.byType(NestedScrollView));
      final testPointer = TestPointer(1, ui.PointerDeviceKind.mouse);
      // Create a hover event so that |testPointer| has a location when generating the scroll.
      testPointer.hover(scrollEventLocation);

      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      // Scroll away the outer scroll view and some of the inner scroll view.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 300.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -50.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -150.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);
    });

    testWidgets('float pinned expanded with pointer signal', (WidgetTester tester) async {
      // Only the expanded portion (flexible space) of the app bar should float
      // in and out.
      final GlobalKey appBarKey = GlobalKey();
      await tester.pumpWidget(
        buildFloatTest(
          floating: true,
          pinned: true,
          expanded: true,
          nestedFloat: true,
          appBarKey: appBarKey,
        ),
      );

      final Offset scrollEventLocation = tester.getCenter(find.byType(NestedScrollView));
      final testPointer = TestPointer(1, ui.PointerDeviceKind.mouse);
      // Create a hover event so that |testPointer| has a location when generating the scroll.
      testPointer.hover(scrollEventLocation);

      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);

      // Scroll away the outer scroll view and some of the inner scroll view.
      // The expanded portion of the app bar should collapse.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 300.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 56.0);
      verifyGeometry(key: appBarKey, paintExtent: 56.0, visible: true);

      // Scroll back some, the app bar should expand.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -50.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 5'), findsOneWidget);
      expect(
        tester.renderObject<RenderBox>(find.byType(AppBar)).size.height,
        106.0, // 56.0 + 50.0
      );
      verifyGeometry(key: appBarKey, paintExtent: 106.0, visible: true);

      // Finish scrolling the rest of the way in.
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -150.0)));
      await tester.pump();
      expect(find.text('Test Title'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 5'), findsOneWidget);
      expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);
      verifyGeometry(key: appBarKey, paintExtent: 200.0, visible: true);
    });
  });

  group('Correctly handles 0 velocity inner ballistic scroll activity:', () {
    // Regression tests for https://github.com/flutter/flutter/issues/17096
    Widget buildBallisticTest(ScrollController controller) {
      return MaterialApp(
        theme: ThemeData(useMaterial3: false),
        home: Scaffold(
          body: NestedScrollView(
            controller: controller,
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
              return <Widget>[const SliverAppBar(pinned: true, expandedHeight: 200.0)];
            },
            body: ListView.builder(
              itemCount: 50,
              itemBuilder: (BuildContext context, int index) {
                return Padding(padding: const EdgeInsets.all(8.0), child: Text('Item $index'));
              },
            ),
          ),
        ),
      );
    }

    testWidgets('overscroll, hold for 0 velocity, and release', (WidgetTester tester) async {
      // Dragging into an overscroll and holding so that when released, the
      // ballistic scroll activity has a 0 velocity.
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(buildBallisticTest(controller));
      // Last item of the inner scroll view.
      expect(find.text('Item 49'), findsNothing);

      // Scroll to bottom
      await tester.fling(find.text('Item 3'), const Offset(0.0, -50.0), 10000.0);
      await tester.pumpAndSettle();

      // End of list
      expect(find.text('Item 49'), findsOneWidget);
      expect(tester.getCenter(find.text('Item 49')).dy, equals(585.0));

      // Overscroll, dragging like this will release with 0 velocity.
      await tester.drag(find.text('Item 49'), const Offset(0.0, -50.0));
      await tester.pump();
      // If handled correctly, the last item should still be visible and
      // progressing back down to the bottom edge, instead of jumping further
      // up the list and out of view.
      expect(find.text('Item 49'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('Item 49')).dy, equals(585.0));
      for (final ScrollableState scrollable in tester.stateList<ScrollableState>(
        find.byType(Scrollable),
      )) {
        expect(scrollable.position.outOfRange, isFalse);
        expect(scrollable.position.isScrollingNotifier.value, isFalse);
        expect(scrollable.position.activity!.velocity, 0.0);
      }
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}));

    testWidgets('overscroll, release, and tap', (WidgetTester tester) async {
      // Tapping while an inner ballistic scroll activity is in progress will
      // trigger a secondary ballistic scroll activity with a 0 velocity.
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(buildBallisticTest(controller));
      // Last item of the inner scroll view.
      expect(find.text('Item 49'), findsNothing);

      // Scroll to bottom
      await tester.fling(find.text('Item 3'), const Offset(0.0, -50.0), 10000.0);
      await tester.pumpAndSettle();

      // End of list
      expect(find.text('Item 49'), findsOneWidget);
      expect(tester.getCenter(find.text('Item 49')).dy, equals(585.0));

      // Fling again to trigger first ballistic activity.
      await tester.fling(find.text('Item 48'), const Offset(0.0, -50.0), 10000.0);
      await tester.pump();

      // Tap after releasing the overscroll to trigger secondary inner ballistic
      // scroll activity with 0 velocity.
      await tester.tap(find.text('Item 49'));
      await tester.pumpAndSettle();

      // If handled correctly, the ballistic scroll activity should finish
      // closing out the overscrolled area, with the last item visible at the
      // bottom.
      expect(find.text('Item 49'), findsOneWidget);
      expect(tester.getCenter(find.text('Item 49')).dy, equals(585.0));
      for (final ScrollableState scrollable in tester.stateList<ScrollableState>(
        find.byType(Scrollable),
      )) {
        expect(scrollable.position.outOfRange, isFalse);
        expect(scrollable.position.isScrollingNotifier.value, isFalse);
        expect(scrollable.position.activity!.velocity, 0.0);
      }
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}));
  });

  // Regression test for https://github.com/flutter/flutter/issues/63978
  testWidgets(
    'Inner _NestedScrollPosition.applyClampedDragUpdate correctly calculates range when in overscroll',
    (WidgetTester tester) async {
      final GlobalKey<NestedScrollViewState> nestedScrollView = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NestedScrollView(
              key: nestedScrollView,
              headerSliverBuilder: (BuildContext context, bool boxIsScrolled) {
                return <Widget>[const SliverAppBar(expandedHeight: 200, title: Text('Test'))];
              },
              body: ListView.builder(
                itemExtent: 100.0,
                itemBuilder: (BuildContext context, int index) => Container(
                  padding: const EdgeInsets.all(10.0),
                  child: Material(
                    color: index.isEven ? Colors.cyan : Colors.deepOrange,
                    child: Center(child: Text(index.toString())),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(nestedScrollView.currentState!.outerController.position.pixels, 0.0);
      expect(nestedScrollView.currentState!.innerController.position.pixels, 0.0);
      expect(nestedScrollView.currentState!.outerController.position.maxScrollExtent, 200.0);
      final Offset point = tester.getCenter(find.text('1'));
      // Drag slightly into overscroll in the inner position.
      final TestGesture gesture = await tester.startGesture(point);
      await gesture.moveBy(const Offset(0.0, 5.0));
      await tester.pump();
      expect(nestedScrollView.currentState!.outerController.position.pixels, 0.0);
      expect(nestedScrollView.currentState!.innerController.position.pixels, -5.0);
      // Move by a much larger delta than the amount of over scroll, in a very
      // short period of time.
      await gesture.moveBy(const Offset(0.0, -500.0));
      await tester.pump();
      // The overscrolled inner position should have closed, then passed the
      // correct remaining delta to the outer position, and finally any remainder
      // back to the inner position.
      expect(
        nestedScrollView.currentState!.outerController.position.pixels,
        nestedScrollView.currentState!.outerController.position.maxScrollExtent,
      );
      expect(nestedScrollView.currentState!.innerController.position.pixels, 295.0);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('Scroll pointer signal should not cause overscroll.', (WidgetTester tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildTest(controller: controller));

    final Offset scrollEventLocation = tester.getCenter(find.byType(NestedScrollView));
    final testPointer = TestPointer(1, ui.PointerDeviceKind.mouse);
    // Create a hover event so that |testPointer| has a location when generating the scroll.
    testPointer.hover(scrollEventLocation);

    await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 20.0)));
    expect(controller.offset, 20);

    await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -40.0)));
    expect(controller.offset, 0);

    await tester.tap(find.text('DD'));
    await tester.pumpAndSettle();

    await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 1000000.0)));
    expect(find.text('ddd1'), findsOneWidget);
  });

  testWidgets('NestedScrollView basic scroll with pointer signal', (WidgetTester tester) async {
    await tester.pumpWidget(buildTest());
    expect(find.text('aaa2'), findsOneWidget);
    expect(find.text('aaa3'), findsNothing);
    expect(find.text('bbb1'), findsNothing);
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 200.0);

    // Regression test for https://github.com/flutter/flutter/issues/55362
    final testPointer = TestPointer(1, ui.PointerDeviceKind.mouse);
    // The offset is the responsibility of innerPosition.
    testPointer.hover(const Offset(0, 201));

    await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 20.0)));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 180.0);

    testPointer.hover(const Offset(0, 179));
    await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 20.0)));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 160.0);

    await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 20.0)));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.renderObject<RenderBox>(find.byType(AppBar)).size.height, 140.0);
  });

  // Related to https://github.com/flutter/flutter/issues/64266
  testWidgets(
    'Holding scroll and Scroll pointer signal will update ScrollDirection.forward / ScrollDirection.reverse',
    (WidgetTester tester) async {
      ScrollDirection? lastUserScrollingDirection;

      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(buildTest(controller: controller));

      controller.addListener(() {
        if (controller.position.userScrollDirection != ScrollDirection.idle) {
          lastUserScrollingDirection = controller.position.userScrollDirection;
        }
      });

      await tester.drag(find.byType(NestedScrollView), const Offset(0.0, -20.0), touchSlopY: 0.0);

      expect(lastUserScrollingDirection, ScrollDirection.reverse);

      final Offset scrollEventLocation = tester.getCenter(find.byType(NestedScrollView));
      final testPointer = TestPointer(1, ui.PointerDeviceKind.mouse);
      // Create a hover event so that |testPointer| has a location when generating the scroll.
      testPointer.hover(scrollEventLocation);
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 20.0)));

      expect(lastUserScrollingDirection, ScrollDirection.reverse);

      await tester.drag(find.byType(NestedScrollView), const Offset(0.0, 20.0), touchSlopY: 0.0);

      expect(lastUserScrollingDirection, ScrollDirection.forward);

      await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, -20.0)));

      expect(lastUserScrollingDirection, ScrollDirection.forward);
    },
  );

  // Regression test for https://github.com/flutter/flutter/issues/72257
  testWidgets('NestedScrollView works well when rebuilding during scheduleWarmUpFrame', (
    WidgetTester tester,
  ) async {
    bool? isScrolled;
    final Widget myApp = MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return Focus(
              onFocusChange: (_) => setState(() {}),
              child: NestedScrollView(
                headerSliverBuilder: (BuildContext context, bool boxIsScrolled) {
                  isScrolled = boxIsScrolled;
                  return <Widget>[const SliverAppBar(expandedHeight: 200, title: Text('Test'))];
                },
                body: CustomScrollView(
                  slivers: <Widget>[
                    SliverList.builder(
                      itemCount: 10,
                      itemBuilder: (BuildContext context, int index) {
                        return const Text('');
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );

    await tester.pumpWidget(myApp, duration: Duration.zero, phase: EnginePhase.build);
    expect(isScrolled, false);
    expect(tester.takeException(), isNull);
  });

  // Regression test of https://github.com/flutter/flutter/issues/74372
  testWidgets('ScrollPosition can be accessed during `_updatePosition()`', (
    WidgetTester tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late ScrollPosition position;

    Widget buildFrame({ScrollPhysics? physics}) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: const Locale('en', 'US'),
          delegates: const <LocalizationsDelegate<dynamic>>[
            DefaultMaterialLocalizations.delegate,
            DefaultWidgetsLocalizations.delegate,
          ],
          child: MediaQuery(
            data: const MediaQueryData(),
            child: NestedScrollView(
              controller: controller,
              physics: physics,
              headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
                return <Widget>[
                  Builder(
                    builder: (BuildContext context) {
                      position = controller.position;
                      return const SliverAppBar(floating: true, title: Text('AA'));
                    },
                  ),
                ];
              },
              body: Container(),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildFrame());
    expect(position.pixels, 0.0);

    //Trigger `_updatePosition()`.
    await tester.pumpWidget(buildFrame(physics: const _CustomPhysics()));
    expect(position.pixels, 0.0);
  });

  testWidgets("NestedScrollView doesn't crash due to precision error", (WidgetTester tester) async {
    // Regression test for https://github.com/flutter/flutter/issues/63825

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NestedScrollView(
            floatHeaderSlivers: true,
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
              const SliverAppBar(expandedHeight: 250.0),
            ],
            body: CustomScrollView(
              physics: const BouncingScrollPhysics(),
              slivers: <Widget>[
                SliverPadding(
                  padding: const EdgeInsets.all(8.0),
                  sliver: SliverFixedExtentList.builder(
                    itemExtent: 48.0,
                    itemCount: 30,
                    itemBuilder: (BuildContext context, int index) {
                      return TestListTile(title: Text('Item $index'));
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // Scroll to bottom
    await tester.fling(find.text('Item 3'), const Offset(0.0, -250.0), 10000.0);
    await tester.pumpAndSettle();

    // Fling down for AppBar to show
    await tester.drag(find.text('Item 29'), const Offset(0.0, 250 - 133.7981622869321));

    // Fling up to trigger ballistic activity
    await tester.fling(find.text('Item 25'), const Offset(0.0, -50.0), 4000.0);
    await tester.pumpAndSettle();
  });

  testWidgets('NestedScrollViewCoordinator.pointerScroll dispatches correct scroll notifications', (
    WidgetTester tester,
  ) async {
    var scrollEnded = 0;
    var scrollStarted = 0;
    var isScrolled = false;

    await tester.pumpWidget(
      MaterialApp(
        home: NotificationListener<ScrollNotification>(
          onNotification: (ScrollNotification notification) {
            if (notification is ScrollStartNotification) {
              scrollStarted += 1;
            } else if (notification is ScrollEndNotification) {
              scrollEnded += 1;
            }
            return false;
          },
          child: Scaffold(
            body: NestedScrollView(
              headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
                isScrolled = innerBoxIsScrolled;
                return <Widget>[const SliverAppBar(expandedHeight: 250.0)];
              },
              body: CustomScrollView(
                physics: const BouncingScrollPhysics(),
                slivers: <Widget>[
                  SliverPadding(
                    padding: const EdgeInsets.all(8.0),
                    sliver: SliverFixedExtentList.builder(
                      itemExtent: 48.0,
                      itemCount: 30,
                      itemBuilder: (BuildContext context, int index) {
                        return TestListTile(title: Text('Item $index'));
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final Offset scrollEventLocation = tester.getCenter(find.byType(NestedScrollView));
    final testPointer = TestPointer(1, ui.PointerDeviceKind.mouse);
    // Create a hover event so that |testPointer| has a location when generating the scroll.
    testPointer.hover(scrollEventLocation);
    await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 300.0)));
    await tester.pumpAndSettle();

    expect(isScrolled, isTrue);
    // There should have been a notification for each nested position (2).
    expect(scrollStarted, 2);
    expect(scrollEnded, 2);
  });

  testWidgets('SliverAppBar.medium collapses in NestedScrollView', (WidgetTester tester) async {
    final GlobalKey<NestedScrollViewState> nestedScrollView = GlobalKey();
    const double collapsedAppBarHeight = 64;
    const double expandedAppBarHeight = 112;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NestedScrollView(
            key: nestedScrollView,
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
              return <Widget>[
                SliverOverlapAbsorber(
                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                  sliver: const SliverAppBar.medium(title: Text('AppBar Title')),
                ),
              ];
            },
            body: Builder(
              builder: (BuildContext context) {
                return CustomScrollView(
                  slivers: <Widget>[
                    SliverOverlapInjector(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                    ),
                    SliverFixedExtentList.builder(
                      itemExtent: 50.0,
                      itemCount: 30,
                      itemBuilder: (BuildContext context, int index) =>
                          TestListTile(title: Text('Item $index')),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    // There are two widgets for the title.
    final Finder expandedTitle = find.text('AppBar Title').first;
    final Finder expandedTitleClip = find
        .ancestor(of: expandedTitle, matching: find.byType(ClipRect))
        .first;

    // Default, fully expanded app bar.
    expect(nestedScrollView.currentState?.outerController.offset, 0);
    expect(nestedScrollView.currentState?.innerController.offset, 0);
    expect(find.byType(SliverAppBar), findsOneWidget);
    expect(appBarHeight(tester), expandedAppBarHeight);
    expect(tester.getSize(expandedTitleClip).height, expandedAppBarHeight - collapsedAppBarHeight);

    // Scroll the expanded app bar partially out of view.
    final Offset point1 = tester.getCenter(find.text('Item 5'));
    await tester.dragFrom(point1, const Offset(0.0, -45.0));
    await tester.pump();
    expect(nestedScrollView.currentState?.outerController.offset, 45.0);
    expect(nestedScrollView.currentState?.innerController.offset, 0.0);
    expect(find.byType(SliverAppBar), findsOneWidget);
    expect(appBarHeight(tester), expandedAppBarHeight - 45);
    expect(
      tester.getSize(expandedTitleClip).height,
      expandedAppBarHeight - collapsedAppBarHeight - 45,
    );

    // Scroll so that it is completely collapsed.
    await tester.dragFrom(point1, const Offset(0.0, -555.0));
    await tester.pump();
    expect(nestedScrollView.currentState?.outerController.offset, 48.0);
    expect(nestedScrollView.currentState?.innerController.offset, 552.0);
    expect(find.byType(SliverAppBar), findsOneWidget);
    expect(appBarHeight(tester), collapsedAppBarHeight);
    expect(tester.getSize(expandedTitleClip).height, 0);

    // Scroll back to fully expanded.
    await tester.dragFrom(point1, const Offset(0.0, 600.0));
    await tester.pump();
    expect(nestedScrollView.currentState?.outerController.offset, 0);
    expect(nestedScrollView.currentState?.innerController.offset, 0);
    expect(find.byType(SliverAppBar), findsOneWidget);
    expect(appBarHeight(tester), expandedAppBarHeight);
    expect(tester.getSize(expandedTitleClip).height, expandedAppBarHeight - collapsedAppBarHeight);
  });

  testWidgets('SliverAppBar.large collapses in NestedScrollView', (WidgetTester tester) async {
    final GlobalKey<NestedScrollViewState> nestedScrollView = GlobalKey();
    const double collapsedAppBarHeight = 64;
    const double expandedAppBarHeight = 152;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NestedScrollView(
            key: nestedScrollView,
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
              return <Widget>[
                SliverOverlapAbsorber(
                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                  sliver: SliverAppBar.large(
                    title: const Text('AppBar Title'),
                    forceElevated: innerBoxIsScrolled,
                  ),
                ),
              ];
            },
            body: Builder(
              builder: (BuildContext context) {
                return CustomScrollView(
                  slivers: <Widget>[
                    SliverOverlapInjector(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                    ),
                    SliverFixedExtentList.builder(
                      itemExtent: 50.0,
                      itemCount: 30,
                      itemBuilder: (BuildContext context, int index) =>
                          TestListTile(title: Text('Item $index')),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    // There are two widgets for the title.
    final Finder expandedTitle = find.text('AppBar Title').first;
    final Finder expandedTitleClip = find
        .ancestor(of: expandedTitle, matching: find.byType(ClipRect))
        .first;

    // Default, fully expanded app bar.
    expect(nestedScrollView.currentState?.outerController.offset, 0);
    expect(nestedScrollView.currentState?.innerController.offset, 0);
    expect(find.byType(SliverAppBar), findsOneWidget);
    expect(appBarHeight(tester), expandedAppBarHeight);
    expect(tester.getSize(expandedTitleClip).height, expandedAppBarHeight - collapsedAppBarHeight);

    // Scroll the expanded app bar partially out of view.
    final Offset point1 = tester.getCenter(find.text('Item 5'));
    await tester.dragFrom(point1, const Offset(0.0, -45.0));
    await tester.pump();
    expect(nestedScrollView.currentState?.outerController.offset, 45.0);
    expect(nestedScrollView.currentState?.innerController.offset, 0);
    expect(find.byType(SliverAppBar), findsOneWidget);
    expect(appBarHeight(tester), expandedAppBarHeight - 45);
    expect(
      tester.getSize(expandedTitleClip).height,
      expandedAppBarHeight - collapsedAppBarHeight - 45,
    );

    // Scroll so that it is completely collapsed.
    await tester.dragFrom(point1, const Offset(0.0, -555.0));
    await tester.pump();
    expect(nestedScrollView.currentState?.outerController.offset, 88.0);
    expect(nestedScrollView.currentState?.innerController.offset, 512.0);
    expect(find.byType(SliverAppBar), findsOneWidget);
    expect(appBarHeight(tester), collapsedAppBarHeight);
    expect(tester.getSize(expandedTitleClip).height, 0);

    // Scroll back to fully expanded.
    await tester.dragFrom(point1, const Offset(0.0, 600.0));
    await tester.pump();
    expect(nestedScrollView.currentState?.outerController.offset, 0);
    expect(nestedScrollView.currentState?.innerController.offset, 0);
    expect(find.byType(SliverAppBar), findsOneWidget);
    expect(appBarHeight(tester), expandedAppBarHeight);
    expect(tester.getSize(expandedTitleClip).height, expandedAppBarHeight - collapsedAppBarHeight);
  });

  testWidgets('NestedScrollView does not crash when inner scrollable changes while scrolling', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/126454.
    Widget buildApp({required bool nested}) {
      final Widget innerScrollable = ListView(children: const <Widget>[SizedBox(height: 1000)]);
      return MaterialApp(
        home: Scaffold(
          body: NestedScrollView(
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
              return <Widget>[
                SliverAppBar(
                  title: const Text('Books'),
                  pinned: true,
                  expandedHeight: 150.0,
                  forceElevated: innerBoxIsScrolled,
                ),
              ];
            },
            body: nested ? Container(child: innerScrollable) : innerScrollable,
          ),
        ),
      );
    }

    await tester.pumpWidget(buildApp(nested: false));

    // Start a scroll.
    final TestGesture scrollDrag = await tester.startGesture(
      tester.getCenter(find.byType(ListView)),
    );
    await tester.pump();
    await scrollDrag.moveBy(const Offset(0, 50));
    await tester.pump();

    // Restructuring inner scrollable while scroll is in progress shouldn't crash.
    await tester.pumpWidget(buildApp(nested: true));
  });

  testWidgets('NestedScrollView does not crash when a header sliver shrinks mid-fling', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/191112.
    //
    // A header sliver whose extent reacts to the scroll direction (e.g. a
    // SliverAppBar's expandedHeight collapsing on scroll down, reproduced
    // here with a plain SliverPersistentHeader to keep this widgets-layer
    // test free of material.dart) can shrink or grow while a fling is in
    // flight. That leaves the outer position transiently outside
    // [minScrollExtent, maxScrollExtent] until the next layout catches up,
    // which used to trip an assertion in `_NestedScrollCoordinator._getMetrics`.
    final scrolledDown = ValueNotifier<bool>(false);
    addTearDown(scrolledDown.dispose);
    final key = GlobalKey<NestedScrollViewState>();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: NotificationListener<UserScrollNotification>(
          onNotification: (UserScrollNotification notification) {
            switch (notification.direction) {
              case ScrollDirection.forward:
                scrolledDown.value = false;
              case ScrollDirection.reverse:
                scrolledDown.value = true;
              case ScrollDirection.idle:
                break;
            }
            return false;
          },
          child: NestedScrollView(
            key: key,
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
              return <Widget>[
                SliverOverlapAbsorber(
                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                  sliver: ValueListenableBuilder<bool>(
                    valueListenable: scrolledDown,
                    builder: (BuildContext context, bool down, Widget? child) {
                      return SliverPersistentHeader(
                        pinned: true,
                        delegate: _ShrinkingHeaderDelegate(down ? 80.0 : 340.0),
                      );
                    },
                  ),
                ),
              ];
            },
            body: Builder(
              builder: (BuildContext context) {
                return CustomScrollView(
                  physics: const ClampingScrollPhysics(),
                  slivers: <Widget>[
                    SliverOverlapInjector(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                    ),
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (BuildContext context, int i) => TestListTile(title: Text('Item $i')),
                        childCount: 40,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    final Finder scrollable = find.byType(NestedScrollView);

    void expectOuterPositionInRange() {
      final ScrollPosition outer = key.currentState!.outerController.position;
      expect(
        outer.pixels,
        inInclusiveRange(outer.minScrollExtent, outer.maxScrollExtent),
        reason:
            'outer position should settle back within range, not stay stuck '
            'at a stale value from before the header sliver resized',
      );
    }

    // Fling down hard: the header collapses (340 -> 80) while the fling is
    // still carrying the outer position computed from the old, larger extent.
    await tester.fling(scrollable, const Offset(0, -400), 3000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    expectOuterPositionInRange();

    // Fling back up: the header re-expands (80 -> 340) under the same conditions.
    await tester.fling(scrollable, const Offset(0, 400), 3000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    expectOuterPositionInRange();
  });

  testWidgets('SliverOverlapInjector asserts when there is no SliverOverlapAbsorber', (
    WidgetTester tester,
  ) async {
    Widget buildApp() {
      return MaterialApp(
        home: Scaffold(
          body: NestedScrollView(
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
              return <Widget>[const SliverAppBar()];
            },
            body: Builder(
              builder: (BuildContext context) {
                return CustomScrollView(
                  slivers: <Widget>[
                    SliverOverlapInjector(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }

    final exceptions = <Object>[];
    final FlutterExceptionHandler? oldHandler = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      exceptions.add(details.exception);
    };
    await tester.pumpWidget(buildApp());
    FlutterError.onError = oldHandler;
    expect(exceptions.length, 4);
    expect(exceptions[0], isAssertionError);
    expect(
      (exceptions[0] as AssertionError).message,
      contains('SliverOverlapInjector has found no absorbed extent to inject.'),
    );
  });

  testWidgets('Pinned header in body of NestedScrollView', (WidgetTester tester) async {
    final GlobalKey pinnedHeaderSliverKey = GlobalKey();
    final Finder pinnedHeader = find.text('Pinned Header');
    SliverGeometry getPinnedHeaderGeometry() =>
        (pinnedHeaderSliverKey.currentContext!.findRenderObject()! as RenderSliver).geometry!;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NestedScrollView(
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
              return <Widget>[
                SliverOverlapAbsorber(
                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                  sliver: const SliverAppBar(pinned: true, title: Text('AppBar Title')),
                ),
              ];
            },
            body: Builder(
              builder: (BuildContext context) {
                return CustomScrollView(
                  slivers: <Widget>[
                    SliverOverlapInjector(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                    ),
                    PinnedHeaderSliver(
                      key: pinnedHeaderSliverKey,
                      child: const TestListTile(title: Text('Pinned Header')),
                    ),
                    SliverFixedExtentList.builder(
                      itemExtent: 50.0,
                      itemCount: 30,
                      itemBuilder: (BuildContext context, int index) =>
                          TestListTile(title: Text('Item $index')),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    // There is one pinned header.
    expect(pinnedHeader, findsOneWidget);
    expect(getPinnedHeaderGeometry().paintOrigin, 0);

    // Scroll down, the pinned header keeps visible.
    final Offset point1 = tester.getCenter(find.text('Item 5'));
    await tester.dragFrom(point1, const Offset(0.0, -400.0));
    await tester.pump();
    expect(pinnedHeader, findsOneWidget);
    expect(getPinnedHeaderGeometry().paintExtent, 56);
    expect(getPinnedHeaderGeometry().paintOrigin, 56);

    // Scroll back.
    await tester.dragFrom(point1, const Offset(0.0, 400.0));
    await tester.pump();
    expect(pinnedHeader, findsOneWidget);
    expect(getPinnedHeaderGeometry().paintExtent, 56);
    expect(getPinnedHeaderGeometry().paintOrigin, 0);
  });

  group('NestedScrollView properly sets drag', () {
    Future<bool> canDrag(WidgetTester tester) async {
      await tester.drag(find.byType(CustomScrollView), const Offset(0.0, -20.0), pointer: 1);
      await tester.pumpAndSettle();
      final NestedScrollViewState nestedScrollView = tester.state<NestedScrollViewState>(
        find.byType(NestedScrollView),
      );
      return nestedScrollView.outerController.position.pixels > 0.0 ||
          nestedScrollView.innerController.position.pixels > 0.0;
    }

    Widget buildTest({
      // The body length is to test when the nested scroll view should or
      // should not be allowing drag.
      required _BodyLength bodyLength,
      Widget? header,
      bool applyOverlap = false,
    }) {
      return MaterialApp(
        home: Scaffold(
          body: NestedScrollView(
            headerSliverBuilder: (BuildContext context, _) {
              if (applyOverlap) {
                return <Widget>[
                  SliverOverlapAbsorber(
                    handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                    sliver: header,
                  ),
                ];
              }
              return header != null ? <Widget>[header] : <Widget>[];
            },
            body: Builder(
              builder: (BuildContext context) {
                return CustomScrollView(
                  slivers: <Widget>[
                    SliverList.builder(
                      itemCount: switch (bodyLength) {
                        _BodyLength.short => 10,
                        _BodyLength.long => 100,
                      },
                      itemBuilder: (_, int index) => Text('Item $index'),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }

    testWidgets('when headerSliverBuilder is empty', (WidgetTester tester) async {
      // Regression test for https://github.com/flutter/flutter/issues/117316
      // Regression test for https://github.com/flutter/flutter/issues/46089
      // Short body / long body
      for (final _BodyLength bodyLength in _BodyLength.values) {
        await tester.pumpWidget(buildTest(bodyLength: bodyLength));
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }
      }
    }, variant: TargetPlatformVariant.all());

    testWidgets('when headerSliverBuilder extent is 0', (WidgetTester tester) async {
      // Regression test for https://github.com/flutter/flutter/issues/79077
      // Short body / long body
      for (final _BodyLength bodyLength in _BodyLength.values) {
        // SliverPersistentHeader
        await tester.pumpWidget(
          buildTest(
            bodyLength: bodyLength,
            header: const SliverPersistentHeader(
              delegate: TestHeader(minExtent: 0.0, maxExtent: 0.0),
            ),
          ),
        );
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }

        // SliverPersistentHeader pinned
        await tester.pumpWidget(
          buildTest(
            bodyLength: bodyLength,
            header: const SliverPersistentHeader(
              pinned: true,
              delegate: TestHeader(minExtent: 0.0, maxExtent: 0.0),
            ),
          ),
        );
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }

        // SliverPersistentHeader floating
        await tester.pumpWidget(
          buildTest(
            bodyLength: bodyLength,
            header: const SliverPersistentHeader(
              floating: true,
              delegate: TestHeader(minExtent: 0.0, maxExtent: 0.0),
            ),
          ),
        );
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }

        // SliverPersistentHeader pinned+floating
        await tester.pumpWidget(
          buildTest(
            bodyLength: bodyLength,
            header: const SliverPersistentHeader(
              pinned: true,
              floating: true,
              delegate: TestHeader(minExtent: 0.0, maxExtent: 0.0),
            ),
          ),
        );
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }

        // SliverPersistentHeader w/ overlap
        await tester.pumpWidget(
          buildTest(
            bodyLength: bodyLength,
            applyOverlap: true,
            header: const SliverPersistentHeader(
              delegate: TestHeader(minExtent: 0.0, maxExtent: 0.0),
            ),
          ),
        );
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }

        // SliverPersistentHeader pinned w/ overlap
        await tester.pumpWidget(
          buildTest(
            bodyLength: bodyLength,
            applyOverlap: true,
            header: const SliverPersistentHeader(
              pinned: true,
              delegate: TestHeader(minExtent: 0.0, maxExtent: 0.0),
            ),
          ),
        );
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }

        // SliverPersistentHeader floating w/ overlap
        await tester.pumpWidget(
          buildTest(
            bodyLength: bodyLength,
            applyOverlap: true,
            header: const SliverPersistentHeader(
              floating: true,
              delegate: TestHeader(minExtent: 0.0, maxExtent: 0.0),
            ),
          ),
        );
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }

        // SliverPersistentHeader pinned+floating w/ overlap
        await tester.pumpWidget(
          buildTest(
            bodyLength: bodyLength,
            applyOverlap: true,
            header: const SliverPersistentHeader(
              floating: true,
              pinned: true,
              delegate: TestHeader(minExtent: 0.0, maxExtent: 0.0),
            ),
          ),
        );
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }
      }
    }, variant: TargetPlatformVariant.all());

    testWidgets('With a pinned SliverAppBar', (WidgetTester tester) async {
      // Regression test for https://github.com/flutter/flutter/issues/110956
      // Regression test for https://github.com/flutter/flutter/issues/127282
      // Regression test for https://github.com/flutter/flutter/issues/32563
      // Regression test for https://github.com/flutter/flutter/issues/79077
      // Short / long body
      for (final _BodyLength bodyLength in _BodyLength.values) {
        await tester.pumpWidget(
          buildTest(
            bodyLength: bodyLength,
            applyOverlap: true,
            header: const SliverAppBar(
              title: Text('Test'),
              pinned: true,
              bottom: PreferredSize(preferredSize: Size.square(25), child: SizedBox()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        switch (bodyLength) {
          case _BodyLength.short:
            expect(await canDrag(tester), isFalse);
          case _BodyLength.long:
            expect(await canDrag(tester), isTrue);
        }
      }
    });
  });

  // Regression test for https://github.com/flutter/flutter/issues/40740.
  testWidgets('Maintains scroll position of inactive tab', (WidgetTester tester) async {
    const tabs = <String>['Featured', 'Popular', 'Latest'];
    final tabViews = <Widget>[
      for (final String name in tabs)
        SafeArea(
          top: false,
          bottom: false,
          child: Builder(
            builder: (BuildContext context) => CustomScrollView(
              key: PageStorageKey<String>(name),
              slivers: <Widget>[
                SliverOverlapInjector(
                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                ),
                SliverPadding(
                  padding: const EdgeInsets.all(8.0),
                  sliver: SliverList.builder(
                    itemCount: 30,
                    itemBuilder: (BuildContext context, int index) {
                      return TestListTile(title: Text('Item $index'));
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DefaultTabController(
            length: tabs.length,
            child: NestedScrollView(
              headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
                SliverOverlapAbsorber(
                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                  sliver: SliverSafeArea(
                    top: false,
                    sliver: SliverAppBar(
                      title: const Text('Tab Demo'),
                      floating: true,
                      pinned: true,
                      snap: true,
                      forceElevated: innerBoxIsScrolled,
                      bottom: TabBar(tabs: tabs.map((String name) => Tab(text: name)).toList()),
                    ),
                  ),
                ),
              ],
              body: TabBarView(children: tabViews),
            ),
          ),
        ),
      ),
    );

    final Finder finder = find.text('Item 14', skipOffstage: false);
    final Finder findAny = find
        .descendant(of: find.byType(SliverList), matching: find.byType(TestListTile))
        .first;

    Future<void> scroll(VerticalDirection direction) async {
      switch (direction) {
        case VerticalDirection.down:
          while (!tester.any(finder)) {
            await tester.fling(find.byType(Scaffold), const Offset(0, -50), 20);
            await tester.pumpAndSettle();
          }
          await tester.ensureVisible(finder);
        case VerticalDirection.up:
          await tester.fling(find.byType(Scaffold), const Offset(0, 20), 20);
          await tester.pumpAndSettle();
      }
    }

    double getScrollPosition() {
      return Scrollable.of(tester.element(findAny)).position.pixels;
    }

    expect(getScrollPosition(), 0.0);

    // Scroll toward the bottom of Tab 1.
    await scroll(VerticalDirection.down);
    final double tab1Position = getScrollPosition();

    // Switch to second tab.
    await tester.tap(find.text('Popular'));
    await tester.pumpAndSettle();

    // Scroll toward the bottom of the second tab.
    await scroll(VerticalDirection.down);
    final double tab2Position = getScrollPosition();

    // Scroll up a bit in the second tab.
    await scroll(VerticalDirection.up);
    expect(getScrollPosition(), lessThan(tab2Position));

    // Switch back to the first tab.
    await tester.tap(find.text('Featured'));
    await tester.pumpAndSettle();
    expect(getScrollPosition(), tab1Position);
  });

  testWidgets('$SliverOverlapAbsorberHandle dispatches creation in constructor', (
    WidgetTester widgetTester,
  ) async {
    await expectLater(
      await memoryEvents(
        () => SliverOverlapAbsorberHandle().dispose(),
        SliverOverlapAbsorberHandle,
      ),
      areCreateAndDispose,
    );
  });

  testWidgets('NestedScrollView does not crash at zero area', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox.shrink(
            child: NestedScrollView(
              headerSliverBuilder: (_, _) => [const SliverToBoxAdapter(child: Text('Y'))],
              body: const Text('X'),
            ),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(NestedScrollView)), Size.zero);
  });

  group('ballistic coordination', _testBallisticCoordination);
}

double appBarHeight(WidgetTester tester) =>
    tester.getSize(find.byType(AppBar, skipOffstage: false)).height;

enum _BodyLength { short, long }

class TestHeader extends SliverPersistentHeaderDelegate {
  const TestHeader({this.key, required this.minExtent, required this.maxExtent});
  final Key? key;
  @override
  final double minExtent;
  @override
  final double maxExtent;
  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return Placeholder(key: key);
  }

  @override
  bool shouldRebuild(TestHeader oldDelegate) => false;
}

// A pinned header with a fixed minExtent (like a SliverAppBar's toolbar
// height) and a maxExtent that can change between rebuilds (like a
// SliverAppBar's expandedHeight reacting to scroll direction), without
// depending on material.dart. minExtent staying below maxExtent in every
// state is what gives the header an actual collapse range to traverse.
class _ShrinkingHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _ShrinkingHeaderDelegate(this.maxExtent);

  @override
  double get minExtent => 56.0;

  @override
  final double maxExtent;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return const SizedBox.expand();
  }

  @override
  bool shouldRebuild(_ShrinkingHeaderDelegate oldDelegate) => maxExtent != oldDelegate.maxExtent;
}

class _TestLayoutExtentIsNegative extends StatelessWidget {
  const _TestLayoutExtentIsNegative(this.widgetCountBeforeSliverOverlapAbsorber);
  final int widgetCountBeforeSliverOverlapAbsorber;
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Test')),
        body: NestedScrollView(
          headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
            return <Widget>[
              ...List<Widget>.generate(widgetCountBeforeSliverOverlapAbsorber, (_) {
                return SliverToBoxAdapter(
                  child: Container(
                    color: Colors.red,
                    height: 200,
                    margin: const EdgeInsets.all(20),
                  ),
                );
              }),
              SliverOverlapAbsorber(
                handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                sliver: SliverAppBar(
                  pinned: true,
                  forceElevated: innerBoxIsScrolled,
                  backgroundColor: Colors.blue[300],
                  title: const SizedBox(height: 50, child: Center(child: Text('Sticky Header'))),
                ),
              ),
            ];
          },
          body: Container(
            height: 2000,
            margin: const EdgeInsets.only(top: 50),
            child: ListView(
              children: List<Widget>.generate(3, (_) {
                return Container(
                  color: Colors.green[200],
                  height: 200,
                  margin: const EdgeInsets.all(20),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}

void _testBallisticCoordination() {
  testWidgets('A short body accepts fractional header offsets from jumps and pointer scrolls', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticGroupTestWidget(
        key,
        count: 1,
        firstItems: 2,
        outerPhysics: const BouncingScrollPhysics(),
        firstPhysics: const BouncingScrollPhysics(),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    expect(inner.maxScrollExtent, inner.minScrollExtent);

    outer.jumpTo(0.1);
    await tester.pump();
    expect(outer.pixels, 0.1);
    outer.pointerScroll(1.0);
    await tester.pumpAndSettle();
    expect(outer.pixels, 1.1);
    expect(inner.pixels, inner.minScrollExtent);
  });

  for (final (double header, int count) in <(double, int)>[(100, 1), (200, 2)]) {
    testWidgets('NestedScrollView applies an immediately settled body recovery ($count bodies)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const BouncingScrollPhysics(),
          body: Row(
            children: <Widget>[
              for (var index = 0; index < count; index += 1)
                Expanded(
                  child: ListView(
                    primary: true,
                    physics: const BouncingScrollPhysics(),
                    children: const <Widget>[SizedBox(height: 620)],
                  ),
                ),
            ],
          ),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.positions.first;
      outer.jumpTo(header);
      await tester.pumpAndSettle();

      for (final distance in <double>[0.01, 1e-14]) {
        for (final below in <bool>[true, false]) {
          final double edge = below ? inner.minScrollExtent : inner.maxScrollExtent;
          inner.setPixels(below ? edge - distance : edge + distance);
          expect(inner.outOfRange, isTrue);
          double? lastUpdate;
          void recordUpdate() => lastUpdate = inner.pixels;
          inner.addListener(recordUpdate);
          inner.hold(() {}).cancel();
          await tester.pumpAndSettle();
          inner.removeListener(recordUpdate);
          expect(lastUpdate, edge);
          expect(inner.pixels, edge);
          expect(inner.isScrollingNotifier.value, isFalse);
          expect(outer.pixels, header);
        }
      }
    });
  }

  testWidgets('NestedScrollView preserves a tiny overscroll when the body declines recovery', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        bodyPhysics: const _NoBallisticPhysics(parent: BouncingScrollPhysics()),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    outer.jumpTo(outer.maxScrollExtent);
    inner.setPixels(-1e-15);
    inner.hold(() {}).cancel();
    await tester.pumpAndSettle();
    expect(inner.pixels, -1e-15);
    expect(inner.isScrollingNotifier.value, isFalse);
  });

  for (final physics in <ScrollPhysics>[
    const BouncingScrollPhysics(),
    const ClampingScrollPhysics(),
  ]) {
    for (final minimum in <double>[0, -100.25]) {
      testWidgets(
        'NestedScrollView ballistic offsets reach the exact body minimum ($physics, $minimum)',
        (WidgetTester tester) async {
          final key = GlobalKey<NestedScrollViewState>();
          const center = ValueKey<String>('center');
          bool? bodyScrolled;
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: NestedScrollView(
                key: key,
                physics: physics,
                headerSliverBuilder: (context, innerBoxIsScrolled) {
                  bodyScrolled = innerBoxIsScrolled;
                  return const <Widget>[SliverToBoxAdapter(child: SizedBox(height: 200))];
                },
                body: CustomScrollView(
                  primary: true,
                  center: center,
                  physics: physics,
                  slivers: <Widget>[
                    SliverToBoxAdapter(child: SizedBox(height: -minimum)),
                    const SliverToBoxAdapter(key: center, child: SizedBox(height: 2000)),
                  ],
                ),
              ),
            ),
          );
          final ScrollPosition outer = key.currentState!.outerController.position;
          final ScrollPosition inner = key.currentState!.innerController.position;
          outer.jumpTo(outer.maxScrollExtent);
          expect(inner.minScrollExtent, minimum);
          inner.setPixels(minimum == 0 ? 1e-15 : minimum + 0.1);
          await tester.pumpAndSettle();
          expect(bodyScrolled, isTrue);
          _flingBallisticBody(inner, -1500.0);
          await tester.pumpAndSettle();
          expect(outer.pixels, outer.minScrollExtent);
          expect(inner.pixels, inner.minScrollExtent);
          expect(bodyScrolled, isFalse);
        },
      );
    }
  }

  testWidgets('NestedScrollView ballistic offsets preserve the body at a forward header handoff', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        physics: const ClampingScrollPhysics(),
        bodyPhysics: const _NoBallisticPhysics(),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    const offset = 80.3;
    outer.jumpTo(180.2);
    inner.setPixels(offset);
    _flingBallisticBody(inner, 1000.0);
    await tester.pumpAndSettle();
    expect(outer.pixels, outer.maxScrollExtent);
    expect(inner.pixels, offset);
  });

  for (final count in <int>[1, 2]) {
    testWidgets(
      'NestedScrollView ballistic offsets honor zero-velocity header snapping ($count bodies)',
      (WidgetTester tester) async {
        final key = GlobalKey<NestedScrollViewState>();
        await tester.pumpWidget(
          _buildBallisticTestWidget(
            key,
            physics: const PageScrollPhysics(),
            body: Row(
              children: <Widget>[
                for (var index = 0; index < count; index += 1)
                  Expanded(
                    child: ListView(
                      primary: true,
                      children: const <Widget>[SizedBox(height: 2000)],
                    ),
                  ),
              ],
            ),
          ),
        );
        final ScrollPosition outer = key.currentState!.outerController.position;
        final Iterable<ScrollPosition> bodies = key.currentState!.innerController.positions;
        final Drag drag = outer.drag(DragStartDetails(), () {});
        drag.update(
          DragUpdateDetails(
            primaryDelta: -100,
            delta: const Offset(0, -100),
            globalPosition: Offset.zero,
          ),
        );
        expect(outer.pixels, 100);
        drag.end(DragEndDetails(primaryVelocity: 0));
        await tester.pumpAndSettle();
        expect(outer.pixels, outer.minScrollExtent);
        expect(bodies.map((body) => body.pixels), everyElement(0));
      },
    );
  }

  testWidgets('NestedScrollView accepts taps when the header snaps against the fling direction', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    var tapped = false;
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        physics: const PageScrollPhysics(),
        headerExtent: 400,
        body: ListView(
          children: <Widget>[
            GestureDetector(onTap: () => tapped = true, child: const Text('Tap me')),
            const SizedBox(height: 1000),
          ],
        ),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    outer.jumpTo(350);
    // A slow reverse release snaps toward the next page, beyond the header's end.
    _flingBallisticBody(inner, -2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(outer.pixels, outer.maxScrollExtent);
    expect(inner.pixels, inner.minScrollExtent);
    expect(outer.isScrollingNotifier.value, isFalse);
    expect(inner.isScrollingNotifier.value, isFalse);
    await tester.tap(find.text('Tap me'));
    expect(tapped, isTrue);
  });

  testWidgets('NestedScrollView starts the header at the settled recovery time', (
    WidgetTester tester,
  ) async {
    var arrivalMs = 0;
    final offsets = <double>[];
    for (final fine in <bool>[true, false]) {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const BouncingScrollPhysics(),
          body: Row(
            children: <Widget>[
              for (var i = 0; i < 2; i++)
                Expanded(
                  key: ValueKey<int>(i),
                  child: ListView.builder(
                    primary: true,
                    physics: i == 0
                        ? const _OverdampedScrollPhysics()
                        : const BouncingScrollPhysics(),
                    itemExtent: 50,
                    itemCount: 100,
                    itemBuilder: (context, index) => const SizedBox.expand(),
                  ),
                ),
            ],
          ),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(100);
      await tester.pumpAndSettle();
      bodies[0].setPixels(-50);
      bodies[1].setPixels(100);
      _flingBallisticBody(bodies[1], 1000);
      await tester.pump();
      if (fine) {
        while (arrivalMs < 2000 && outer.pixels <= 100) {
          await tester.pump(const Duration(milliseconds: 1));
          arrivalMs++;
        }
      } else {
        await tester.pump(Duration(milliseconds: arrivalMs));
      }
      offsets.add(outer.pixels);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    }
    expect(offsets[1], closeTo(offsets[0], 1));
  });

  for (final resizedExtent in <double?>[null, 150, 250]) {
    const velocity = 1000.0;
    testWidgets(
      'NestedScrollView preserves settled recovery during '
      '${resizedExtent == null ? 'an activity reset' : 'an attached header resize ($resizedExtent)'}',
      (WidgetTester tester) async {
        final key = GlobalKey<NestedScrollViewState>();
        late StateSetter rebuild;
        var headerExtent = 200.0;
        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return _buildBallisticTestWidget(
                key,
                physics: const BouncingScrollPhysics(),
                headerExtent: headerExtent,
                body: Row(
                  children: <Widget>[
                    for (var i = 0; i < 3; i++)
                      Expanded(
                        key: ValueKey<int>(i),
                        child: ListView.builder(
                          primary: true,
                          physics: i == 0
                              ? const _OverdampedScrollPhysics()
                              : const BouncingScrollPhysics(),
                          itemExtent: 50,
                          itemCount: 100,
                          itemBuilder: (context, index) => const SizedBox.expand(),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        );
        final ScrollPosition outer = key.currentState!.outerController.position;
        final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
        outer.jumpTo(100);
        await tester.pumpAndSettle();
        bodies[0].setPixels(-50);
        bodies[1].setPixels(100);
        bodies[2].setPixels(50);
        _flingBallisticBody(bodies[1], velocity);
        await tester.pump();
        for (var i = 0; i < 2000 && outer.pixels == 100; i++) {
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(outer.pixels, isNot(100));
        expect(outer.pixels, inExclusiveRange(0, 200));
        expect(bodies[0].pixels, 0);
        final double peerOffset = bodies[2].pixels;
        if (resizedExtent == null) {
          bodies[1].activity!.resetActivity();
        } else {
          rebuild(() {
            headerExtent = resizedExtent;
          });
        }
        await tester.pump();
        expect(key.currentState!.innerController.positions.toList(), bodies);
        for (var i = 0; i < 400; i++) {
          await tester.pump(const Duration(milliseconds: 8));
          expect(bodies[0].pixels, 0, reason: 'a restart must not revive the settled body');
          expect(bodies[0].activity!.velocity, 0);
          expect(outer.pixels, inInclusiveRange(outer.minScrollExtent, outer.maxScrollExtent));
          if (outer.activity!.velocity != 0) {
            expect(
              bodies[2].pixels,
              peerOffset,
              reason: 'the other participant must wait for the header',
            );
          }
        }
        await tester.pumpAndSettle();
        expect(bodies[0].pixels, 0);
        expect(outer.pixels, outer.maxScrollExtent);
        expect(bodies[1].pixels, greaterThan(100));
        expect(bodies[2].pixels, greaterThan(peerOffset));
        _flingBallisticBody(bodies[0], velocity);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(bodies[0].pixels, greaterThan(0));
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  }

  for (final (double velocity, bool shrinkBoth) in <(double, bool)>[
    (0, false),
    (0, true),
    (300, false),
  ]) {
    testWidgets('A ${velocity == 0 ? 'settled' : 'parked'} body recovers when it shrinks '
        'while a peer is still recovering (both extents change: $shrinkBoth)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      Widget fixture(int secondItems) => _buildBallisticGroupTestWidget(
        key,
        firstItems: shrinkBoth ? secondItems : 50,
        firstPhysics: const BouncingScrollPhysics(),
        secondItems: secondItems,
      );
      await tester.pumpWidget(fixture(50));
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(100);
      bodies.first.setPixels(bodies.first.maxScrollExtent + 50);
      bodies.last.setPixels(1200);
      _flingBallisticBody(bodies.first, velocity);

      await tester.pumpWidget(fixture(15));
      expect(bodies.last.outOfRange, isTrue);
      await tester.pump(const Duration(milliseconds: 16));
      expect(bodies.first.outOfRange, isTrue);
      expect(bodies.last.pixels, lessThan(1200));
      await tester.pumpAndSettle();
      expect(outer.pixels, 100);
      for (final body in bodies) {
        expect(body.pixels, body.maxScrollExtent);
        expect(body.isScrollingNotifier.value, isFalse);
      }
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('A shrinking body keeps the header closed while recovering during a reverse fling', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    Widget fixture(int items) => _buildBallisticGroupTestWidget(
      key,
      firstItems: items,
      firstPhysics: const BouncingScrollPhysics(),
    );
    await tester.pumpWidget(fixture(50));
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    final ScrollPosition recovering = bodies.first;
    outer.jumpTo(outer.maxScrollExtent);
    await tester.pumpAndSettle();
    final double originalEnd = recovering.maxScrollExtent;
    recovering.setPixels(originalEnd + 120);
    bodies.last.setPixels(450);
    _flingBallisticBody(bodies.last, -1000);
    await tester.pump();

    // Shrink the list on the frame it reaches its old end, so it must spring back again.
    await tester.pumpWidget(fixture(40), duration: const Duration(seconds: 1));
    expect(recovering.pixels, originalEnd);
    expect(bodies.last.pixels, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(recovering.outOfRange, isTrue);
    expect(recovering.activity!.velocity, isNegative);
    expect(bodies.last.pixels, bodies.last.minScrollExtent);
    expect(outer.pixels, outer.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(recovering.pixels, recovering.maxScrollExtent);
    expect(outer.pixels, outer.maxScrollExtent);
  });

  testWidgets('A growing body continues its recovery velocity while its peer moves the header', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    Widget fixture(int items, {double height = 600}) =>
        _buildBallisticGroupTestWidget(key, secondItems: items, height: height);
    await tester.pumpWidget(fixture(50));
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    final ScrollPosition parked = bodies.first;
    final ScrollPosition recovering = bodies.last;
    outer.jumpTo(100);
    recovering.setPixels(recovering.maxScrollExtent + 120);
    _flingBallisticBody(parked, 300);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 96));
    expect(outer.pixels, 100);
    expect(recovering.activity!.velocity, isNegative);
    await tester.pumpWidget(fixture(80));
    expect(recovering.outOfRange, isFalse);

    final double before = recovering.pixels;
    await tester.pump(const Duration(milliseconds: 16));
    expect(outer.pixels, greaterThan(100));
    expect(recovering.pixels, lessThan(before));
    expect(recovering.activity!.velocity, isNegative);
    expect(parked.pixels, parked.minScrollExtent);
    expect(parked.activity!.velocity, 0);
    final double headerBeforeResize = outer.pixels;
    final double bodyBeforeResize = recovering.pixels;
    await tester.pumpWidget(fixture(80, height: 550));
    await tester.pump(const Duration(milliseconds: 16));
    expect(outer.pixels, greaterThan(headerBeforeResize));
    expect(recovering.pixels, lessThan(bodyBeforeResize));
    await tester.pump(const Duration(milliseconds: 500));
    expect(outer.isScrollingNotifier.value, isFalse);
    final double whenHeaderStopped = recovering.pixels;
    await tester.pump(const Duration(milliseconds: 16));
    expect(recovering.pixels, lessThan(whenHeaderStopped));
    await tester.pumpAndSettle();
    expect(outer.pixels, greaterThan(100));
    expect(recovering.outOfRange, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('A newly parked body supplies its current velocity after its content grows', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    Widget fixture(int items) => _buildBallisticGroupTestWidget(key, secondItems: items);
    await tester.pumpWidget(fixture(50));
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    final ScrollPosition arriving = bodies.last;
    outer.jumpTo(100);
    arriving.setPixels(arriving.maxScrollExtent + 10);
    _flingBallisticBody(bodies.first, 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final double speed = arriving.activity!.velocity;
    expect(speed, inExclusiveRange(0, 1000));
    await tester.pumpWidget(fixture(80));
    expect(arriving.outOfRange, isFalse);
    expect(outer.pixels, 100);
    final Simulation expected = outer.physics.createBallisticSimulation(outer, speed)!;
    await tester.pump(const Duration(milliseconds: 16));
    expect(outer.pixels, closeTo(expected.x(.016), .001));
    expect(outer.activity!.velocity, closeTo(expected.dx(.016), .001));
    expect(arriving.activity!.velocity, 0);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('NestedScrollView recovers a preserved settled body when its content shrinks', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    late StateSetter rebuild;
    var headerExtent = 200.0;
    var itemCount = 100;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _buildBallisticTestWidget(
            key,
            physics: const BouncingScrollPhysics(),
            headerExtent: headerExtent,
            body: Row(
              children: <Widget>[
                for (var i = 0; i < 3; i++)
                  Expanded(
                    key: ValueKey<int>(i),
                    child: ListView.builder(
                      primary: true,
                      physics: i == 0
                          ? const _OverdampedScrollPhysics()
                          : const BouncingScrollPhysics(),
                      itemExtent: 50,
                      itemCount: i == 0 ? itemCount : 100,
                      itemBuilder: (context, index) => const SizedBox.expand(),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    outer.jumpTo(100);
    await tester.pumpAndSettle();
    final double edge = bodies[0].maxScrollExtent;
    bodies[0].setPixels(edge + 50);
    bodies[1].setPixels(100);
    bodies[2].setPixels(50);
    _flingBallisticBody(bodies[1], 1000);
    await tester.pump();
    for (var i = 0; i < 250 && outer.pixels == 100; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(outer.pixels, inExclusiveRange(100, 200));
    expect(bodies[0].pixels, edge);
    rebuild(() {
      headerExtent = 250;
    });
    await tester.pump();
    expect(key.currentState!.innerController.positions.toList(), bodies);
    rebuild(() {
      itemCount = 50;
    });
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(bodies[0].maxScrollExtent, lessThan(edge));
    expect(bodies[0].outOfRange, isFalse);
    expect(bodies[0].isScrollingNotifier.value, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
  });

  for (final change in <String>['unchanged', 'physics', 'dimensions']) {
    testWidgets('NestedScrollView preserves settled recovery when the leader detaches ($change)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      late StateSetter rebuild;
      var remove = false;
      var changed = false;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _buildBallisticTestWidget(
              key,
              physics: changed && change == 'physics'
                  ? const _NoBallisticPhysics()
                  : const BouncingScrollPhysics(),
              headerExtent: changed && change == 'dimensions' ? 250 : 200,
              body: Row(
                children: <Widget>[
                  for (var i = 0; i < 2; i++)
                    if (!remove || i == 0)
                      Expanded(
                        key: ValueKey<int>(i),
                        child: ListView.builder(
                          primary: true,
                          physics: i == 0
                              ? const _OverdampedScrollPhysics()
                              : const BouncingScrollPhysics(),
                          itemExtent: 50,
                          itemCount: 100,
                          itemBuilder: (context, index) => const SizedBox.expand(),
                        ),
                      ),
                ],
              ),
            );
          },
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(100);
      await tester.pumpAndSettle();
      bodies[0].setPixels(-50);
      bodies[1].setPixels(100);
      _flingBallisticBody(bodies[1], 1000);
      await tester.pump();
      for (var i = 0; i < 2000 && outer.pixels <= 100; i++) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(outer.pixels, greaterThan(100));
      expect(outer.pixels, lessThan(200));
      expect(bodies[0].pixels, 0);
      rebuild(() {
        remove = true;
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        bodies[0].pixels,
        0,
        reason: 'settled recovery must not be revived by header leader removal',
      );
      rebuild(() {
        changed = true;
      });
      await tester.pump();
      final ScrollPosition currentOuter = key.currentState!.outerController.position;
      final double before = currentOuter.pixels;
      if (change == 'physics') {
        expect(identical(outer, currentOuter), isFalse);
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect(bodies[0].pixels, 0);
      if (change == 'physics') {
        expect(currentOuter.pixels, before);
      } else {
        expect(currentOuter.pixels, greaterThan(before));
      }
      await tester.pumpAndSettle();
      expect(bodies[0].pixels, 0);
      expect(currentOuter.pixels, change == 'physics' ? before : currentOuter.maxScrollExtent);
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('NestedScrollView keeps bodies parked when header physics is replaced', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    late StateSetter rebuild;
    var replaced = false;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _buildBallisticTestWidget(
            key,
            physics: replaced ? const _NoBallisticPhysics() : const BouncingScrollPhysics(),
            body: Row(
              children: <Widget>[
                for (var i = 0; i < 2; i += 1)
                  Expanded(
                    child: ListView.builder(
                      primary: true,
                      physics: const BouncingScrollPhysics(),
                      itemExtent: 50,
                      itemCount: 100,
                      itemBuilder: (context, index) => const SizedBox.expand(),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
    ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    outer.jumpTo(200);
    await tester.pumpAndSettle();
    bodies[0].setPixels(50);
    bodies[1].setPixels(100);
    _flingBallisticBody(bodies[1], -1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    expect(bodies[0].pixels, 0);
    expect(bodies[1].pixels, greaterThan(0));
    rebuild(() {
      replaced = true;
    });
    await tester.pump();
    final previous = outer;
    outer = key.currentState!.outerController.position;
    expect(identical(previous, outer), isFalse);
    await tester.pump(const Duration(milliseconds: 16));
    expect(bodies[1].pixels, greaterThan(0));
    expect(bodies[0].pixels, 0);
    expect(outer.pixels, 200);
    await tester.pump(const Duration(milliseconds: 64));
    expect(bodies.every((body) => body.pixels < 0), isTrue);
    await tester.pumpAndSettle();
    expect(bodies.map((body) => body.pixels), <double>[0, 0]);
    expect(outer.pixels, 200);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Replacing the collapsing header physics releases both bodies at the same time', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    Widget fixture(ScrollPhysics physics) => _buildBallisticGroupTestWidget(
      key,
      outerPhysics: physics,
      firstPhysics: const BouncingScrollPhysics(),
    );
    await tester.pumpWidget(fixture(const BouncingScrollPhysics()));
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    _flingBallisticBody(bodies.first, 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    final double collapsed = outer.pixels;
    expect(collapsed, inExclusiveRange(0, outer.maxScrollExtent));
    expect(bodies.map((body) => body.pixels), <double>[0, 0]);

    await tester.pumpWidget(fixture(const _NoBallisticPhysics()));
    await tester.pump(const Duration(milliseconds: 16));
    expect(key.currentState!.outerController.position.pixels, collapsed);
    expect(bodies.first.pixels, inExclusiveRange(0, 16));
    expect(bodies.last.pixels, closeTo(bodies.first.pixels, .001));
    await tester.pumpAndSettle();
  });

  testWidgets('Replacing the physics of a body that stopped short does not restart it', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticGroupTestWidget(key, firstPhysics: const _TimedPhysics(.05)),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    outer.jumpTo(outer.maxScrollExtent);
    for (final body in bodies) {
      body.setPixels(400);
    }
    _flingBallisticBody(bodies.last, -1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    final double stopped = bodies.first.pixels;
    final double moving = bodies.last.pixels;
    expect(stopped, greaterThan(0));
    expect(bodies.first.activity!.velocity, 0);
    expect(bodies.last.activity!.velocity, isNegative);

    await tester.pumpWidget(_buildBallisticGroupTestWidget(key));
    final ScrollPosition replacement = key.currentState!.innerController.positions.singleWhere(
      (body) => body != bodies.last,
    );
    expect(replacement, isNot(same(bodies.first)));
    await tester.pump(const Duration(milliseconds: 16));
    expect(replacement.pixels, stopped);
    expect(bodies.last.pixels, lessThan(moving));
    await tester.pumpAndSettle();
    expect(replacement.pixels, stopped);
    expect(outer.pixels, outer.maxScrollExtent);
  });

  for (final multiple in <bool>[false, true]) {
    testWidgets('NestedScrollView settles recovery without a header participant ($multiple)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      Widget body() => ListView.builder(
        primary: true,
        physics: const _OverdampedScrollPhysics(),
        itemExtent: 50,
        itemCount: 100,
        itemBuilder: (context, index) => const SizedBox.expand(),
      );
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const _TimedPhysics(1),
          body: multiple
              ? Row(
                  children: <Widget>[
                    Expanded(child: body()),
                    Expanded(child: body()),
                  ],
                )
              : body(),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(100);
      await tester.pumpAndSettle();
      for (final body in bodies) {
        body.setPixels(-50);
      }
      _flingBallisticBody(bodies.first, 1000);
      await tester.pumpAndSettle();
      expect(outer.pixels, 100);
      for (final body in bodies) {
        expect(body.pixels, 0);
        expect(body.activity!.velocity, 0);
        expect(body.isScrollingNotifier.value, isFalse);
      }
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('NestedScrollView restores an overscrolled muted tab when the drag ends', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    Widget build(int visibleTab) => _buildBallisticTestWidget(
      key,
      body: Stack(
        children: <Widget>[
          for (var i = 0; i < 2; i++)
            Visibility(
              visible: i == visibleTab,
              maintainState: true,
              child: ListView(
                primary: true,
                physics: const BouncingScrollPhysics(),
                children: const <Widget>[SizedBox(height: 1200)],
              ),
            ),
        ],
      ),
    );
    await tester.pumpWidget(build(1));
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    final Drag drag = bodies[1].drag(DragStartDetails(), () {});
    drag.update(
      DragUpdateDetails(
        globalPosition: Offset.zero,
        primaryDelta: 100,
        delta: const Offset(0, 100),
      ),
    );
    await tester.pump();
    expect(bodies[0].pixels, lessThan(bodies[0].minScrollExtent));
    drag.end(DragEndDetails(primaryVelocity: 0));
    await tester.pumpAndSettle();
    expect(bodies[1].pixels, bodies[1].minScrollExtent);
    await tester.pumpWidget(build(0));
    expect(key.currentState!.innerController.positions.first, same(bodies[0]));
    expect(bodies[0].pixels, bodies[0].minScrollExtent);
  });

  testWidgets('Detaching a stopped body does not restart an idle header on resize', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    Widget fixture(double height, {bool remove = false, double header = 200}) =>
        _buildBallisticTestWidget(
          key,
          headerExtent: header,
          body: Row(
            children: <Widget>[
              for (var i = 0; i < (remove ? 2 : 3); i++)
                Expanded(
                  child: ListView(
                    primary: true,
                    physics: i == 2
                        ? const _NoBallisticPhysics(parent: BouncingScrollPhysics())
                        : const BouncingScrollPhysics(),
                    children: <Widget>[SizedBox(height: i == 1 ? height : 2500)],
                  ),
                ),
            ],
          ),
        );
    await tester.pumpWidget(fixture(2500));
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    final ScrollPosition parked = bodies.first;
    final ScrollPosition recovering = bodies[1];
    outer.jumpTo(100);
    recovering.setPixels(recovering.maxScrollExtent + 120);
    bodies.last.setPixels(-50);
    _flingBallisticBody(parked, 300);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 96));

    // The growing body keeps moving independently. The last body declined
    // recovery, so the header and the parked body have finished their fling.
    await tester.pumpWidget(fixture(4000));
    await tester.pump(const Duration(milliseconds: 16));
    expect(recovering.activity!.velocity, isNegative);
    expect(outer.isScrollingNotifier.value, isFalse);
    expect(parked.isScrollingNotifier.value, isFalse);

    await tester.pumpWidget(fixture(4000, remove: true));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pumpWidget(fixture(4000, remove: true, header: 250));
    await tester.pumpWidget(fixture(4500, remove: true, header: 250));
    await tester.pump(const Duration(milliseconds: 16));
    expect(recovering.activity!.velocity, isNegative);
    expect(outer.pixels, 100);
    expect(parked.isScrollingNotifier.value, isFalse);
    await tester.pumpAndSettle();
    expect(outer.pixels, 100);
    expect(parked.pixels, parked.minScrollExtent);
  });

  testWidgets('NestedScrollView restarts a fling in the frame that removes a body', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(_buildBallisticGroupTestWidget(key));
    _flingBallisticBody(key.currentState!.innerController.positions.first, 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    // Resizing restarts the fling during layout, before the removed body detaches.
    await tester.pumpWidget(_buildBallisticGroupTestWidget(key, count: 1, height: 450));
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  for (final enabledBodies in <int>[1, 2]) {
    testWidgets('NestedScrollView flings past a body with muted tickers ($enabledBodies active)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      Widget build(int visibleTab) => _buildBallisticTestWidget(
        key,
        body: Stack(
          children: <Widget>[
            for (var i = 0; i <= enabledBodies; i++)
              Visibility(
                visible: i == visibleTab || i >= 2,
                maintainState: true,
                child: ListView.builder(
                  primary: true,
                  itemExtent: 50,
                  itemCount: 100,
                  itemBuilder: (context, index) => const SizedBox.expand(),
                ),
              ),
          ],
        ),
      );
      await tester.pumpWidget(build(0));
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(outer.maxScrollExtent);
      await tester.pumpAndSettle();
      bodies[0].setPixels(100);
      bodies[1].setPixels(300);
      if (enabledBodies == 2) {
        bodies[2].setPixels(150);
      }
      await tester.pumpWidget(build(1));
      _flingBallisticBody(bodies[1], -3000);
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      for (final ScrollPosition body in bodies.skip(1)) {
        expect(body.pixels, body.minScrollExtent);
      }
      expect(outer.pixels, outer.minScrollExtent);
      expect(bodies[0].pixels, 100);
      expect(bodies[0].isScrollingNotifier.value, isFalse);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (double velocity, bool recoverAtEnd) in <(double, bool)>[
    (-1000, true),
    (-1000, false),
    (1000, false),
  ]) {
    testWidgets('NestedScrollView coordinates settled recovery ($velocity, end: $recoverAtEnd)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const BouncingScrollPhysics(),
          body: Row(
            children: <Widget>[
              for (final physics in <ScrollPhysics>[
                const _OverdampedScrollPhysics(),
                const BouncingScrollPhysics(),
              ])
                Expanded(
                  child: ListView.builder(
                    primary: true,
                    physics: physics,
                    itemExtent: 50,
                    itemCount: 100,
                    itemBuilder: (context, index) => const SizedBox.expand(),
                  ),
                ),
            ],
          ),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(100);
      await tester.pumpAndSettle();
      final double edge = recoverAtEnd ? bodies[0].maxScrollExtent : bodies[0].minScrollExtent;
      bodies[0].setPixels(edge + (recoverAtEnd ? 50 : -50));
      bodies[1].setPixels(100);
      _flingBallisticBody(bodies[1], velocity);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(outer.pixels, 100);
      expect(bodies[0].outOfRange, isTrue);
      expect(bodies[1].pixels, velocity > 0 ? 100 : 0);
      await tester.pumpAndSettle();
      expect(
        outer.pixels,
        velocity > 0 ? outer.maxScrollExtent : (recoverAtEnd ? 100 : outer.minScrollExtent),
      );
      expect(bodies[0].pixels, edge);
      expect(bodies[1].pixels, velocity > 0 ? greaterThan(100) : 0);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  for (final multiple in <bool>[false, true]) {
    testWidgets('NestedScrollView reports only moving component velocity ($multiple)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      Widget body() => ListView.builder(
        primary: true,
        physics: const BouncingScrollPhysics(),
        itemExtent: 50,
        itemCount: 100,
        itemBuilder: (context, index) => const SizedBox.expand(),
      );
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const BouncingScrollPhysics(),
          body: multiple
              ? Row(
                  children: <Widget>[
                    Expanded(child: body()),
                    Expanded(child: body()),
                  ],
                )
              : body(),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(100);
      await tester.pumpAndSettle();
      for (final body in bodies) {
        body.setPixels(100);
      }
      _flingBallisticBody(bodies.first, 1000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(outer.activity!.velocity, greaterThan(800));
      for (final body in bodies) {
        expect(body.pixels, 100);
        expect(body.activity!.velocity, 0);
        expect(body.recommendDeferredLoading(tester.element(find.byType(ListView).first)), isFalse);
      }
      // Restarting from the stationary body's activity must preserve momentum.
      bodies.first.activity!.resetActivity();
      await tester.pump();
      final double before = outer.pixels;
      await tester.pump(const Duration(milliseconds: 16));
      expect(outer.pixels, greaterThan(before));
      await tester.pumpAndSettle();
      expect(bodies.first.pixels, greaterThan(100));
    });
  }

  testWidgets('NestedScrollView boundary diagnostics identify the header physics', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(_buildBallisticTestWidget(key));
    final ScrollPosition outer = key.currentState!.outerController.position;
    expect(
      () => outer.physics.applyBoundaryConditions(outer, outer.pixels),
      throwsA(
        isA<FlutterError>().having(
          (error) => error.toString(),
          'diagnostics',
          contains('_NestedScrollViewPhysics.applyBoundaryConditions()'),
        ),
      ),
    );
  });

  group('NestedScrollView ballistic lifecycle regressions', () {
    // Exercise each body count and fling direction with four repeatable sequences.
    const velocities = <double>[0, 1400, -1400];
    const maxBodies = 3;
    for (var seed = 0; seed < maxBodies * velocities.length * 4; seed += 1) {
      testWidgets('header motion survives random lifecycle changes (seed $seed)', (
        WidgetTester tester,
      ) async {
        final random = math.Random(seed);
        final key = GlobalKey<NestedScrollViewState>();
        const bouncing = BouncingScrollPhysics();
        const clamping = ClampingScrollPhysics();
        ScrollPhysics headerPhysics = bouncing;
        var headerExtent = 200.0;
        final int count = 1 + seed % maxBodies;
        final double velocity = velocities[seed ~/ maxBodies % velocities.length];
        final bodies = <({Key key, double height, ScrollPhysics physics})>[
          for (var i = 0; i < count; i += 1) (key: UniqueKey(), height: 2000, physics: bouncing),
        ];
        Widget fixture() => _buildBallisticTestWidget(
          key,
          physics: headerPhysics,
          headerExtent: headerExtent,
          body: Row(
            children: <Widget>[
              for (final body in bodies)
                Expanded(
                  key: body.key,
                  child: ListView(
                    primary: true,
                    physics: body.physics,
                    children: <Widget>[SizedBox(height: body.height)],
                  ),
                ),
            ],
          ),
        );
        await tester.pumpWidget(fixture());
        final NestedScrollViewState state = key.currentState!;
        state.outerController.jumpTo(100.1);
        for (final ScrollPosition body in state.innerController.positions) {
          if (velocity == 0) {
            body.setPixels(random.nextBool() ? -100 : body.maxScrollExtent + 100);
          } else if (velocity < 0) {
            body.setPixels(random.nextDouble() * 250);
          }
        }
        _flingBallisticBody(state.innerController.positions.first, velocity);
        await tester.pump();

        int nextChange = 1 + random.nextInt(4);
        var changes = 0;
        for (var frame = 1; frame <= 200; frame += 1) {
          final double before = state.outerController.offset;
          const step = Duration(milliseconds: 16);
          if (changes < 4 && frame == nextChange) {
            final int index = bodies.isEmpty ? 0 : random.nextInt(bodies.length);
            switch (random.nextInt(bodies.isEmpty ? 2 : 6)) {
              case 0:
                // Keep the old offset in range to isolate ballistic movement
                // from corrections made by layout when the header shrinks.
                headerExtent = math.max(before, 120 + random.nextDouble() * 380);
              case 1:
                headerPhysics = headerPhysics == bouncing ? const _NoBallisticPhysics() : bouncing;
              case 2:
                bodies.removeAt(index);
              case 3:
                bodies[index] = (key: UniqueKey(), height: 2000, physics: bouncing);
              case 4:
                final (key: Key bodyKey, :ScrollPhysics physics, height: _) = bodies[index];
                bodies[index] = (
                  key: bodyKey,
                  height: random.nextBool() ? 100 : 3000,
                  physics: physics,
                );
              case 5:
                final (key: Key bodyKey, :ScrollPhysics physics, :double height) = bodies[index];
                bodies[index] = (
                  key: bodyKey,
                  height: height,
                  physics: physics == bouncing ? clamping : bouncing,
                );
            }
            changes += 1;
            nextChange += 1 + random.nextInt(5);
            await tester.pumpWidget(fixture(), duration: step);
          } else {
            await tester.pump(step);
          }
          final ScrollPosition outer = state.outerController.position;
          final reason = 'frame $frame after $changes changes';
          expect(tester.takeException(), isNull, reason: reason);
          expect(
            outer.pixels,
            inInclusiveRange(outer.minScrollExtent, outer.maxScrollExtent),
            reason: reason,
          );
          if (velocity == 0) {
            expect(outer.pixels, before, reason: reason);
          } else {
            expect((outer.pixels - before) * velocity.sign, isNonNegative, reason: reason);
            if (outer.pixels < before) {
              for (final ScrollPosition body in state.innerController.positions) {
                expect(body.pixels, lessThanOrEqualTo(body.minScrollExtent), reason: reason);
              }
            }
          }
          if (changes == 4 && !tester.binding.hasScheduledFrame) {
            break;
          }
        }
        expect(tester.binding.hasScheduledFrame, isFalse);
      });
    }

    testWidgets('kept-alive pages at start allow reverse header fling', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      final controller = PageController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          body: PageView(
            controller: controller,
            children: const <Widget>[_KeepAliveBallisticBody(), _KeepAliveBallisticBody()],
          ),
        ),
      );
      controller.jumpToPage(1);
      await tester.pumpAndSettle();
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      expect(bodies.length, 2);
      outer.jumpTo(outer.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(bodies.map((ScrollPosition p) => p.pixels), <double>[0, 0]);
      _flingBallisticBody(bodies.last, -1000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(outer.pixels, lessThan(outer.maxScrollExtent));
      await tester.pumpAndSettle();
    });

    for (final items in <int>[1, 100]) {
      testWidgets('reverse fling opens header with all bodies at start ($items)', (
        WidgetTester tester,
      ) async {
        final key = GlobalKey<NestedScrollViewState>();
        await tester.pumpWidget(
          _buildBallisticGroupTestWidget(key, firstItems: items, secondItems: items),
        );
        final ScrollPosition outer = key.currentState!.outerController.position;
        final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
        outer.jumpTo(outer.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(bodies.length, 2);
        expect(bodies.map((ScrollPosition p) => p.pixels), <double>[0, 0]);
        _flingBallisticBody(bodies.first, -1000);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));
        expect(outer.pixels, lessThan(outer.maxScrollExtent));
        expect(bodies.map((ScrollPosition p) => p.pixels), <double>[0, 0]);
        await tester.pumpAndSettle();
      });
    }
    for (final count in <int>[1, 2]) {
      for (final start in <double>[100, 200]) {
        testWidgets('idle follows all motion after boundary crossing ($count, $start)', (
          WidgetTester tester,
        ) async {
          final key = GlobalKey<NestedScrollViewState>();
          final notifications = <ScrollDirection>[];
          await tester.pumpWidget(
            _buildBallisticGroupTestWidget(key, count: count, notifications: notifications),
          );
          final ScrollPosition outer = key.currentState!.outerController.position;
          final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
          outer.jumpTo(start);
          await tester.pumpAndSettle();
          notifications.clear();
          _flingBallisticBody(bodies.first, 1000, update: true);
          await tester.pump();
          var crossed = false;
          for (var frame = 0; frame < 400; frame += 1) {
            await tester.pump(const Duration(milliseconds: 16));
            if (bodies.any((ScrollPosition p) => p.pixels > 0)) {
              crossed = true;
            }
            final bool moving = <ScrollPosition>[
              outer,
              ...bodies,
            ].any((ScrollPosition p) => p.isScrollingNotifier.value);
            if (!moving) {
              break;
            }
            expect(
              notifications,
              isNot(contains(ScrollDirection.idle)),
              reason: 'idle during motion at frame $frame',
            );
          }
          expect(crossed, isTrue);
          expect(
            <ScrollPosition>[
              outer,
              ...bodies,
            ].every((ScrollPosition p) => !p.isScrollingNotifier.value),
            isTrue,
          );
          expect(notifications, isNotEmpty);
          expect(notifications.last, ScrollDirection.idle);
          await tester.pumpAndSettle();
        });
      }
    }
    for (final released in <bool>[false, true]) {
      testWidgets('resize preserves each independent body velocity ($released)', (
        WidgetTester tester,
      ) async {
        final key = GlobalKey<NestedScrollViewState>();
        late StateSetter rebuild;
        double height = 600;
        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return _buildBallisticGroupTestWidget(key, height: height);
            },
          ),
        );
        final ScrollPosition outer = key.currentState!.outerController.position;
        final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
        outer.jumpTo(released ? 100 : outer.maxScrollExtent);
        await tester.pumpAndSettle();
        _flingBallisticBody(bodies.first, 1000);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        expect(outer.pixels, outer.maxScrollExtent);
        final List<double> before = bodies.map((ScrollPosition p) => p.activity!.velocity).toList();
        expect((before[0] - before[1]).abs(), greaterThan(10));
        rebuild(() {
          height = 500;
        });
        await tester.pump();
        for (var i = 0; i < 2; i += 1) {
          expect(
            bodies[i].activity!.velocity,
            closeTo(before[i], .001),
            reason: 'body $i must retain its own velocity, before=$before',
          );
        }
        await tester.pumpAndSettle();
      });
    }

    for (final released in <bool>[false, true]) {
      for (final changed in <int>[0, 1]) {
        testWidgets('shrinking one body leaves peer trajectory intact ($released, $changed)', (
          WidgetTester tester,
        ) async {
          final samples = <List<double>>[];
          for (final shrink in <bool>[false, true]) {
            final key = GlobalKey<NestedScrollViewState>();
            late StateSetter rebuild;
            var short = false;
            await tester.pumpWidget(
              StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  rebuild = setState;
                  return _buildBallisticGroupTestWidget(
                    key,
                    firstItems: short && changed == 0 ? 1 : 100,
                    secondItems: short && changed == 1 ? 1 : 100,
                  );
                },
              ),
            );
            final ScrollPosition outer = key.currentState!.outerController.position;
            final List<ScrollPosition> bodies = key.currentState!.innerController.positions
                .toList();
            outer.jumpTo(released ? 100 : outer.maxScrollExtent);
            await tester.pumpAndSettle();
            _flingBallisticBody(bodies.first, 1000);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 240));
            rebuild(() {
              short = shrink;
            });
            await tester.pump();
            final sample = <double>[];
            for (var frame = 0; frame < 16; frame += 1) {
              await tester.pump(const Duration(milliseconds: 16));
              sample.addAll(<double>[
                bodies[1 - changed].pixels,
                bodies[1 - changed].activity!.velocity,
              ]);
            }
            samples.add(sample);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
          }
          for (var i = 0; i < samples[0].length; i += 1) {
            expect(samples[1][i], closeTo(samples[0][i], .001), reason: 'peer sample $i');
          }
        });
      }
    }
  });

  testWidgets('NestedScrollView keeps a scrolled body parked after another body recovers', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        physics: const ClampingScrollPhysics(),
        body: Row(
          children: <Widget>[
            for (var i = 0; i < 2; i += 1)
              Expanded(
                child: ListView.builder(
                  primary: true,
                  physics: const BouncingScrollPhysics(),
                  itemExtent: 50,
                  itemCount: 100,
                  itemBuilder: (context, index) => const SizedBox.expand(),
                ),
              ),
          ],
        ),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    outer.jumpTo(100);
    await tester.pumpAndSettle();
    bodies[0].setPixels(-50);
    bodies[1].setPixels(100);
    bodies.first
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: -3000,
            velocity: const Velocity(pixelsPerSecond: Offset(0, -3000)),
          ),
        );
    await tester.pump();
    var movingHeader = false;
    double previous = bodies[1].pixels;
    for (var frame = 0; frame < 30; frame += 1) {
      await tester.pump(const Duration(milliseconds: 8));
      if (outer.pixels < outer.maxScrollExtent) {
        movingHeader = movingHeader || outer.pixels > 100;
        expect(bodies[1].pixels, 100);
      }
      expect((bodies[1].pixels - previous).abs(), lessThan(24));
      previous = bodies[1].pixels;
    }
    expect(movingHeader, isTrue);
    expect(outer.pixels, outer.maxScrollExtent);
    expect(bodies[1].pixels, greaterThan(100));
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  for (final secondStart in <double>[-50, 100]) {
    testWidgets(
      'NestedScrollView releases waiting bodies when recovered header physics returns null ($secondStart)',
      (WidgetTester tester) async {
        final key = GlobalKey<NestedScrollViewState>();
        await tester.pumpWidget(
          _buildBallisticTestWidget(
            key,
            physics: const _NoBallisticPhysics(),
            body: Row(
              children: <Widget>[
                for (var i = 0; i < 2; i += 1)
                  Expanded(
                    child: ListView.builder(
                      primary: true,
                      physics: const BouncingScrollPhysics(),
                      itemExtent: 50,
                      itemCount: 100,
                      itemBuilder: (context, index) => const SizedBox.expand(),
                    ),
                  ),
              ],
            ),
          ),
        );
        final ScrollPosition outer = key.currentState!.outerController.position;
        final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
        outer.jumpTo(100);
        await tester.pumpAndSettle();
        bodies[0].setPixels(-50);
        bodies[1].setPixels(secondStart);
        bodies.first
            .drag(DragStartDetails(), () {})
            .end(
              DragEndDetails(
                primaryVelocity: -3000,
                velocity: const Velocity(pixelsPerSecond: Offset(0, -3000)),
              ),
            );
        await tester.pump();
        double previous = bodies[1].pixels;
        await tester.pump(const Duration(milliseconds: 1));
        expect(bodies[0].pixels, lessThan(0));
        if (secondStart > 0) {
          expect(bodies[1].pixels, secondStart);
        }
        for (var frame = 0; frame < 30; frame += 1) {
          await tester.pump(const Duration(milliseconds: 8));
          expect(outer.pixels, 100);
          expect((bodies[1].pixels - previous).abs(), lessThan(24));
          previous = bodies[1].pixels;
        }
        expect(outer.pixels, 100);
        expect(bodies[0].pixels, greaterThan(0));
        expect(bodies[1].pixels, greaterThan(secondStart < 0 ? 0 : secondStart));
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('NestedScrollView allows taps while multiple bodies spring back', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    var taps = 0;
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        body: Row(
          children: <Widget>[
            for (var body = 0; body < 2; body += 1)
              Expanded(
                child: ListView.builder(
                  primary: true,
                  physics: const BouncingScrollPhysics(),
                  itemExtent: 100,
                  itemCount: 20,
                  itemBuilder: (context, index) => GestureDetector(
                    key: ValueKey<String>('body-$body-item-$index'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      taps += 1;
                    },
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    for (final body in bodies) {
      body.setPixels(-50);
    }
    bodies.first.drag(DragStartDetails(), () {}).end(DragEndDetails(primaryVelocity: 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    await tester.tap(find.byKey(const ValueKey<String>('body-0-item-0')));
    expect(taps, 1);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  for (final multiple in <bool>[false, true]) {
    for (final velocity in <double>[-1000, 0, 1000]) {
      testWidgets('NestedScrollView moves the body when header physics returns null '
          '($multiple, $velocity)', (WidgetTester tester) async {
        final key = GlobalKey<NestedScrollViewState>();
        Widget body() => ListView.builder(
          primary: true,
          physics: const BouncingScrollPhysics(),
          itemExtent: 50,
          itemCount: 100,
          itemBuilder: (context, index) => const SizedBox.expand(),
        );
        await tester.pumpWidget(
          _buildBallisticTestWidget(
            key,
            physics: const _NoBallisticPhysics(),
            body: multiple
                ? Row(
                    children: <Widget>[
                      Expanded(child: body()),
                      Expanded(child: body()),
                    ],
                  )
                : body(),
          ),
        );
        final ScrollPosition outer = key.currentState!.outerController.position;
        final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
        outer.jumpTo(100);
        await tester.pumpAndSettle();
        for (final body in bodies) {
          body.setPixels(velocity == 0 ? -50 : 100);
        }
        final expected = <Simulation>[
          for (final body in bodies) body.physics.createBallisticSimulation(body, velocity)!,
        ];
        bodies.first
            .drag(DragStartDetails(), () {})
            .end(
              DragEndDetails(
                primaryVelocity: -velocity,
                velocity: Velocity(pixelsPerSecond: Offset(0, -velocity)),
              ),
            );
        await tester.pump();
        for (var frame = 1; frame <= 25; frame += 1) {
          await tester.pump(const Duration(milliseconds: 8));
          expect(outer.pixels, 100);
          for (var i = 0; i < bodies.length; i += 1) {
            expect(bodies[i].pixels, closeTo(expected[i].x(frame * .008), .001));
            expect(bodies[i].activity!.velocity, closeTo(expected[i].dx(frame * .008), .001));
          }
        }
        await tester.pumpAndSettle();
        expect(outer.pixels, 100);
        for (final position in <ScrollPosition>[outer, ...bodies]) {
          expect(position.activity, isA<IdleScrollActivity>());
          expect(position.outOfRange, isFalse);
        }
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.binding.hasScheduledFrame, isFalse);
        expect(tester.takeException(), isNull);
      });
    }

    for (final below in <bool>[false, true]) {
      testWidgets('NestedScrollView transfers the velocity of an inward spring '
          '($multiple, $below)', (WidgetTester tester) async {
        final key = GlobalKey<NestedScrollViewState>();
        Widget body() => SizedBox(
          height: 300,
          child: ListView.builder(
            primary: true,
            physics: const BouncingScrollPhysics(),
            itemExtent: 50,
            itemCount: 10,
            itemBuilder: (context, index) => const SizedBox.expand(),
          ),
        );
        await tester.pumpWidget(
          _buildBallisticTestWidget(
            key,
            physics: const ClampingScrollPhysics(),
            body: Align(
              alignment: Alignment.topCenter,
              child: multiple
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(child: body()),
                        Expanded(child: body()),
                      ],
                    )
                  : body(),
            ),
          ),
        );
        final ScrollPosition outer = key.currentState!.outerController.position;
        final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
        outer.jumpTo(100);
        await tester.pumpAndSettle();
        final double edge = below ? bodies.first.minScrollExtent : bodies.first.maxScrollExtent;
        for (final body in bodies) {
          body.setPixels(edge + (below ? -50 : 50));
        }
        final double velocity = below ? 3000 : -3000;
        final ScrollMetrics metrics = outer.copyWith(
          pixels: 100 + bodies.first.pixels,
          minScrollExtent: 100,
          maxScrollExtent: 100 + bodies.first.maxScrollExtent,
        );
        Simulation recovery() => bodies.first.physics.createBallisticSimulation(metrics, velocity)!;
        final Simulation probe = recovery();
        var crossing = 0.0;
        while ((probe.x(crossing) - 100 - edge) * velocity < 0) {
          crossing += .000001;
          expect(crossing, lessThan(1));
        }
        final double boundaryVelocity = probe.dx(crossing);
        final ScrollPhysics incomingPhysics = below ? outer.physics : bodies.first.physics;
        final Simulation incoming = incomingPhysics.createBallisticSimulation(
          metrics.copyWith(
            pixels: 100 + edge,
            minScrollExtent: 0,
            maxScrollExtent: outer.maxScrollExtent + bodies.first.maxScrollExtent,
          ),
          boundaryVelocity,
        )!;
        final Simulation before = recovery();
        bodies.first
            .drag(DragStartDetails(), () {})
            .end(
              DragEndDetails(
                primaryVelocity: -velocity,
                velocity: Velocity(pixelsPerSecond: Offset(0, -velocity)),
              ),
            );
        await tester.pump();
        var crossed = false;
        for (var frame = 1; frame <= 5; frame += 1) {
          final double time = frame * .008;
          await tester.pump(const Duration(milliseconds: 8));
          final bool after = time >= crossing;
          crossed = crossed || after;
          final double expected = after ? incoming.x(time - crossing) : before.x(time);
          final double speed = after ? incoming.dx(time - crossing) : before.dx(time);
          expect(outer.pixels, closeTo(after && below ? expected : 100, .01));
          for (final body in bodies) {
            expect(outer.pixels + body.pixels, closeTo(expected, .01));
            if (after && below) {
              expect(body.pixels, 0);
            } else {
              expect(body.activity!.velocity, closeTo(speed, .1));
            }
          }
          if (after && below) {
            expect(outer.activity!.velocity, closeTo(speed, .1));
          }
        }
        expect(crossed, isTrue);
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.binding.hasScheduledFrame, isFalse);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final header in <double>[0, 100, 200]) {
    for (final below in <bool>[true, false]) {
      for (final velocity in <double>[-1000, 1000]) {
        for (final multiple in <bool>[false, true]) {
          testWidgets(
            'NestedScrollView overscroll release stays continuous ($header, $below, $velocity, $multiple)',
            (WidgetTester tester) async {
              final key = GlobalKey<NestedScrollViewState>();
              Widget body(ScrollPhysics physics) => ListView.builder(
                primary: true,
                physics: physics,
                itemExtent: 50,
                itemCount: 100,
                itemBuilder: (context, index) => const SizedBox.expand(),
              );
              await tester.pumpWidget(
                _buildBallisticTestWidget(
                  key,
                  physics: const ClampingScrollPhysics(),
                  body: multiple
                      ? Row(
                          children: <Widget>[
                            Expanded(child: body(const BouncingScrollPhysics())),
                            Expanded(child: body(const ClampingScrollPhysics())),
                          ],
                        )
                      : body(const BouncingScrollPhysics()),
                ),
              );
              final ScrollPosition outer = key.currentState!.outerController.position;
              final List<ScrollPosition> bodies = key.currentState!.innerController.positions
                  .toList();
              outer.jumpTo(header);
              await tester.pumpAndSettle();
              bodies.first.setPixels(below ? -50 : bodies.first.maxScrollExtent + 50);
              if (multiple) {
                bodies.last.setPixels(below ? 100 : bodies.last.maxScrollExtent);
              }
              final starts = <double>[outer.pixels, ...bodies.map((body) => body.pixels)];
              final Drag drag = bodies.first.drag(DragStartDetails(), () {});
              drag.end(
                DragEndDetails(
                  primaryVelocity: -velocity,
                  velocity: Velocity(pixelsPerSecond: Offset(0, -velocity)),
                ),
              );
              await tester.pump();
              expect(<double>[outer.pixels, ...bodies.map((body) => body.pixels)], starts);
              await tester.pump(const Duration(milliseconds: 1));
              final positions = <ScrollPosition>[outer, ...bodies];
              for (var i = 0; i < positions.length; i += 1) {
                expect((positions[i].pixels - starts[i]).abs(), lessThan(2));
              }
              await tester.pumpAndSettle();
              for (final position in positions) {
                expect(position.outOfRange, isFalse);
                expect(position.isScrollingNotifier.value, isFalse);
              }
              expect(tester.binding.transientCallbackCount, 0);
              expect(tester.binding.hasScheduledFrame, isFalse);
              expect(tester.takeException(), isNull);
            },
          );
        }
      }
    }
  }

  testWidgets(
    'NestedScrollView continues a forward fling from a fractional header offset',
    (WidgetTester tester) async {
      final key = GlobalKey<NestedScrollViewState>();
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_buildBallisticTestWidget(key, headerExtent: 400));
      await tester.dragFrom(const Offset(200, 650), const Offset(0, -210.8));
      await tester.pumpAndSettle();
      await tester.flingFrom(const Offset(200, 500), const Offset(0, -80), 1000);
      await tester.pump();

      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      expect(outer.pixels, moreOrLessEquals(290.8));
      expect(inner.pixels, 0);
      for (var frame = 0; frame < 100; frame += 1) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(outer.pixels, moreOrLessEquals(outer.maxScrollExtent));
      expect(
        inner.pixels,
        greaterThan(50),
        reason: 'The body must receive the remaining fling after the header collapses.',
      );
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('NestedScrollView collapses the header before moving a scrolled body', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        physics: const BouncingScrollPhysics(),
        bodyPhysics: const BouncingScrollPhysics(),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    outer.jumpTo(100);
    await tester.pumpAndSettle();
    inner.setPixels(100);
    inner
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: -1000,
            velocity: const Velocity(pixelsPerSecond: Offset(0, -1000)),
          ),
        );
    await tester.pump();
    var crossed = false;
    for (var frame = 0; frame < 30; frame += 1) {
      await tester.pump(const Duration(milliseconds: 8));
      if (outer.pixels < outer.maxScrollExtent) {
        expect(inner.pixels, 100);
      } else {
        crossed = true;
        expect(inner.pixels, greaterThan(100));
      }
    }
    expect(crossed, isTrue);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  for (final multiple in <bool>[false, true]) {
    testWidgets(
      'NestedScrollView preserves a body layout correction during header motion ($multiple)',
      (WidgetTester tester) async {
        final key = GlobalKey<NestedScrollViewState>();
        late StateSetter rebuild;
        var itemCount = 100;
        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return _buildBallisticTestWidget(
                key,
                physics: const BouncingScrollPhysics(),
                body: Row(
                  children: <Widget>[
                    for (var i = 0; i < (multiple ? 2 : 1); i += 1)
                      Expanded(
                        child: ListView.builder(
                          primary: true,
                          physics: const BouncingScrollPhysics(),
                          itemExtent: 50,
                          itemCount: i == 0 ? itemCount : 100,
                          itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        );
        final ScrollPosition outer = key.currentState!.outerController.position;
        final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
        outer.jumpTo(100);
        await tester.pumpAndSettle();
        for (final body in bodies) {
          body.setPixels(100);
        }
        _flingBallisticBody(bodies.first, 1000);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(outer.pixels, inExclusiveRange(100, 200));
        expect(bodies.first.pixels, 100);
        rebuild(() {
          itemCount = 11;
        });
        await tester.pump();
        final double correctedOffset = bodies.first.pixels;
        expect(correctedOffset, lessThan(100));
        expect(bodies.first.outOfRange, isFalse);
        await tester.pump(const Duration(milliseconds: 16));
        expect(outer.pixels, inExclusiveRange(100, 200));
        expect(
          bodies.first.pixels,
          lessThanOrEqualTo(correctedOffset),
          reason: 'The trajectory must not restore the body offset from before layout.',
        );
        await tester.pumpAndSettle();
        expect(bodies.first.outOfRange, isFalse);
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final multiple in <bool>[false, true]) {
    for (final replaceOuter in <bool>[false, true]) {
      for (final velocity in <double>[-1000, 1000]) {
        testWidgets('NestedScrollView keeps motion when physics is replaced '
            '($multiple, $replaceOuter, $velocity)', (WidgetTester tester) async {
          final key = GlobalKey<NestedScrollViewState>();
          late StateSetter rebuild;
          var replaced = false;
          await tester.pumpWidget(
            StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                rebuild = setState;
                final ScrollPhysics outerPhysics = replaced && replaceOuter
                    ? const ClampingScrollPhysics()
                    : const BouncingScrollPhysics();
                final ScrollPhysics innerPhysics = replaced && !replaceOuter
                    ? const ClampingScrollPhysics()
                    : const BouncingScrollPhysics();
                Widget body() => ListView.builder(
                  primary: true,
                  physics: innerPhysics,
                  itemExtent: 50,
                  itemCount: 100,
                  itemBuilder: (context, index) => const SizedBox.expand(),
                );
                return _buildBallisticTestWidget(
                  key,
                  physics: outerPhysics,
                  body: multiple
                      ? Row(
                          children: <Widget>[
                            Expanded(child: body()),
                            Expanded(child: body()),
                          ],
                        )
                      : body(),
                );
              },
            ),
          );
          ScrollPosition outer = key.currentState!.outerController.position;
          List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
          outer.jumpTo(velocity > 0 ? 100 : 200);
          await tester.pumpAndSettle();
          for (final body in bodies) {
            body.setPixels(100);
          }
          bodies.first
              .drag(DragStartDetails(), () {})
              .end(
                DragEndDetails(
                  primaryVelocity: -velocity,
                  velocity: Velocity(pixelsPerSecond: Offset(0, -velocity)),
                ),
              );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 32));
          final ScrollPosition previous = replaceOuter ? outer : bodies.first;
          final offsets = <double>[outer.pixels, ...bodies.map((body) => body.pixels)];
          final double before = outer.pixels + bodies.first.pixels;
          rebuild(() {
            replaced = true;
          });
          await tester.pump();
          outer = key.currentState!.outerController.position;
          bodies = key.currentState!.innerController.positions.toList();
          expect(identical(previous, replaceOuter ? outer : bodies.first), isFalse);
          expect(<double>[outer.pixels, ...bodies.map((body) => body.pixels)], offsets);
          await tester.pump(const Duration(milliseconds: 1));
          final double after = outer.pixels + bodies.first.pixels;
          expect((after - before) * velocity, greaterThan(0));
          expect((after - before).abs(), lessThan(2));
          await tester.pumpAndSettle();
          for (final position in <ScrollPosition>[outer, ...bodies]) {
            expect(position.isScrollingNotifier.value, isFalse);
            expect(position.outOfRange, isFalse);
          }
          expect(tester.binding.transientCallbackCount, 0);
          expect(tester.binding.hasScheduledFrame, isFalse);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final outerPhysics in <ScrollPhysics>[
    const ClampingScrollPhysics(),
    const BouncingScrollPhysics(),
  ]) {
    for (final below in <bool>[true, false]) {
      for (final velocity in <double>[-1000, 0, 1000]) {
        testWidgets('NestedScrollView springs back from an overscroll release '
            '($outerPhysics, below: $below, velocity: $velocity)', (WidgetTester tester) async {
          final key = GlobalKey<NestedScrollViewState>();
          await tester.pumpWidget(
            _buildBallisticTestWidget(
              key,
              physics: outerPhysics,
              bodyPhysics: const BouncingScrollPhysics(),
            ),
          );
          final ScrollPosition outer = key.currentState!.outerController.position;
          final ScrollPosition inner = key.currentState!.innerController.position;
          outer.jumpTo(below ? outer.minScrollExtent : outer.maxScrollExtent);
          await tester.pumpAndSettle();
          final double header = outer.pixels;
          final double edge = below ? inner.minScrollExtent : inner.maxScrollExtent;
          final double start = edge + (below ? -50 : 50);
          inner.setPixels(start);
          final Simulation expected = inner.physics.createBallisticSimulation(inner, velocity)!;
          final Drag drag = inner.drag(DragStartDetails(), () {});
          drag.end(
            DragEndDetails(
              primaryVelocity: -velocity,
              velocity: Velocity(pixelsPerSecond: Offset(0, -velocity)),
            ),
          );
          await tester.pump();
          expect(outer.pixels, header);
          expect(inner.pixels, start);
          // These releases return to the same edge without crossing it. In
          // particular, a zero-velocity release must still run the spring.
          for (var frame = 1; frame <= 25; frame += 1) {
            await tester.pump(const Duration(milliseconds: 8));
            expect(outer.pixels, header);
            expect(inner.pixels, closeTo(expected.x(frame * .008), .001));
            expect(inner.activity!.velocity, closeTo(expected.dx(frame * .008), .001));
          }
          await tester.pumpAndSettle();
          expect(inner.pixels, edge);
          for (final position in <ScrollPosition>[outer, inner]) {
            expect(position.activity, isA<IdleScrollActivity>());
            expect(position.isScrollingNotifier.value, isFalse);
          }
          expect(tester.binding.transientCallbackCount, 0);
          expect(tester.binding.hasScheduledFrame, isFalse);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final below in <bool>[true, false]) {
    testWidgets('NestedScrollView keeps a partial header fixed during spring-back ($below)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const ClampingScrollPhysics(),
          bodyPhysics: const BouncingScrollPhysics(),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      outer.jumpTo(100);
      await tester.pumpAndSettle();
      final double edge = below ? inner.minScrollExtent : inner.maxScrollExtent;
      inner.setPixels(edge + (below ? -50 : 50));
      final Simulation expected = inner.physics.createBallisticSimulation(inner, 0)!;
      final Drag drag = inner.drag(DragStartDetails(), () {});
      drag.end(DragEndDetails(primaryVelocity: 0));
      await tester.pump();
      expect(outer.pixels, 100);
      expect(inner.pixels, edge + (below ? -50 : 50));
      for (var frame = 1; frame <= 25; frame += 1) {
        await tester.pump(const Duration(milliseconds: 8));
        expect(outer.pixels, 100);
        expect(inner.pixels, closeTo(expected.x(frame * .008), .001));
        expect(inner.activity!.velocity, closeTo(expected.dx(frame * .008), .001));
      }
      await tester.pumpAndSettle();
      expect(inner.pixels, edge);
      expect(outer.pixels, 100);
      expect(inner.activity, isA<IdleScrollActivity>());
      expect(outer.activity, isA<IdleScrollActivity>());
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  for (final multiple in <bool>[false, true]) {
    testWidgets('NestedScrollView preserves overscroll on a reverse release ($multiple)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      Widget body(ScrollPhysics physics) => ListView.builder(
        primary: true,
        physics: physics,
        itemExtent: 50,
        itemCount: 100,
        itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
      );
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const ClampingScrollPhysics(),
          body: multiple
              ? Row(
                  children: <Widget>[
                    Expanded(child: body(const BouncingScrollPhysics())),
                    Expanded(child: body(const ClampingScrollPhysics())),
                  ],
                )
              : body(const BouncingScrollPhysics()),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(100);
      await tester.pumpAndSettle();
      bodies.first.setPixels(-50);
      if (multiple) {
        bodies.last.setPixels(100);
      }
      final starts = <double>[100, -50, if (multiple) 100];
      final Drag drag = bodies.first.drag(DragStartDetails(), () {});
      drag.end(
        DragEndDetails(
          primaryVelocity: 1000,
          velocity: const Velocity(pixelsPerSecond: Offset(0, 1000)),
        ),
      );
      await tester.pump();
      expect(<double>[outer.pixels, ...bodies.map((body) => body.pixels)], starts);
      await tester.pump(const Duration(milliseconds: 1));
      final positions = <ScrollPosition>[outer, ...bodies];
      // No redistribution of the existing overscroll to the header at t=0.
      // At this speed, one millisecond of motion is less than two pixels.
      for (var i = 0; i < positions.length; i += 1) {
        expect((positions[i].pixels - starts[i]).abs(), lessThan(2));
      }
      await tester.pumpAndSettle();
      for (final position in positions) {
        expect(position.outOfRange, isFalse);
        expect(position.activity, isA<IdleScrollActivity>());
      }
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('NestedScrollView leaves an in-range zero-velocity release idle ($multiple)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      Widget body(ScrollPhysics physics) => ListView.builder(
        primary: true,
        physics: physics,
        itemExtent: 50,
        itemCount: 100,
        itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
      );
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          body: multiple
              ? Row(
                  children: <Widget>[
                    Expanded(child: body(const BouncingScrollPhysics())),
                    Expanded(child: body(const ClampingScrollPhysics())),
                  ],
                )
              : body(const BouncingScrollPhysics()),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(100);
      await tester.pumpAndSettle();
      for (final body in bodies) {
        body.setPixels(100);
      }
      final Drag drag = bodies.first.drag(DragStartDetails(), () {});
      drag.end(DragEndDetails(primaryVelocity: 0));
      for (final position in <ScrollPosition>[outer, ...bodies]) {
        expect(position.activity, isA<IdleScrollActivity>());
      }
      await tester.pumpAndSettle();
      for (final position in <ScrollPosition>[outer, ...bodies]) {
        expect(position.pixels, 100);
        expect(position.isScrollingNotifier.value, isFalse);
      }
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  for (final newExtent in <double>[150, 250]) {
    for (final scenario in <String>['clamping', 'mixed', 'parked', 'stopped']) {
      testWidgets(
        'NestedScrollView retains waiting body motion after header resize ($scenario, $newExtent)',
        (WidgetTester tester) async {
          final key = GlobalKey<NestedScrollViewState>();
          late StateSetter rebuild;
          double extent = 200;
          await tester.pumpWidget(
            StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                rebuild = setState;
                return _buildBallisticTestWidget(
                  key,
                  headerExtent: extent,
                  body: Row(
                    children: <Widget>[
                      for (int i = 0; i < 2; i += 1)
                        Expanded(
                          child: ListView.builder(
                            primary: true,
                            physics: i == 0 || scenario == 'clamping'
                                ? const ClampingScrollPhysics()
                                : const BouncingScrollPhysics(),
                            itemExtent: 50,
                            itemCount: 100,
                            itemBuilder: (BuildContext context, int index) =>
                                const SizedBox.expand(),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          );
          final ScrollPosition outer = key.currentState!.outerController.position;
          final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
          outer.jumpTo(200);
          bodies[0].setPixels(
            scenario == 'parked'
                ? 99
                : scenario == 'stopped'
                ? 1000
                : 100,
          );
          bodies[1].setPixels(
            scenario == 'parked'
                ? 100
                : scenario == 'stopped'
                ? 400
                : 150,
          );
          bodies[1]
              .drag(DragStartDetails(), () {})
              .end(
                DragEndDetails(
                  primaryVelocity: 1000,
                  velocity: const Velocity(pixelsPerSecond: Offset(0, 1000)),
                ),
              );
          await tester.pump();
          await tester.pump(
            Duration(
              milliseconds: scenario == 'parked'
                  ? 112
                  : scenario == 'stopped'
                  ? 700
                  : 64,
            ),
          );
          final List<double> pixels = bodies.map((body) => body.pixels).toList();
          final List<double> velocities = bodies.map((body) => body.activity!.velocity).toList();
          if (scenario == 'parked') {
            expect(pixels[0], greaterThan(0));
            expect(pixels[1], 0);
          } else if (scenario == 'stopped') {
            expect(velocities[0], 0);
            expect(pixels[0], greaterThan(0));
            expect(velocities[1], lessThan(0));
            expect(pixels[1], greaterThan(0));
          }
          rebuild(() {
            extent = newExtent;
          });
          await tester.pump();
          final double waitingOuter = outer.pixels;
          expect(bodies.map((body) => body.pixels), pixels);
          final expected = <Simulation?>[
            for (int i = 0; i < bodies.length; i += 1)
              bodies[i].physics.createBallisticSimulation(
                outer.copyWith(
                  pixels: waitingOuter + pixels[i],
                  maxScrollExtent: outer.maxScrollExtent + bodies[i].maxScrollExtent,
                ),
                velocities[i],
              ),
          ];
          await tester.pump(const Duration(milliseconds: 1));
          for (var i = 0; i < bodies.length; i += 1) {
            if ((scenario == 'parked' && i == 1) || (scenario == 'stopped' && i == 0)) {
              expect(bodies[i].pixels, pixels[i]);
            } else {
              expect(bodies[i].pixels, lessThan(pixels[i]));
              expect(bodies[i].pixels, closeTo(expected[i]!.x(.001) - waitingOuter, .001));
              expect(bodies[i].activity!.velocity, closeTo(expected[i]!.dx(.001), .001));
            }
          }
          if (scenario == 'parked') {
            // The moving body's own restarted velocity must drive the handoff,
            // not the parked body's stored velocity or the header's zero.
            Simulation lastBody() => bodies[0].physics.createBallisticSimulation(
              outer.copyWith(
                pixels: waitingOuter + pixels[0],
                maxScrollExtent: outer.maxScrollExtent + bodies[0].maxScrollExtent,
              ),
              velocities[0],
            )!;
            double low = 0;
            var high = .1;
            for (var i = 0; i < 50; i += 1) {
              final double mid = (low + high) / 2;
              if (lastBody().x(mid) > waitingOuter) {
                low = mid;
              } else {
                high = mid;
              }
            }
            final double arrival = (low + high) / 2;
            final Simulation header = outer.physics.createBallisticSimulation(
              outer.copyWith(
                pixels: waitingOuter,
                maxScrollExtent: outer.maxScrollExtent + bodies[0].maxScrollExtent,
              ),
              lastBody().dx(arrival),
            )!;
            await tester.pump(const Duration(milliseconds: 15));
            expect(outer.pixels, closeTo(header.x(.016 - arrival), .001));
            expect(outer.activity!.velocity, closeTo(header.dx(.016 - arrival), .001));
            expect(bodies.map((body) => body.pixels), <double>[0, 0]);
          }
          for (var frame = 0; frame < 150; frame += 1) {
            await tester.pump(const Duration(milliseconds: 16));
            if (bodies.any((body) => body.pixels > body.minScrollExtent + .001)) {
              expect(outer.pixels, waitingOuter);
            }
            if (outer.pixels > outer.minScrollExtent + .001) {
              expect(bodies.every((body) => body.pixels >= body.minScrollExtent - .001), isTrue);
            }
          }
          await tester.pumpAndSettle();
          expect(outer.isScrollingNotifier.value, isFalse);
          expect(bodies.every((body) => !body.isScrollingNotifier.value), isTrue);
        },
      );
    }
  }

  testWidgets('NestedScrollView collapses the header before moving multiple bodies', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        body: Row(
          children: <Widget>[
            for (final ScrollPhysics physics in <ScrollPhysics>[
              const ClampingScrollPhysics(),
              const BouncingScrollPhysics(),
            ])
              Expanded(
                child: ListView.builder(
                  primary: true,
                  physics: physics,
                  itemExtent: 50,
                  itemCount: 100,
                  itemBuilder: (context, index) => const SizedBox.expand(),
                ),
              ),
          ],
        ),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    outer.jumpTo(100);
    bodies[0].setPixels(0);
    bodies[1].setPixels(100);
    bodies[0]
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: -1000,
            velocity: const Velocity(pixelsPerSecond: Offset(0, -1000)),
          ),
        );
    await tester.pump();
    for (var frame = 0; frame < 30; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      if (outer.pixels < outer.maxScrollExtent) {
        expect(bodies.map((body) => body.pixels), <double>[0, 100]);
      }
    }
    expect(outer.pixels, outer.maxScrollExtent);
    expect(bodies[0].pixels, greaterThan(0));
    expect(bodies[1].pixels, greaterThan(100));
    await tester.pumpAndSettle();
  });

  testWidgets('NestedScrollView passes the actual combined offset and range', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final received = <ScrollMetrics>[];
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        physics: _RecordingBallisticPhysics(received),
        bodyPhysics: _RecordingBallisticPhysics(received),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    outer.jumpTo(100);
    inner.setPixels(100);
    await tester.pump();
    expect(outer.maxScrollExtent, 200);
    // Force all fixed-extent items to contribute their known total extent.
    final double expectedMax =
        outer.maxScrollExtent + inner.maxScrollExtent - inner.minScrollExtent;
    received.clear();
    inner
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: -1000,
            velocity: const Velocity(pixelsPerSecond: Offset(0, -1000)),
          ),
        );
    expect(received, isNotEmpty);
    expect(received.first.pixels, 200);
    expect(received.first.minScrollExtent, 0);
    expect(received.first.maxScrollExtent, expectedMax);
    expect(received.first.viewportDimension, outer.viewportDimension);
    expect(received.first.axisDirection, outer.axisDirection);
    expect(received.first.devicePixelRatio, 1);
    await tester.pumpAndSettle();
  });

  const removeAt = 64;
  const removed = 1;
  testWidgets('NestedScrollView removes flinging bodies ($removed at $removeAt ms)', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    late StateSetter rebuild;
    var remove = false;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _buildBallisticTestWidget(
            key,
            physics: const BouncingScrollPhysics(),
            body: Row(
              children: <Widget>[
                for (int i = 0; i < 2; i += 1)
                  if (!remove || (removed != i && removed != 2))
                    Expanded(
                      key: ValueKey<int>(i),
                      child: ListView.builder(
                        primary: true,
                        physics: i == 0
                            ? const ClampingScrollPhysics()
                            : const BouncingScrollPhysics(),
                        itemExtent: 50,
                        itemCount: 100,
                        itemBuilder: (context, index) => const SizedBox.expand(),
                      ),
                    ),
              ],
            ),
          );
        },
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    outer.jumpTo(200);
    bodies[0].setPixels(99);
    bodies[1].setPixels(100);
    bodies[1]
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: 1000,
            velocity: const Velocity(pixelsPerSecond: Offset(0, 1000)),
          ),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: removeAt));
    final double before = outer.pixels;
    rebuild(() {
      remove = true;
    });
    await tester.pump();
    expect(outer.pixels, closeTo(before, .001));
    await tester.pump(const Duration(milliseconds: 160));
    expect(outer.pixels, lessThan(before));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.binding.transientCallbackCount, 0);
  });

  for (final firstOffset in <double>[0, 99, 1000]) {
    testWidgets('NestedScrollView waits for every body before expanding (first: $firstOffset)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const BouncingScrollPhysics(),
          body: Row(
            children: <Widget>[
              for (final ScrollPhysics physics in <ScrollPhysics>[
                const ClampingScrollPhysics(),
                const BouncingScrollPhysics(),
              ])
                Expanded(
                  child: ListView.builder(
                    primary: true,
                    physics: physics,
                    itemExtent: 50,
                    itemCount: 100,
                    itemBuilder: (context, index) => const SizedBox.expand(),
                  ),
                ),
            ],
          ),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
      outer.jumpTo(outer.maxScrollExtent);
      bodies[0].setPixels(firstOffset);
      bodies[1].setPixels(100);
      bodies[1]
          .drag(DragStartDetails(), () {})
          .end(
            DragEndDetails(
              primaryVelocity: 1000,
              velocity: const Velocity(pixelsPerSecond: Offset(0, 1000)),
            ),
          );
      await tester.pump();
      var headerMoved = false;
      var earlyBodyWaited = false;
      for (var frame = 0; frame < 120; frame += 1) {
        await tester.pump(const Duration(milliseconds: 16));
        if (bodies.any((body) => body.pixels > body.minScrollExtent + .001)) {
          expect(outer.pixels, closeTo(outer.maxScrollExtent, .001));
        }
        if (outer.pixels > outer.minScrollExtent + .001) {
          for (final body in bodies) {
            expect(body.pixels, greaterThanOrEqualTo(body.minScrollExtent - .001));
          }
        }
        headerMoved |= outer.pixels < outer.maxScrollExtent - .001;
        earlyBodyWaited |=
            bodies[1].pixels == bodies[1].minScrollExtent &&
            bodies[0].pixels > bodies[0].minScrollExtent;
      }
      expect(headerMoved, firstOffset < 1000);
      if (firstOffset > 0) {
        expect(earlyBodyWaited, isTrue);
      }
      await tester.pumpAndSettle();
      expect(outer.isScrollingNotifier.value, isFalse);
      expect(bodies.every((body) => !body.isScrollingNotifier.value), isTrue);
    });
  }

  testWidgets('NestedScrollView inherits the last body boundary velocity', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        physics: const BouncingScrollPhysics(),
        body: Row(
          children: <Widget>[
            for (final ScrollPhysics physics in <ScrollPhysics>[
              const ClampingScrollPhysics(),
              const BouncingScrollPhysics(),
            ])
              Expanded(
                child: ListView.builder(
                  primary: true,
                  physics: physics,
                  itemExtent: 50,
                  itemCount: 100,
                  itemBuilder: (context, index) => const SizedBox.expand(),
                ),
              ),
          ],
        ),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    outer.jumpTo(200);
    bodies[0].setPixels(99);
    bodies[1].setPixels(100);
    final ScrollMetrics combined = outer.copyWith(
      pixels: 299,
      maxScrollExtent: 200 + bodies[0].maxScrollExtent,
    );
    Simulation body() => const ClampingScrollPhysics().createBallisticSimulation(combined, -1000)!;
    double low = 0;
    var high = .2;
    for (var i = 0; i < 50; i += 1) {
      final double mid = (low + high) / 2;
      if (body().x(mid) > 200) {
        low = mid;
      } else {
        high = mid;
      }
    }
    final double arrival = (low + high) / 2;
    final Simulation header = const BouncingScrollPhysics().createBallisticSimulation(
      combined.copyWith(pixels: 200),
      body().dx(arrival),
    )!;
    bodies[1]
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: 1000,
            velocity: const Velocity(pixelsPerSecond: Offset(0, 1000)),
          ),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 144));
    expect(outer.pixels, closeTo(header.x(.144 - arrival), .001));
    expect(
      outer.activity!.velocity,
      closeTo(header.dx(.144 - arrival), .001),
      reason: 'outer: ${outer.activity}; bodies: ${bodies.map((body) => body.activity)}',
    );
    expect(bodies.map((body) => body.pixels), <double>[0, 0]);
    await tester.pumpAndSettle();
  });

  const seconds = 10;
  testWidgets('NestedScrollView bounds reads while waiting for a body ($seconds seconds)', (
    WidgetTester tester,
  ) async {
    final queries = <double>[];
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        bodyPhysics: _TimedPhysics(60, queries: queries),
        body: ListView.builder(
          physics: _TimedPhysics(60, queries: queries),
          itemExtent: 50,
          itemCount: 1000,
          itemBuilder: (context, index) => const SizedBox.expand(),
        ),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    outer.jumpTo(outer.maxScrollExtent);
    inner.setPixels(10000);
    inner
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: 100,
            velocity: const Velocity(pixelsPerSecond: Offset(0, 100)),
          ),
        );
    await tester.pump();
    queries.clear();
    await tester.pump(const Duration(seconds: seconds));
    expect(inner.pixels, closeTo(10000 - 100.0 * seconds, .001));
    expect(outer.pixels, outer.maxScrollExtent);
    expect(queries.length, lessThanOrEqualTo(20));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('A reverse fling keeps matching physics across the body to header handoff', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    const physics = _TimedPhysics(0.3, velocityFactor: 0.5);
    await tester.pumpWidget(_buildBallisticTestWidget(key, physics: physics, bodyPhysics: physics));
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    inner.jumpTo(50);
    _flingBallisticBody(inner, -1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    // At 500 px/s the first 50 pixels drain the body and the next 25 open
    // the header. Restarting the same physics would halve the speed again.
    expect(inner.pixels, inner.minScrollExtent);
    expect(outer.pixels, outer.maxScrollExtent - 25);
    expect(outer.activity!.velocity, -500);
    await tester.pumpAndSettle();
  });

  testWidgets('NestedScrollView carries boundary velocity through a long frame', (
    WidgetTester tester,
  ) async {
    final queries = <double>[];
    final simulations = <Simulation>[];
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        bodyPhysics: _TimedPhysics(60, queries: queries, simulations: simulations),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    outer.jumpTo(outer.maxScrollExtent);
    inner.setPixels(100);
    final Simulation reference = const ClampingScrollPhysics().createBallisticSimulation(
      outer.copyWith(
        pixels: outer.maxScrollExtent,
        maxScrollExtent: outer.maxScrollExtent + inner.maxScrollExtent,
      ),
      -100,
    )!;
    inner
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: 100,
            velocity: const Velocity(pixelsPerSecond: Offset(0, 100)),
          ),
        );
    await tester.pump();
    queries.clear();
    simulations.clear();
    await tester.pump(const Duration(seconds: 10));
    expect(inner.pixels, inner.minScrollExtent);
    expect(outer.pixels, closeTo(reference.x(9), .001));
    // At most 128 coarse x reads and 129 fine x/dx pairs, plus frame reads.
    expect(queries.length, lessThanOrEqualTo(400));
    // Two boundary probes and the next body candidate, regardless of how long
    // the frame took. Each _TimedSimulation also rejects backward time reads.
    expect(simulations.length, lessThanOrEqualTo(3));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final milliseconds in <int>[32, 100, 1000, 10000]) {
    testWidgets('NestedScrollView preserves spring arrival velocity over $milliseconds ms', (
      WidgetTester tester,
    ) async {
      final metrics = <ScrollMetrics>[];
      final velocities = <double>[];
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: _RecordingBallisticPhysics(metrics, velocities: velocities),
          bodyPhysics: const BouncingScrollPhysics(),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      outer.jumpTo(100);
      await tester.pumpAndSettle();
      inner.setPixels(-50);
      final Simulation reference = inner.physics.createBallisticSimulation(inner, 3000)!;
      var arrival = 0.0;
      while (reference.x(arrival) < inner.minScrollExtent) {
        arrival += .0000001;
      }
      final double expectedVelocity = reference.dx(arrival);
      inner
          .drag(DragStartDetails(), () {})
          .end(
            DragEndDetails(
              primaryVelocity: -3000,
              velocity: const Velocity(pixelsPerSecond: Offset(0, -3000)),
            ),
          );
      await tester.pump();
      metrics.clear();
      velocities.clear();
      await tester.pump(Duration(milliseconds: milliseconds));
      expect(metrics, isNotEmpty);
      expect(metrics.first.pixels, closeTo(100, .001));
      expect(velocities.first, closeTo(expectedVelocity, .1));
      await tester.pumpAndSettle();
      expect(outer.outOfRange, isFalse);
      expect(inner.outOfRange, isFalse);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  for (final useBehavior in <bool>[false, true]) {
    testWidgets('NestedScrollView clamps explicit bouncing outer (behavior: $useBehavior)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: useBehavior ? null : const BouncingScrollPhysics(),
          scrollBehavior: useBehavior
              ? const _PhysicsScrollBehavior(BouncingScrollPhysics())
              : null,
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollMetrics atStart = outer.copyWith(pixels: outer.minScrollExtent);
      expect(outer.physics.applyBoundaryConditions(atStart, outer.minScrollExtent - 10), -10);
      final ScrollMetrics atEnd = outer.copyWith(pixels: outer.maxScrollExtent);
      expect(outer.physics.applyBoundaryConditions(atEnd, outer.maxScrollExtent + 10), 10);
      expect(
        outer.physics.createBallisticSimulation(outer.copyWith(pixels: 100), 1000),
        isA<BouncingScrollSimulation>(),
      );
    });
  }

  testWidgets('NestedScrollView preserves disabled outer scrolling permissions', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(key, physics: const NeverScrollableScrollPhysics()),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    expect(outer.physics.allowUserScrolling, isFalse);
    expect(outer.physics.allowImplicitScrolling, isFalse);
  });

  testWidgets('NestedScrollView uses platform physics while clamping the header', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(_buildBallisticTestWidget(key));
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    final ScrollPhysics expected = switch (debugDefaultTargetPlatformOverride!) {
      TargetPlatform.iOS => const BouncingScrollPhysics(),
      TargetPlatform.macOS => const BouncingScrollPhysics(
        decelerationRate: ScrollDecelerationRate.fast,
      ),
      _ => const ClampingScrollPhysics(),
    };
    for (final position in <ScrollPosition>[outer, inner]) {
      final ScrollMetrics metrics = position.copyWith(
        pixels: 5000,
        minScrollExtent: 0,
        maxScrollExtent: 10000,
      );
      for (final velocity in <double>[-1000, 1000]) {
        final Simulation actual = position.physics.createBallisticSimulation(metrics, velocity)!;
        final Simulation reference = expected.createBallisticSimulation(metrics, velocity)!;
        for (final time in <double>[.016, .1, .3]) {
          expect(actual.x(time), closeTo(reference.x(time), .001));
          expect(actual.dx(time), closeTo(reference.dx(time), .001));
        }
      }
    }
    expect(
      outer.physics.applyBoundaryConditions(
        outer.copyWith(pixels: outer.minScrollExtent),
        outer.minScrollExtent - 10,
      ),
      -10,
    );
    expect(
      outer.physics.applyBoundaryConditions(
        outer.copyWith(pixels: outer.maxScrollExtent),
        outer.maxScrollExtent + 10,
      ),
      10,
    );
  }, variant: TargetPlatformVariant.all());

  testWidgets('NestedScrollView updates inherited physics during a fling', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    late StateSetter rebuild;
    var bouncing = false;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) {
          rebuild = setState;
          return _buildBallisticTestWidget(
            key,
            inheritedBehavior: _PhysicsScrollBehavior(
              bouncing ? const BouncingScrollPhysics() : const ClampingScrollPhysics(),
            ),
          );
        },
      ),
    );
    ScrollPosition outer = key.currentState!.outerController.position;
    outer.jumpTo(100);
    await tester.pumpAndSettle();
    outer
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: -1000,
            velocity: const Velocity(pixelsPerSecond: Offset(0, -1000)),
          ),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final double before = outer.pixels;
    rebuild(() {
      bouncing = true;
    });
    await tester.pump();
    outer = key.currentState!.outerController.position;
    expect(outer.pixels, before);
    expect(outer.physics.createBallisticSimulation(outer, 1000), isA<BouncingScrollSimulation>());
    final ScrollPosition inner = key.currentState!.innerController.position;
    expect(inner.physics.createBallisticSimulation(inner, 1000), isA<BouncingScrollSimulation>());
    await tester.pump(const Duration(milliseconds: 16));
    expect(outer.pixels, greaterThan(before));
    await tester.pumpAndSettle();
    expect(outer.outOfRange, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  for (final configuration in <String>[
    'inherited',
    'nested behavior',
    'explicit outer',
    'outer parent',
    'always scrollable',
    'body parent',
  ]) {
    testWidgets(
      'NestedScrollView preserves physics precedence ($configuration)',
      (WidgetTester tester) async {
        const clamping = ClampingScrollPhysics();
        const bouncing = BouncingScrollPhysics(decelerationRate: ScrollDecelerationRate.fast);
        final key = GlobalKey<NestedScrollViewState>();
        final bool inheritedBouncing =
            configuration == 'inherited' ||
            configuration == 'always scrollable' ||
            configuration == 'body parent';
        await tester.pumpWidget(
          _buildBallisticTestWidget(
            key,
            inheritedBehavior: _PhysicsScrollBehavior(inheritedBouncing ? bouncing : clamping),
            scrollBehavior: configuration == 'nested behavior' || configuration == 'explicit outer'
                ? const _PhysicsScrollBehavior(bouncing)
                : null,
            physics: switch (configuration) {
              'explicit outer' => clamping,
              'outer parent' => const ScrollPhysics(parent: bouncing),
              'always scrollable' => const AlwaysScrollableScrollPhysics(),
              _ => null,
            },
            bodyPhysics: configuration == 'body parent'
                ? const ScrollPhysics(parent: clamping)
                : null,
          ),
        );
        final ScrollPosition outer = key.currentState!.outerController.position;
        final ScrollPosition inner = key.currentState!.innerController.position;
        final ScrollPhysics expectedOuter = configuration != 'explicit outer' ? bouncing : clamping;
        final ScrollPhysics expectedInner = inheritedBouncing && configuration != 'body parent'
            ? bouncing
            : clamping;
        for (final pair in [(outer, expectedOuter), (inner, expectedInner)]) {
          final metrics = FixedScrollMetrics(
            minScrollExtent: 0.0,
            maxScrollExtent: 10000.0,
            pixels: 5000.0,
            viewportDimension: pair.$1.viewportDimension,
            axisDirection: pair.$1.axisDirection,
            devicePixelRatio: pair.$1.devicePixelRatio,
          );
          for (final velocity in <double>[-1000.0, 1000.0]) {
            final Simulation actual = pair.$1.physics.createBallisticSimulation(metrics, velocity)!;
            final Simulation expected = pair.$2.createBallisticSimulation(metrics, velocity)!;
            for (final time in <double>[.016, .1, .3]) {
              expect(actual.x(time), closeTo(expected.x(time), .001));
              expect(actual.dx(time), closeTo(expected.dx(time), .001));
            }
          }
        }
      },
      variant: const TargetPlatformVariant(<TargetPlatform>{
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );
  }

  for (final physics in <ScrollPhysics>[
    const ClampingScrollPhysics(),
    const BouncingScrollPhysics(),
  ]) {
    for (final velocity in <double>[0.0, 1000.0, -1000.0]) {
      testWidgets('NestedScrollView settles without an attached body ($physics, $velocity)', (
        WidgetTester tester,
      ) async {
        final key = GlobalKey<NestedScrollViewState>();
        await tester.pumpWidget(
          _buildBallisticTestWidget(key, physics: physics, body: const SizedBox.expand()),
        );
        expect(key.currentState!.innerController.hasClients, isFalse);
        final ScrollPosition outer = key.currentState!.outerController.position;
        final double start = outer.maxScrollExtent / 2.0;
        outer.jumpTo(start);
        final Simulation? expected = outer.physics.createBallisticSimulation(outer, velocity);
        outer
            .drag(DragStartDetails(), () {})
            .end(
              DragEndDetails(
                primaryVelocity: -velocity,
                velocity: Velocity(pixelsPerSecond: Offset(0.0, -velocity)),
              ),
            );
        await tester.pump();
        for (var frame = 1; frame <= 8; frame += 1) {
          await tester.pump(const Duration(milliseconds: 8));
          expect(outer.pixels, closeTo(expected?.x(frame * .008) ?? start, .001));
          expect(outer.activity!.velocity, closeTo(expected?.dx(frame * .008) ?? 0, .001));
        }
        await tester.pumpAndSettle();
        expect(outer.pixels, inInclusiveRange(outer.minScrollExtent, outer.maxScrollExtent));
        if (velocity == 0.0) {
          expect(outer.pixels, start);
        } else {
          expect((outer.pixels - start) * velocity, greaterThan(0.0));
        }
        expect(outer.isScrollingNotifier.value, isFalse);
        expect(outer.activity!.velocity, 0.0);
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.binding.hasScheduledFrame, isFalse);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final velocity in <double>[1000.0, -1000.0]) {
    testWidgets('NestedScrollView preserves an explicit outer Clamping simulation ($velocity)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(key, physics: const ClampingScrollPhysics()),
      );

      final ScrollPosition outer = key.currentState!.outerController.position;
      final metrics = FixedScrollMetrics(
        minScrollExtent: 0.0,
        maxScrollExtent: 1000.0,
        pixels: 500.0,
        viewportDimension: outer.viewportDimension,
        axisDirection: outer.axisDirection,
        devicePixelRatio: outer.devicePixelRatio,
      );
      final Simulation outerSimulation = outer.physics.createBallisticSimulation(
        metrics,
        velocity,
      )!;
      final Simulation referenceSimulation = const ClampingScrollPhysics()
          .createBallisticSimulation(metrics, velocity)!;

      for (final time in <double>[0.016, 0.1, 0.2]) {
        expect(
          outerSimulation.x(time),
          moreOrLessEquals(referenceSimulation.x(time), epsilon: 0.01),
        );
        expect(
          outerSimulation.dx(time),
          moreOrLessEquals(referenceSimulation.dx(time), epsilon: 0.01),
        );
      }
    }, variant: TargetPlatformVariant.all());

    // Compatibility coverage: this ordering also holds before the fix.
    testWidgets('NestedScrollView crosses the header boundary in order ($velocity)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(_buildBallisticTestWidget(key));

      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      if (velocity < 0.0) {
        key.currentState!.outerController.jumpTo(outer.maxScrollExtent);
        key.currentState!.innerController.jumpTo(100.0);
      } else {
        // Start close enough to the boundary to cross it on every platform.
        key.currentState!.outerController.jumpTo(outer.maxScrollExtent - 100.0);
      }
      await tester.pumpAndSettle();

      final Drag drag = inner.drag(DragStartDetails(), () {});
      drag.end(
        DragEndDetails(
          primaryVelocity: -velocity,
          velocity: Velocity(pixelsPerSecond: Offset(0.0, -velocity)),
        ),
      );
      await tester.pump();
      double previousPixels = outer.pixels + inner.pixels;
      for (var frame = 0; frame < 16; frame += 1) {
        await tester.pump(const Duration(milliseconds: 16));
        final double pixels = outer.pixels + inner.pixels;
        expect(pixels, velocity > 0.0 ? greaterThan(previousPixels) : lessThan(previousPixels));
        previousPixels = pixels;
        expect(outer.pixels, inInclusiveRange(outer.minScrollExtent, outer.maxScrollExtent));
        if (inner.pixels > inner.minScrollExtent) {
          expect(outer.pixels, outer.maxScrollExtent);
        }
      }
      if (velocity > 0.0) {
        expect(outer.pixels, outer.maxScrollExtent);
        expect(inner.pixels, greaterThan(inner.minScrollExtent));
      } else {
        expect(inner.pixels, inner.minScrollExtent);
        expect(outer.pixels, lessThan(outer.maxScrollExtent));
      }
      await tester.pumpAndSettle();
    }, variant: TargetPlatformVariant.all());

    testWidgets('NestedScrollView follows one trajectory with explicit Bouncing physics '
        '($velocity)', (WidgetTester tester) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const BouncingScrollPhysics(),
          bodyPhysics: const BouncingScrollPhysics(),
        ),
      );

      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      if (velocity < 0.0) {
        key.currentState!.outerController.jumpTo(outer.maxScrollExtent);
        key.currentState!.innerController.jumpTo(100.0);
      } else {
        key.currentState!.outerController.jumpTo(outer.maxScrollExtent - 100.0);
      }
      await tester.pumpAndSettle();
      final Simulation simulation = inner.physics.createBallisticSimulation(
        FixedScrollMetrics(
          minScrollExtent: outer.minScrollExtent,
          maxScrollExtent: outer.maxScrollExtent + inner.maxScrollExtent,
          pixels: outer.pixels + inner.pixels,
          viewportDimension: outer.viewportDimension,
          axisDirection: outer.axisDirection,
          devicePixelRatio: outer.devicePixelRatio,
        ),
        velocity,
      )!;

      final Drag drag = inner.drag(DragStartDetails(), () {});
      drag.end(
        DragEndDetails(
          primaryVelocity: -velocity,
          velocity: Velocity(pixelsPerSecond: Offset(0.0, -velocity)),
        ),
      );
      await tester.pump();
      for (var frame = 1; frame <= 16; frame += 1) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          outer.pixels + inner.pixels,
          moreOrLessEquals(simulation.x(frame * 0.016), epsilon: 0.01),
          reason: 'The header and body should follow one trajectory at frame $frame.',
        );
      }
      if (velocity > 0.0) {
        expect(outer.pixels, outer.maxScrollExtent);
        expect(inner.pixels, greaterThan(inner.minScrollExtent));
      } else {
        expect(inner.pixels, inner.minScrollExtent);
        expect(outer.pixels, lessThan(outer.maxScrollExtent));
      }
      await tester.pumpAndSettle();
    }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}));
  }

  for (final velocity in <double>[1000.0, -1000.0]) {
    for (final outerPhysics in <ScrollPhysics?>[null, const BouncingScrollPhysics()]) {
      for (final bodyPhysics in <ScrollPhysics>[
        const ClampingScrollPhysics(),
        const BouncingScrollPhysics(),
      ]) {
        testWidgets(
          'NestedScrollView coordinates mixed physics across the boundary '
          '($velocity, outer: $outerPhysics, body: $bodyPhysics)',
          (WidgetTester tester) async {
            final key = GlobalKey<NestedScrollViewState>();
            await tester.pumpWidget(
              _buildBallisticTestWidget(
                key,
                physics: outerPhysics,
                body: ListView.builder(
                  physics: bodyPhysics,
                  itemExtent: 50.0,
                  itemCount: 100,
                  itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
                ),
              ),
            );
            final ScrollPosition outer = key.currentState!.outerController.position;
            final ScrollPosition inner = key.currentState!.innerController.position;
            outer.jumpTo(velocity > 0.0 ? outer.maxScrollExtent - 100.0 : outer.maxScrollExtent);
            inner.setPixels(velocity > 0.0 ? inner.minScrollExtent : inner.minScrollExtent + 100.0);
            await tester.pumpAndSettle();
            final double initialPixels = outer.pixels + inner.pixels;
            final ScrollPhysics outgoing = velocity > 0.0 ? outer.physics : inner.physics;
            final ScrollPhysics incoming = velocity > 0.0 ? inner.physics : outer.physics;
            final metrics = FixedScrollMetrics(
              minScrollExtent: -10000.0,
              maxScrollExtent: 10000.0,
              pixels: 0.0,
              viewportDimension: outer.viewportDimension,
              axisDirection: outer.axisDirection,
              devicePixelRatio: outer.devicePixelRatio,
            );
            // Use fresh boundary probes so each simulation is evaluated at
            // nondecreasing times, including the separate assertion oracle.
            final Simulation first = outgoing.createBallisticSimulation(metrics, velocity)!;
            var low = 0.0;
            var high = 0.3;
            for (var iteration = 0; iteration < 50; iteration += 1) {
              final double middle = (low + high) / 2.0;
              if (outgoing.createBallisticSimulation(metrics, velocity)!.x(middle).abs() < 100.0) {
                low = middle;
              } else {
                high = middle;
              }
            }
            final double crossingTime = (low + high) / 2.0;
            final Simulation second = incoming.createBallisticSimulation(
              metrics,
              outgoing.createBallisticSimulation(metrics, velocity)!.dx(crossingTime),
            )!;
            final Drag drag = inner.drag(DragStartDetails(), () {});
            drag.end(
              DragEndDetails(
                primaryVelocity: -velocity,
                velocity: Velocity(pixelsPerSecond: Offset(0.0, -velocity)),
              ),
            );
            await tester.pump();
            for (var frame = 1; frame <= 16; frame += 1) {
              await tester.pump(const Duration(milliseconds: 16));
              final double time = frame * .016;
              final double delta = time <= crossingTime
                  ? first.x(time)
                  : velocity.sign * 100.0 + second.x(time - crossingTime);
              expect(
                outer.pixels + inner.pixels,
                moreOrLessEquals(initialPixels + delta, epsilon: .05),
                reason:
                    'The incoming physics must start with the boundary velocity at frame $frame.',
              );
              final moving = (time <= crossingTime) == (velocity > 0.0) ? outer : inner;
              expect(
                moving.activity!.velocity,
                closeTo(
                  time <= crossingTime ? first.dx(time) : second.dx(time - crossingTime),
                  .05,
                ),
              );
              if (inner.pixels > inner.minScrollExtent + .001) {
                expect(outer.pixels, moreOrLessEquals(outer.maxScrollExtent, epsilon: .001));
              }
            }
            await tester.pumpAndSettle();
            expect(tester.binding.transientCallbackCount, 0);
            expect(tester.binding.hasScheduledFrame, isFalse);
            expect(tester.takeException(), isNull);
          },
          variant: const TargetPlatformVariant(<TargetPlatform>{
            TargetPlatform.iOS,
            TargetPlatform.android,
          }),
        );
      }
    }
  }

  for (final reverse in <bool>[false, true]) {
    testWidgets('NestedScrollView returns from coordinated overscroll (reverse: $reverse)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          physics: const ClampingScrollPhysics(),
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              height: 300.0,
              child: ListView.builder(
                physics: const BouncingScrollPhysics(),
                itemExtent: 50.0,
                itemCount: 10,
                itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      outer.jumpTo(reverse ? 20.0 : outer.maxScrollExtent - 20.0);
      inner.setPixels(reverse ? 20.0 : inner.maxScrollExtent - 20.0);
      final velocity = reverse ? -1000.0 : 1000.0;
      inner
          .drag(DragStartDetails(), () {})
          .end(
            DragEndDetails(
              primaryVelocity: -velocity,
              velocity: Velocity(pixelsPerSecond: Offset(0.0, -velocity)),
            ),
          );
      await tester.pump();
      var overscrolled = false;
      for (var frame = 0; frame < 120; frame += 1) {
        await tester.pump(const Duration(milliseconds: 16));
        overscrolled = overscrolled || inner.outOfRange;
        expect(outer.outOfRange, isFalse);
      }
      expect(overscrolled, isTrue);
      await tester.pumpAndSettle();
      expect(outer.pixels, reverse ? outer.minScrollExtent : outer.maxScrollExtent);
      expect(inner.pixels, reverse ? inner.minScrollExtent : inner.maxScrollExtent);
      for (final position in <ScrollPosition>[outer, inner]) {
        expect(position.isScrollingNotifier.value, isFalse);
        expect(position.activity!.velocity, 0.0);
      }
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  for (final physics in <ScrollPhysics>[
    const ClampingScrollPhysics(),
    const BouncingScrollPhysics(),
  ]) {
    testWidgets('NestedScrollView settles when content shrinks past a moving body ($physics)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      Widget fixture(int count) => _buildBallisticTestWidget(
        key,
        physics: const ClampingScrollPhysics(),
        body: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: 300.0,
            child: ListView.builder(
              physics: physics,
              itemExtent: 50.0,
              itemCount: count,
              itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.pumpWidget(fixture(100));
      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      outer.jumpTo(outer.maxScrollExtent);
      inner.setPixels(500.0);
      inner
          .drag(DragStartDetails(), () {})
          .end(
            DragEndDetails(
              primaryVelocity: -1000.0,
              velocity: const Velocity(pixelsPerSecond: Offset(0.0, -1000.0)),
            ),
          );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(inner.pixels, greaterThan(500.0));
      expect(inner.isScrollingNotifier.value, isTrue);
      await tester.pumpWidget(fixture(7));
      expect(inner.maxScrollExtent, lessThan(500.0));
      await tester.pumpAndSettle();
      expect(inner.pixels, inner.maxScrollExtent);
      expect(outer.pixels, outer.maxScrollExtent);
      for (final position in <ScrollPosition>[outer, inner]) {
        expect(position.outOfRange, isFalse);
        expect(position.isScrollingNotifier.value, isFalse);
        expect(position.activity!.velocity, 0.0);
      }
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  for (final grows in <bool>[false, true]) {
    testWidgets('NestedScrollView updates a bottom recovery when content '
        '${grows ? 'grows' : 'shrinks'} at release', (WidgetTester tester) async {
      final key = GlobalKey<NestedScrollViewState>();
      Widget fixture(int count) => _buildBallisticTestWidget(
        key,
        body: ListView.builder(
          physics: const BouncingScrollPhysics(),
          itemExtent: 50,
          itemCount: count,
          itemBuilder: (context, index) => const SizedBox.expand(),
        ),
      );
      await tester.pumpWidget(fixture(50));
      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      outer.jumpTo(grows ? 100 : outer.maxScrollExtent);
      final double releasedAt = inner.maxScrollExtent + 50;
      inner.setPixels(releasedAt);
      _flingBallisticBody(inner, 500);
      await tester.pumpWidget(fixture(grows ? 60 : 40));
      expect(inner.outOfRange, !grows);
      if (grows) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(outer.pixels, greaterThan(100));
        expect(inner.pixels, releasedAt);
      }
      await tester.pumpAndSettle();
      if (!grows) {
        expect(inner.pixels, inner.maxScrollExtent);
      }
    });
  }

  testWidgets('Resizing an unbounded body preserves its overscroll recovery velocity', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    Widget fixture(double bottom) => _buildBallisticTestWidget(
      key,
      body: Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: ListView.builder(
          // Restarting the simulation would halve the velocity a second time.
          physics: const _TimedPhysics(1, velocityFactor: 0.5, parent: BouncingScrollPhysics()),
          itemExtent: 50,
          itemBuilder: (context, index) => const SizedBox.expand(),
        ),
      ),
    );
    await tester.pumpWidget(fixture(0));
    final ScrollPosition inner = key.currentState!.innerController.position;
    expect(inner.maxScrollExtent, double.infinity);
    inner.setPixels(-50);
    _flingBallisticBody(inner, 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(inner.activity!.velocity, 500);
    await tester.pumpWidget(fixture(50));
    await tester.pump(const Duration(milliseconds: 16));
    expect(inner.maxScrollExtent, double.infinity);
    expect(inner.activity!.velocity, 500);
    await tester.pumpAndSettle();
  });

  testWidgets('A bodyless header clamps as soon as it shrinks and stays clamped on release', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    Widget fixture(double extent) => _buildBallisticTestWidget(
      key,
      physics: const BouncingScrollPhysics(),
      headerExtent: extent,
      body: const SizedBox.expand(),
    );
    await tester.pumpWidget(fixture(340.0));
    final ScrollPosition outer = key.currentState!.outerController.position;
    expect(key.currentState!.innerController.hasClients, isFalse);
    outer.jumpTo(180.0);
    _flingBallisticBody(outer, 1000.0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pumpWidget(fixture(80.0));
    expect(outer.pixels, outer.maxScrollExtent);
    outer.hold(() {}).cancel();
    expect(outer.pixels, outer.maxScrollExtent);
    expect(outer.isScrollingNotifier.value, isFalse);
  });

  testWidgets('NestedScrollView keeps a hold started when the header reaches its boundary', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(
        key,
        physics: const ClampingScrollPhysics(),
        bodyPhysics: const ClampingScrollPhysics(),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollPosition inner = key.currentState!.innerController.position;
    outer.jumpTo(outer.maxScrollExtent - 100.0);
    await tester.pumpAndSettle();
    ScrollHoldController? hold;
    void holdAtBoundary() {
      if (outer.pixels == outer.maxScrollExtent && hold == null) {
        hold = outer.hold(() {});
      }
    }

    outer.addListener(holdAtBoundary);
    inner
        .drag(DragStartDetails(), () {})
        .end(
          DragEndDetails(
            primaryVelocity: -1000.0,
            velocity: const Velocity(pixelsPerSecond: Offset(0.0, -1000.0)),
          ),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 128));
    expect(hold, isNotNull);
    expect(outer.activity, isA<HoldScrollActivity>());
    expect(inner.activity, isA<HoldScrollActivity>());
    final double bodyPixels = inner.pixels;
    await tester.pump(const Duration(milliseconds: 100));
    expect(inner.pixels, bodyPixels);
    outer.removeListener(holdAtBoundary);
    hold!.cancel();
    await tester.pumpAndSettle();
  });

  _testDetachedBallisticGroup();

  const bouncingFirstBody = true;
  testWidgets('NestedScrollView preserves a waiting body activity during a fling '
      '(bouncing first body: $bouncingFirstBody)', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800.0, 600.0);
    addTearDown(tester.view.resetPhysicalSize);
    final key = GlobalKey<NestedScrollViewState>();
    final notifications = <ScrollNotification>[];
    await tester.pumpWidget(
      NotificationListener<ScrollNotification>(
        onNotification: (ScrollNotification notification) {
          notifications.add(notification);
          return false;
        },
        child: _buildBallisticTestWidget(
          key,
          physics: const ClampingScrollPhysics(),
          body: Row(
            children: <Widget>[
              for (var index = 0; index < 2; index += 1)
                Expanded(
                  child: ListView.builder(
                    key: ValueKey<int>(index),
                    primary: true,
                    physics: bouncingFirstBody && index == 0
                        ? const BouncingScrollPhysics()
                        : const ClampingScrollPhysics(),
                    itemExtent: 50.0,
                    itemCount: 100,
                    itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final List<ScrollPosition> inner = key.currentState!.innerController.positions.toList();
    expect(inner, hasLength(2));
    outer.jumpTo(outer.maxScrollExtent);
    // jumpTo on a nested position moves every attached position. Use
    // setPixels to give the two bodies different starting offsets.
    inner[0].setPixels(50.0);
    inner[1].setPixels(100.0);
    await tester.pumpAndSettle();
    expect(inner.map((ScrollPosition position) => position.pixels), <double>[50.0, 100.0]);
    notifications.clear();

    final Drag drag = inner[1].drag(DragStartDetails(), () {});
    drag.end(
      DragEndDetails(
        primaryVelocity: 1000.0,
        velocity: const Velocity(pixelsPerSecond: Offset(0.0, 1000.0)),
      ),
    );
    await tester.pump();
    // At 64 ms the first body has reached zero, the representative has
    // not, and only the moving body retains its fling velocity.
    await tester.pump(const Duration(milliseconds: 64));

    // The body closest to its start waits for the representative body.
    // Its activity reports zero velocity so visible content can load while
    // the body waits for the shared header.
    expect(inner[0].pixels, inner[0].minScrollExtent);
    expect(inner[1].pixels, greaterThan(inner[1].minScrollExtent));
    expect(outer.pixels, outer.maxScrollExtent);
    expect(inner[0].isScrollingNotifier.value, isTrue);
    expect(
      inner[0].recommendDeferredLoading(tester.element(find.byKey(const ValueKey<int>(0)))),
      isFalse,
    );
    final positions = <ScrollPosition>[outer, ...inner];
    final Iterable<BuildContext?> notificationContexts = positions.map(
      (ScrollPosition position) => position.context.notificationContext,
    );
    expect(
      notifications.whereType<ScrollStartNotification>().map(
        (ScrollStartNotification notification) => notification.context,
      ),
      unorderedEquals(notificationContexts),
    );
    expect(notifications.whereType<ScrollEndNotification>(), isEmpty);

    // Holding any nested position interrupts the whole fling, including
    // the body whose offset has already reached its start.
    final ScrollHoldController hold = inner[1].hold(() {});
    final List<double> offsets = positions
        .map((ScrollPosition position) => position.pixels)
        .toList();
    await tester.pump(const Duration(milliseconds: 100));
    expect(positions.map((ScrollPosition position) => position.pixels), offsets);
    for (final position in positions) {
      expect(position.isScrollingNotifier.value, isFalse);
      expect(position.activity!.velocity, 0.0);
    }
    expect(
      notifications.whereType<ScrollEndNotification>().map(
        (ScrollEndNotification notification) => notification.context,
      ),
      unorderedEquals(notificationContexts),
    );
    expect(
      inner[0].recommendDeferredLoading(tester.element(find.byKey(const ValueKey<int>(0)))),
      isFalse,
    );
    hold.cancel();
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}));

  void dragUp(ScrollPosition position) {
    final Drag drag = position.drag(DragStartDetails(), () {});
    drag.update(
      DragUpdateDetails(
        globalPosition: Offset.zero,
        primaryDelta: -40.0,
        delta: const Offset(0.0, -40.0),
      ),
    );
    drag.end(DragEndDetails(primaryVelocity: 0.0));
  }

  for (final inherited in <bool>[true, false]) {
    testWidgets('outer scroll behavior applies drag physics once (inherited: $inherited)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      const behavior = _PhysicsScrollBehavior(_HalfDragPhysics());
      await tester.pumpWidget(
        _buildBallisticTestWidget(
          key,
          inheritedBehavior: inherited ? behavior : null,
          scrollBehavior: inherited ? null : behavior,
          body: const SizedBox.expand(),
        ),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      dragUp(outer);
      expect(outer.pixels, 20.0);
      await tester.pumpAndSettle();
    });
  }

  for (final fraction in <double>[1.0, 0.5]) {
    testWidgets('custom outer boundary conditions pass rejected drag to the body ($fraction)', (
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(
        _buildBallisticTestWidget(key, physics: _RejectDragFractionPhysics(fraction)),
      );
      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      dragUp(inner);
      expect(outer.pixels, 40.0 * (1.0 - fraction));
      expect(inner.pixels, 40.0 * fraction);
      await tester.pumpAndSettle();
    });
  }

  testWidgets('custom outer boundary conditions compose with both header extents', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    await tester.pumpWidget(
      _buildBallisticTestWidget(key, physics: const _RejectDragFractionPhysics(0.5)),
    );
    final ScrollPosition outer = key.currentState!.outerController.position;
    final ScrollMetrics middle = outer.copyWith(pixels: 100.0);
    expect(middle.minScrollExtent, 0.0);
    expect(middle.maxScrollExtent, 200.0);
    for (final direction in <double>[-1.0, 1.0]) {
      // The custom rejection alone keeps the proposed movement in range.
      expect(
        outer.physics.applyBoundaryConditions(middle, middle.pixels + direction * 150.0),
        direction * 75.0,
      );
      // Even after the custom rejection, the proposal crosses the header edge.
      expect(
        outer.physics.applyBoundaryConditions(middle, middle.pixels + direction * 250.0),
        direction * 150.0,
      );
    }
  });
}

class _PhysicsScrollBehavior extends ScrollBehavior {
  const _PhysicsScrollBehavior(this.physics);
  final ScrollPhysics physics;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) => physics;

  @override
  bool shouldNotify(_PhysicsScrollBehavior oldDelegate) => physics != oldDelegate.physics;
}

class _RecordingBallisticPhysics extends ClampingScrollPhysics {
  const _RecordingBallisticPhysics(this.metrics, {this.velocities, super.parent});
  final List<ScrollMetrics> metrics;
  final List<double>? velocities;
  @override
  _RecordingBallisticPhysics applyTo(ScrollPhysics? ancestor) =>
      _RecordingBallisticPhysics(metrics, velocities: velocities, parent: buildParent(ancestor));
  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    metrics.add(position.copyWith());
    velocities?.add(velocity);
    return super.createBallisticSimulation(position, velocity);
  }
}

class _NoBallisticPhysics extends ScrollPhysics {
  const _NoBallisticPhysics({super.parent});

  @override
  _NoBallisticPhysics applyTo(ScrollPhysics? ancestor) =>
      _NoBallisticPhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) => null;
}

class _OverdampedScrollPhysics extends BouncingScrollPhysics {
  const _OverdampedScrollPhysics({super.parent});

  @override
  _OverdampedScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _OverdampedScrollPhysics(parent: buildParent(ancestor));

  @override
  SpringDescription get spring =>
      SpringDescription.withDampingRatio(mass: 1, stiffness: 100, ratio: 2);
}

// Identical motion with independently configured completion rules.
class _TimedPhysics extends ScrollPhysics {
  const _TimedPhysics(
    this.duration, {
    this.queries,
    this.simulations,
    this.velocityFactor = 1.0,
    super.parent,
  });

  final double duration;
  final List<double>? queries;
  final List<Simulation>? simulations;
  final double velocityFactor;

  @override
  _TimedPhysics applyTo(ScrollPhysics? ancestor) => _TimedPhysics(
    duration,
    queries: queries,
    simulations: simulations,
    velocityFactor: velocityFactor,
    parent: buildParent(ancestor),
  );

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if (velocity == 0.0) {
      return null;
    }
    final simulation = _TimedSimulation(
      position.pixels,
      velocity * velocityFactor,
      duration,
      queries,
    );
    simulations?.add(simulation);
    return simulation;
  }
}

class _TimedSimulation extends Simulation {
  _TimedSimulation(this.start, this.velocity, this.duration, this.queries);

  final double start;
  final double velocity;
  final double duration;
  final List<double>? queries;
  double lastTime = 0.0;

  void checkTime(double time) {
    queries?.add(time);
    expect(time, greaterThanOrEqualTo(lastTime));
    lastTime = time;
  }

  @override
  double x(double time) {
    checkTime(time);
    return start + velocity * time;
  }

  @override
  double dx(double time) {
    checkTime(time);
    return velocity;
  }

  @override
  bool isDone(double time) {
    checkTime(time);
    return time >= duration;
  }
}

// Uses only widgets-layer building blocks so ballistic coverage does not
// depend on Material defaults or SliverAppBar layout.
Widget _buildBallisticTestWidget(
  GlobalKey<NestedScrollViewState> key, {
  ScrollPhysics? physics,
  ScrollPhysics? bodyPhysics,
  Widget? body,
  ScrollBehavior? inheritedBehavior,
  ScrollBehavior? scrollBehavior,
  double headerExtent = 200.0,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: ScrollConfiguration(
      behavior: (inheritedBehavior ?? const ScrollBehavior()).copyWith(
        scrollbars: false,
        overscroll: false,
      ),
      child: NestedScrollView(
        key: key,
        physics: physics,
        scrollBehavior: scrollBehavior,
        headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
          return <Widget>[
            SliverPersistentHeader(pinned: true, delegate: _ShrinkingHeaderDelegate(headerExtent)),
          ];
        },
        body:
            body ??
            ListView.builder(
              physics: bodyPhysics,
              itemExtent: 50.0,
              itemCount: 100,
              itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
            ),
      ),
    ),
  );
}

Widget _buildBallisticGroupTestWidget(
  GlobalKey<NestedScrollViewState> key, {
  int count = 2,
  int firstItems = 100,
  int secondItems = 100,
  ScrollPhysics outerPhysics = const ClampingScrollPhysics(),
  ScrollPhysics firstPhysics = const ClampingScrollPhysics(),
  double headerExtent = 200,
  double height = 600,
  List<ScrollDirection>? notifications,
}) {
  return Align(
    alignment: Alignment.topCenter,
    child: SizedBox(
      height: height,
      child: NotificationListener<UserScrollNotification>(
        onNotification: (UserScrollNotification notification) {
          notifications?.add(notification.direction);
          return false;
        },
        child: _buildBallisticTestWidget(
          key,
          physics: outerPhysics,
          headerExtent: headerExtent,
          body: Row(
            children: <Widget>[
              for (var i = 0; i < count; i += 1)
                Expanded(
                  child: ListView.builder(
                    primary: true,
                    physics: i == 0 ? firstPhysics : const BouncingScrollPhysics(),
                    itemExtent: 50,
                    itemCount: i == 0 ? firstItems : secondItems,
                    itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

void _flingBallisticBody(ScrollPosition body, double velocity, {bool update = false}) {
  final Drag drag = body.drag(DragStartDetails(), () {});
  if (update) {
    drag.update(
      DragUpdateDetails(
        globalPosition: Offset.zero,
        primaryDelta: velocity > 0 ? -1 : 1,
        delta: Offset(0, velocity > 0 ? -1 : 1),
      ),
    );
  }
  drag.end(
    DragEndDetails(
      primaryVelocity: -velocity,
      velocity: Velocity(pixelsPerSecond: Offset(0, -velocity)),
    ),
  );
}

class _KeepAliveBallisticBody extends StatefulWidget {
  const _KeepAliveBallisticBody();
  @override
  State<_KeepAliveBallisticBody> createState() => _KeepAliveBallisticBodyState();
}

class _KeepAliveBallisticBodyState extends State<_KeepAliveBallisticBody>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView.builder(
      primary: true,
      itemExtent: 50,
      itemCount: 100,
      itemBuilder: (BuildContext context, int index) => const SizedBox.expand(),
    );
  }
}

class _HalfDragPhysics extends ScrollPhysics {
  const _HalfDragPhysics({super.parent});

  @override
  _HalfDragPhysics applyTo(ScrollPhysics? ancestor) =>
      _HalfDragPhysics(parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) =>
      super.applyPhysicsToUserOffset(position, offset) / 2.0;
}

class _RejectDragFractionPhysics extends ScrollPhysics {
  const _RejectDragFractionPhysics(this.fraction, {super.parent});

  final double fraction;

  @override
  _RejectDragFractionPhysics applyTo(ScrollPhysics? ancestor) =>
      _RejectDragFractionPhysics(fraction, parent: buildParent(ancestor));

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) =>
      (value - position.pixels) * fraction;
}

void _testDetachedBallisticGroup() {
  for (final count in <int>[1, 2]) {
    for (final atEnd in <bool>[false, true]) {
      testWidgets('Removing recovering bodies keeps the header still ($count, end: $atEnd)', (
        WidgetTester tester,
      ) async {
        final key = GlobalKey<NestedScrollViewState>();
        Widget fixture(int count) => _buildBallisticGroupTestWidget(
          key,
          count: count,
          outerPhysics: const BouncingScrollPhysics(),
          firstPhysics: const BouncingScrollPhysics(),
        );
        await tester.pumpWidget(fixture(count));
        final ScrollPosition outer = key.currentState!.outerController.position;
        final Iterable<ScrollPosition> bodies = key.currentState!.innerController.positions;
        final double header = atEnd ? outer.maxScrollExtent : outer.minScrollExtent;
        outer.jumpTo(header);
        for (final body in bodies) {
          body.setPixels(atEnd ? body.maxScrollExtent + 100 : body.minScrollExtent - 100);
        }
        bodies.first.hold(() {}).cancel();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));
        expect(bodies.first.activity!.velocity, isNot(0));
        await tester.pumpWidget(fixture(0));
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
        expect(outer.pixels, header);
        expect(outer.isScrollingNotifier.value, isFalse);
      });
    }

    for (final resize in <bool>[false, true]) {
      final change = resize ? 'dimensions' : 'physics';
      testWidgets('A collapsing header uses new $change after detachment ($count)', (
        WidgetTester tester,
      ) async {
        final key = GlobalKey<NestedScrollViewState>();
        Widget fixture(int count, {bool changed = false}) => _buildBallisticGroupTestWidget(
          key,
          count: count,
          outerPhysics: changed && !resize
              ? const _NoBallisticPhysics()
              : const BouncingScrollPhysics(),
          headerExtent: changed && resize ? 500 : 200,
        );
        await tester.pumpWidget(fixture(count));
        _flingBallisticBody(key.currentState!.innerController.positions.first, 2000);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));
        await tester.pumpWidget(fixture(0));
        await tester.pump(const Duration(milliseconds: 16));
        final ScrollPosition outer = key.currentState!.outerController.position;
        final double before = outer.pixels;
        expect(before, inExclusiveRange(0, outer.maxScrollExtent));
        await tester.pumpWidget(fixture(0, changed: true));
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
        final ScrollPosition current = key.currentState!.outerController.position;
        expect(current.pixels, resize ? current.maxScrollExtent : before);
        expect(current.isScrollingNotifier.value, isFalse);
      });
    }
  }

  testWidgets('Replacing and resizing the header releases a long body past a short leader', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<NestedScrollViewState>();
    Widget fixture({required bool changed}) => _buildBallisticGroupTestWidget(
      key,
      firstItems: 2,
      outerPhysics: changed ? const _NoBallisticPhysics() : const BouncingScrollPhysics(),
      headerExtent: changed ? 300 : 200,
    );
    await tester.pumpWidget(fixture(changed: false));
    final List<ScrollPosition> bodies = key.currentState!.innerController.positions.toList();
    _flingBallisticBody(bodies.first, 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    final double header = key.currentState!.outerController.offset;
    expect(header, greaterThan(0));
    await tester.pumpWidget(fixture(changed: true));
    await tester.pump(const Duration(milliseconds: 16));
    expect(key.currentState!.outerController.offset, header);
    expect(bodies.first.pixels, 0);
    expect(bodies.last.pixels, greaterThan(0));
    await tester.pumpAndSettle();
  });

  for (final startNewDrag in <bool>[false, true]) {
    testWidgets('NestedScrollView updates direction after its last moving body detaches '
        '(new drag: $startNewDrag)', (WidgetTester tester) async {
      final key = GlobalKey<NestedScrollViewState>();
      final directions = <ScrollDirection>[];
      Widget fixture(int bodies) =>
          _buildBallisticGroupTestWidget(key, count: bodies, notifications: directions);
      await tester.pumpWidget(fixture(1));
      final ScrollPosition outer = key.currentState!.outerController.position;
      final ScrollPosition inner = key.currentState!.innerController.position;
      outer.jumpTo(outer.maxScrollExtent);
      inner.jumpTo(150);
      _flingBallisticBody(inner, 1000, update: true);
      expect(outer.isScrollingNotifier.value, isFalse);
      expect(inner.isScrollingNotifier.value, isTrue);
      expect(outer.userScrollDirection, ScrollDirection.reverse);
      directions.clear();
      if (startNewDrag) {
        // Start the next drag before any callbacks queued by detach run.
        tester.binding.addPostFrameCallback((Duration _) {
          outer
              .drag(DragStartDetails(), () {})
              .update(
                DragUpdateDetails(
                  globalPosition: Offset.zero,
                  primaryDelta: 1,
                  delta: const Offset(0, 1),
                ),
              );
        });
      }
      await tester.pumpWidget(fixture(0));
      expect(key.currentState!.innerController.hasClients, isFalse);
      final ScrollDirection expected = startNewDrag
          ? ScrollDirection.forward
          : ScrollDirection.idle;
      expect(outer.userScrollDirection, expected);
      expect(directions, <ScrollDirection>[expected]);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }

  void testFling(double velocity, {bool holdAtEdge = false}) {
    testWidgets('NestedScrollView stops a detached group at the header edge '
        '(velocity: $velocity, hold: $holdAtEdge)', (WidgetTester tester) async {
      final key = GlobalKey<NestedScrollViewState>();
      final notifications = <ScrollNotification>[];
      var taps = 0;
      Widget fixture({required bool showLists}) => NotificationListener<ScrollNotification>(
        onNotification: (ScrollNotification notification) {
          if (notification.depth == 0) {
            notifications.add(notification);
          }
          return false;
        },
        child: _buildBallisticTestWidget(
          key,
          physics: const BouncingScrollPhysics(),
          body: showLists
              ? Row(
                  children: <Widget>[
                    for (var i = 0; i < 2; i++)
                      Expanded(
                        child: ListView(
                          primary: true,
                          children: const <Widget>[SizedBox(height: 2000)],
                        ),
                      ),
                  ],
                )
              : GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps++,
                  child: const SizedBox.expand(),
                ),
        ),
      );

      await tester.pumpWidget(fixture(showLists: true));
      final ScrollPosition outer = key.currentState!.outerController.position;
      expect(key.currentState!.innerController.positions, hasLength(2));
      outer.jumpTo((outer.minScrollExtent + outer.maxScrollExtent) / 2);
      await tester.pumpAndSettle();
      final double target = velocity > 0 ? outer.maxScrollExtent : outer.minScrollExtent;
      _flingBallisticBody(
        key.currentState!.innerController.positions.first,
        velocity,
        update: true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pumpWidget(fixture(showLists: false));
      expect(key.currentState!.innerController.hasClients, isFalse);
      expect(outer.isScrollingNotifier.value, isTrue);
      expect(outer.pixels, isNot(target));
      notifications.clear();

      ScrollHoldController? hold;
      void interrupt() {
        if (outer.pixels == target) {
          hold = outer.hold(() {});
        }
      }

      if (holdAtEdge) {
        outer.addListener(interrupt);
      }
      for (var frame = 0; frame < 30 && outer.pixels != target; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(outer.pixels, target);
      if (holdAtEdge) {
        outer.removeListener(interrupt);
        expect(outer.activity, isA<HoldScrollActivity>());
        hold!.cancel();
      } else {
        expect(outer.isScrollingNotifier.value, isFalse);
        expect(outer.activity!.velocity, 0.0);
        expect(outer.activity!.shouldIgnorePointer, isFalse);
        expect(notifications.whereType<ScrollEndNotification>(), hasLength(1));
        expect(
          notifications.whereType<UserScrollNotification>().single.direction,
          ScrollDirection.idle,
        );
        await tester.tapAt(const Offset(100, 300));
        expect(taps, 1);
      }
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testFling(1000.0);
  testFling(-1000.0);
  testFling(1000.0, holdAtEdge: true);
}
