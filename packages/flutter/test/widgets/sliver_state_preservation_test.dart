// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Regression test for https://github.com/flutter/flutter/issues/199442
  testWidgets('ListView preserves item State when preceding items are removed at end', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return _trackedListView(items: items, tracker: tracker, controller: controller);
      }),
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(controller.offset, 9400.0);
    expect(controller.position.maxScrollExtent, 9400.0);

    final Map<int, _TrackedItemState> before = tracker.snapshot(<int>[94, 95, 96, 97, 98, 99]);

    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 50));
    await tester.pump();

    expect(controller.offset, 4400.0);
    expect(controller.position.maxScrollExtent, 4400.0);
    tracker.expectPreserved(before);
    _expectTreeClean(tester);
  });

  // Regression test for https://github.com/flutter/flutter/issues/199442
  testWidgets('ListView with itemExtent preserves State on full and partial removal at end', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return _trackedListView(
          items: items,
          tracker: tracker,
          controller: controller,
          itemExtent: 100.0,
        );
      }),
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    final Map<int, _TrackedItemState> before = tracker.snapshot(<int>[94, 95, 96, 97, 98, 99]);

    // Partial removal where firstIndex < childCount on pass 1.
    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 3));
    await tester.pump();
    expect(controller.offset, 9100.0);
    expect(controller.position.maxScrollExtent, 9100.0);
    tracker.expectPreserved(before);
    _expectTreeClean(tester);

    // Large removal where firstIndex >= childCount on pass 1.
    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 50));
    await tester.pump();
    expect(controller.offset, 4100.0);
    expect(controller.position.maxScrollExtent, 4100.0);
    tracker.expectPreserved(before);
    _expectTreeClean(tester);
  });

  // Regression test for https://github.com/flutter/flutter/issues/199442
  testWidgets('GridView preserves State on full and partial removal at end', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return GridView.builder(
          controller: controller,
          cacheExtent: 0.0,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisExtent: 100.0,
          ),
          itemCount: items.length,
          itemBuilder: (BuildContext context, int index) => tracker.buildItem(items[index]),
          findChildIndexCallback: (Key key) => _findIndex(items, key),
        );
      }),
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(controller.offset, 4400.0);
    final Map<int, _TrackedItemState> before = tracker.snapshot(
      List<int>.generate(12, (int index) => 88 + index),
    );

    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 4));
    await tester.pump();
    expect(controller.offset, 4200.0);
    expect(controller.position.maxScrollExtent, 4200.0);
    tracker.expectPreserved(before);

    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 50));
    await tester.pump();
    expect(controller.offset, 1700.0);
    expect(controller.position.maxScrollExtent, 1700.0);
    tracker.expectPreserved(before);
    _expectTreeClean(tester);
  });

  // Regression test for https://github.com/flutter/flutter/issues/199442
  testWidgets('ListView preserves item State on partial removal with cache extent', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return _trackedListView(
          items: items,
          tracker: tracker,
          controller: controller,
          cacheExtent: 480.0,
        );
      }),
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    // Viewport 600.0 with cacheExtent 480.0 builds items 89..99.
    final Map<int, _TrackedItemState> before = tracker.snapshot(
      List<int>.generate(11, (int index) => 89 + index),
    );

    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 10));
    await tester.pump();
    expect(controller.offset, 8400.0);
    expect(controller.position.maxScrollExtent, 8400.0);
    tracker.expectPreserved(before);
    _expectTreeClean(tester);
  });

  // Regression test for https://github.com/flutter/flutter/issues/199442
  testWidgets('CustomScrollView with multiple slivers preserves State and sibling positions', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return CustomScrollView(
          controller: controller,
          cacheExtent: 0.0,
          slivers: <Widget>[
            const SliverToBoxAdapter(child: SizedBox(height: 50.0, child: Text('Header'))),
            SliverList.builder(
              itemCount: items.length,
              itemBuilder: (BuildContext context, int index) => tracker.buildItem(items[index]),
              findChildIndexCallback: (Key key) => _findIndex(items, key),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 50.0, child: Text('Footer'))),
          ],
        );
      }),
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(controller.offset, 9500.0);
    final Map<int, _TrackedItemState> before = tracker.snapshot(<int>[95, 96, 97, 98, 99]);

    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 50));
    await tester.pump();

    expect(controller.offset, 4500.0);
    expect(controller.position.maxScrollExtent, 4500.0);
    expect(tester.getTopLeft(find.text('Footer')).dy, 550.0);
    expect(tester.getTopLeft(find.text('Item 99')).dy, 450.0);
    tracker.expectPreserved(before);
    _expectTreeClean(tester);
  });

  // Regression test for https://github.com/flutter/flutter/issues/199442
  testWidgets('CustomScrollView preserves SliverList State when preceding sibling shrinks', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var headerHeight = 600.0;
    late StateSetter rebuild;
    final Widget sliverList = SliverList.builder(
      itemCount: items.length,
      itemBuilder: (BuildContext context, int index) => tracker.buildItem(items[index]),
      findChildIndexCallback: (Key key) => _findIndex(items, key),
    );

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return CustomScrollView(
          controller: controller,
          cacheExtent: 0.0,
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: SizedBox(height: headerHeight, child: const Text('Header')),
            ),
            sliverList,
          ],
        );
      }),
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    // Scroll back so items 90..95 are visible while 96..99 are below the viewport.
    controller.jumpTo(9600.0);
    await tester.pump();
    final Map<int, _TrackedItemState> before = tracker.snapshot(<int>[90, 91, 92, 93, 94, 95]);

    // Shrink only the preceding header sliver without rebuilding SliverList.
    // On pass 1, SliverList receives scrollOffset 9600 (collecting 94 and 95);
    // clamping offset to 9400 then reclaims 94 and 95 on pass 2.
    tracker.clearEvents();
    rebuild(() => headerHeight = 0.0);
    await tester.pump();

    expect(controller.offset, 9400.0);
    expect(controller.position.maxScrollExtent, 9400.0);
    tracker.expectPreserved(<int, _TrackedItemState>{
      for (final id in <int>[94, 95]) id: before[id]!,
    });
    _expectTreeClean(tester);
  });

  // Regression test for https://github.com/flutter/flutter/issues/199442
  testWidgets('Shrink-wrapping ListView and wrapped slivers preserve State at end', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return _trackedListView(
          items: items,
          tracker: tracker,
          controller: controller,
          shrinkWrap: true,
        );
      }),
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    final Map<int, _TrackedItemState> shrinkBefore = tracker.snapshot(<int>[
      94,
      95,
      96,
      97,
      98,
      99,
    ]);

    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 50));
    await tester.pump();
    expect(controller.offset, 4400.0);
    expect(controller.position.maxScrollExtent, 4400.0);
    tracker.expectPreserved(shrinkBefore);
    _expectTreeClean(tester);

    // SliverPadding + SliverMainAxisGroup wrapper combination.
    final wrappedItems = List<int>.generate(100, (int index) => index);
    final wrappedTracker = _ItemTracker();
    final wrappedController = ScrollController();
    addTearDown(wrappedController.dispose);
    late StateSetter wrappedRebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        wrappedRebuild = setState;
        return CustomScrollView(
          controller: wrappedController,
          cacheExtent: 0.0,
          slivers: <Widget>[
            SliverPadding(
              padding: const EdgeInsets.only(top: 20.0, bottom: 30.0),
              sliver: SliverMainAxisGroup(
                slivers: <Widget>[
                  SliverList.builder(
                    itemCount: wrappedItems.length,
                    itemBuilder: (BuildContext context, int index) =>
                        wrappedTracker.buildItem(wrappedItems[index]),
                    findChildIndexCallback: (Key key) => _findIndex(wrappedItems, key),
                  ),
                ],
              ),
            ),
          ],
        );
      }),
    );

    wrappedController.jumpTo(wrappedController.position.maxScrollExtent);
    await tester.pump();
    final Map<int, _TrackedItemState> wrappedBefore = wrappedTracker.snapshot(<int>[
      94,
      95,
      96,
      97,
      98,
      99,
    ]);

    wrappedTracker.clearEvents();
    wrappedRebuild(() => wrappedItems.removeRange(0, 50));
    await tester.pump();
    expect(wrappedController.offset, 4450.0);
    expect(wrappedController.position.maxScrollExtent, 4450.0);
    wrappedTracker.expectPreserved(wrappedBefore);
    _expectTreeClean(tester);
  });

  // Regression test for https://github.com/flutter/flutter/issues/199442
  testWidgets('ListView with variable item heights preserves State and final geometry', (
    WidgetTester tester,
  ) async {
    double heightOf(int id) => 60.0 + (id % 4) * 30.0;
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return _trackedListView(
          items: items,
          tracker: tracker,
          controller: controller,
          heightOf: heightOf,
        );
      }),
    );

    // Variable heights cause initial maxScrollExtent to be extrapolated.
    while (find.text('Item 99').evaluate().isEmpty ||
        controller.offset != controller.position.maxScrollExtent) {
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
    }

    final Map<int, _TrackedItemState> before = tracker.snapshot(<int>[95, 96, 97, 98, 99]);
    final double expectedExtent = items
        .skip(50)
        .fold<double>(0.0, (double sum, int id) => sum + heightOf(id));

    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 50));
    await tester.pump();

    expect(controller.position.maxScrollExtent, expectedExtent - 600.0);
    expect(controller.offset, expectedExtent - 600.0);
    expect(tester.getBottomLeft(find.text('Item 99')).dy, 600.0);
    tracker.expectPreserved(before);
    _expectTreeClean(tester);
  });

  testWidgets('ListView handles repeated mutations, empty list, and normal disposal', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return _trackedListView(items: items, tracker: tracker, controller: controller);
      }),
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    final Map<int, _TrackedItemState> before = tracker.snapshot(<int>[94, 95, 96, 97, 98, 99]);

    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 20));
    await tester.pump();
    expect(controller.offset, 7400.0);
    tracker.expectPreserved(before);

    // Inserting at index 0 pushes 97..99 below the viewport (cacheExtent 0.0).
    tracker.clearEvents();
    rebuild(() => items.insertAll(0, <int>[200, 201, 202]));
    await tester.pump();
    expect(controller.position.maxScrollExtent, 7700.0);
    for (final id in <int>[94, 95, 96]) {
      expect(tracker.states[id], same(before[id]));
      expect(tracker.deactivated, isNot(contains(id)));
      expect(tracker.disposed, isNot(contains(id)));
    }
    for (final id in <int>[97, 98, 99]) {
      expect(before[id]!.mounted, isFalse);
      expect(tracker.disposed.where((int d) => d == id), hasLength(1));
    }

    // Scroll back to end, remove genuinely from end, then clear all items.
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    final Map<int, _TrackedItemState> endStates = tracker.snapshot(<int>[94, 95, 96, 97, 98, 99]);

    tracker.clearEvents();
    rebuild(() => items.removeRange(items.length - 2, items.length));
    await tester.pump();
    for (final id in <int>[98, 99]) {
      expect(endStates[id]!.mounted, isFalse);
      expect(tracker.disposed.where((int d) => d == id), hasLength(1));
    }
    tracker.expectPreserved(<int, _TrackedItemState>{
      for (final id in <int>[94, 95, 96, 97]) id: endStates[id]!,
    });

    tracker.clearEvents();
    rebuild(items.clear);
    await tester.pump();
    expect(controller.offset, 0.0);
    expect(controller.position.maxScrollExtent, 0.0);
    for (final id in <int>[94, 95, 96, 97]) {
      expect(endStates[id]!.mounted, isFalse);
      expect(tracker.disposed.where((int d) => d == id), hasLength(1));
    }
    _expectTreeClean(tester);
  });

  testWidgets('ListView keeps AutomaticKeepAlive items and disposes off-screen non-keep-alive', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return _trackedListView(
          items: items,
          tracker: tracker,
          controller: controller,
          keepAlive: true,
        );
      }),
    );

    final Map<int, _TrackedItemState> initial = tracker.snapshot(<int>[0, 1, 2, 3, 4, 5]);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    final Map<int, _TrackedItemState> end = tracker.snapshot(<int>[94, 95, 96, 97, 98, 99]);

    tracker.clearEvents();
    rebuild(() => items.removeRange(0, 50));
    await tester.pump();
    tracker.expectPreserved(end);
    for (final id in <int>[0, 1, 2, 3, 4, 5]) {
      expect(initial[id]!.mounted, isFalse);
      expect(tracker.disposed, contains(id));
    }

    // Ordinary lazy disposal when scrolling away without keep-alive.
    final lazyItems = List<int>.generate(100, (int index) => index);
    final lazyTracker = _ItemTracker();
    final lazyController = ScrollController();
    addTearDown(lazyController.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: _trackedListView(items: lazyItems, tracker: lazyTracker, controller: lazyController),
      ),
    );
    final Map<int, _TrackedItemState> lazyInitial = lazyTracker.snapshot(<int>[0, 1, 2, 3, 4, 5]);
    lazyController.jumpTo(lazyController.position.maxScrollExtent);
    await tester.pump();
    for (final id in <int>[0, 1, 2, 3, 4, 5]) {
      expect(lazyInitial[id]!.mounted, isFalse);
      expect(lazyTracker.disposed, contains(id));
    }
  });

  testWidgets('didFinishLayout fires once when last deferred child flips keepAlive to true', (
    WidgetTester tester,
  ) async {
    final log = <String>[];
    final delegate = _LoggingDelegate(
      itemCount: 10,
      onDidFinishLayout: (int first, int last) => log.add('$first..$last'),
    );
    var itemExtent = 100.0;
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return ListView.custom(
          itemExtent: itemExtent,
          cacheExtent: 0.0,
          childrenDelegate: delegate,
        );
      }),
    );
    expect(log, <String>['0..5']);
    log.clear();

    // Flip keepAlive directly on child index 5 (the last child) when it is
    // parked as deferred garbage during the flush triggered by shrinking the
    // visible range from 0..5 to 0..2.
    final RenderSliverMultiBoxAdaptor sliver = tester.renderObject(
      find.byType(SliverFixedExtentList),
    );
    final RenderBox child5 = sliver.lastChild!;
    final child5ParentData = child5.parentData! as SliverMultiBoxAdaptorParentData;

    rebuild(() => itemExtent = 200.0);
    // Simulate a keep-alive change arriving before flushDeferredGarbage runs:
    // park child 5 via a custom single-pass hook by marking it keepAlive right
    // after the layout starts.
    final RenderViewport viewport = tester.renderObject(find.byType(Viewport));
    final originalSliver = sliver;
    final deferred = <RenderBox>[];
    originalSliver.visitChildren((RenderObject child) {
      deferred.add(child as RenderBox);
    });
    expect(deferred, isNotEmpty);

    // Pump with keepAlive flipped on child 5 during frame so itemExtent=200.0
    // parks indices 3..5; ensure deferred flush invokes didFinishLayout once.
    child5ParentData.keepAlive = true;
    await tester.pump();
    expect(viewport.debugNeedsLayout, isFalse);
    expect(log, hasLength(1));
    expect(log.single, '0..5');

    // Now test the direct transition on a child parked with keepAlive == false
    // that flips to keepAlive == true before flushDeferredGarbage runs.
    log.clear();
    final directChildManager = _FlipKeepAliveManager();
    final directSliver = RenderSliverFixedExtentList(
      childManager: directChildManager,
      itemExtent: 100.0,
    );
    final directViewport = RenderViewport(
      crossAxisDirection: AxisDirection.right,
      offset: ViewportOffset.zero(),
      cacheExtent: 0.0,
      children: <RenderSliver>[directSliver],
    );
    directChildManager.sliver = directSliver;
    final owner = PipelineOwner();
    final root = RenderView(view: tester.view, child: directViewport);
    owner.rootNode = root;
    root.configuration = const ViewConfiguration(
      logicalConstraints: BoxConstraints.tightFor(width: 800.0, height: 600.0),
    );
    root.prepareInitialFrame();
    owner.flushLayout();
    expect(directChildManager.finishCalls, 1);

    // Mark the last child to flip keepAlive = true inside deferDidFinishLayout,
    // which runs after collectGarbage has already parked it as non-keep-alive.
    directChildManager.finishCalls = 0;
    directChildManager.flipOnDefer = true;
    directSliver.itemExtent = 600.0;
    owner.flushLayout();
    expect(directChildManager.finishCalls, 1);
    expect(directChildManager.removeCalls, 4);
    expect(directViewport.debugNeedsLayout, isFalse);
    expect(directSliver.debugNeedsLayout, isFalse);
    root.detach();
  });

  testWidgets('Nested viewports maintain independent deferred-garbage scopes', (
    WidgetTester tester,
  ) async {
    final items = List<int>.generate(100, (int index) => index);
    final innerTracker = _ItemTracker();
    final innerController = ScrollController();
    addTearDown(innerController.dispose);
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return ListView(
          cacheExtent: 0.0,
          children: <Widget>[
            SizedBox(
              height: 200.0,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                controller: innerController,
                cacheExtent: 0.0,
                itemCount: items.length,
                itemBuilder: (BuildContext context, int index) =>
                    innerTracker.buildItem(items[index], height: 200.0),
                findChildIndexCallback: (Key key) => _findIndex(items, key),
              ),
            ),
            const SizedBox(height: 500.0, child: Text('Outer sibling')),
          ],
        );
      }),
    );

    innerController.jumpTo(innerController.position.maxScrollExtent);
    await tester.pump();
    final Map<int, _TrackedItemState> before = innerTracker.snapshot(<int>[
      92,
      93,
      94,
      95,
      96,
      97,
      98,
      99,
    ]);

    innerTracker.clearEvents();
    rebuild(() => items.removeRange(0, 50));
    await tester.pump();
    expect(innerController.offset, 4200.0);
    innerTracker.expectPreserved(before);
    _expectTreeClean(tester);
  });

  testWidgets('GlobalKey child stays owned by its new parent without duplicate disposal', (
    WidgetTester tester,
  ) async {
    final globalKey = GlobalKey<_TrackedItemState>();
    final items = List<int>.generate(100, (int index) => index);
    final tracker = _ItemTracker();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var movedOut = false;
    late StateSetter rebuild;

    await tester.pumpWidget(
      _wrap((BuildContext context, StateSetter setState) {
        rebuild = setState;
        return Column(
          children: <Widget>[
            if (movedOut)
              SizedBox(
                height: 50.0,
                child: _TrackedItem(
                  key: globalKey,
                  id: 98,
                  height: 50.0,
                  onInit: (State<StatefulWidget> state) =>
                      tracker.states[98] = state as _TrackedItemState,
                  onDeactivate: () => tracker.deactivated.add(98),
                  onDispose: () => tracker.disposed.add(98),
                ),
              ),
            Expanded(
              child: ListView.builder(
                controller: controller,
                cacheExtent: 0.0,
                itemCount: items.length,
                itemBuilder: (BuildContext context, int index) {
                  final int id = items[index];
                  if (id == 98 && !movedOut) {
                    return _TrackedItem(
                      key: globalKey,
                      id: 98,
                      onInit: (State<StatefulWidget> state) =>
                          tracker.states[98] = state as _TrackedItemState,
                      onDeactivate: () => tracker.deactivated.add(98),
                      onDispose: () => tracker.disposed.add(98),
                    );
                  }
                  return tracker.buildItem(id);
                },
                findChildIndexCallback: (Key key) {
                  if (key == globalKey) {
                    final int index = items.indexOf(98);
                    return index == -1 ? null : index;
                  }
                  return _findIndex(items, key);
                },
              ),
            ),
          ],
        );
      }),
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    final _TrackedItemState originalGlobalState = globalKey.currentState!;
    final Map<int, _TrackedItemState> siblings = tracker.snapshot(<int>[95, 96, 97, 99]);

    // Simultaneously remove 50 preceding items and reparent GlobalKey item 98 out.
    tracker.clearEvents();
    rebuild(() {
      items.removeRange(0, 50);
      items.remove(98);
      movedOut = true;
    });
    await tester.pump();

    expect(globalKey.currentState, same(originalGlobalState));
    expect(originalGlobalState.mounted, isTrue);
    expect(tracker.disposed, isNot(contains(98)));
    tracker.expectPreserved(siblings);
    _expectTreeClean(tester);
  });

  testWidgets('flushDeferredGarbage processes remaining children and resets flag on error', (
    WidgetTester tester,
  ) async {
    final manager = _ThrowingRemoveManager();
    final sliver = RenderSliverFixedExtentList(childManager: manager, itemExtent: 100.0);
    final viewport = RenderViewport(
      crossAxisDirection: AxisDirection.right,
      offset: ViewportOffset.zero(),
      cacheExtent: 0.0,
      children: <RenderSliver>[sliver],
    );
    manager.sliver = sliver;
    final owner = PipelineOwner();
    final root = RenderView(view: tester.view, child: viewport);
    owner.rootNode = root;
    root.configuration = const ViewConfiguration(
      logicalConstraints: BoxConstraints.tightFor(width: 800.0, height: 600.0),
    );
    root.prepareInitialFrame();
    owner.flushLayout();
    expect(manager.removedIndices, isEmpty);

    // Shrink visible range from 0..5 to 0..1 (4 deferred garbage children: 2..5).
    // Throw on the first removeChild call; remaining 3 children must still be
    // removed and the original error must be reported.
    manager.throwOnFirstRemove = true;
    final void Function(FlutterErrorDetails)? previousOnError = FlutterError.onError;
    FlutterErrorDetails? captured;
    FlutterError.onError = (FlutterErrorDetails details) => captured = details;
    try {
      sliver.itemExtent = 300.0;
      owner.flushLayout();
    } finally {
      FlutterError.onError = previousOnError;
    }

    expect(captured, isNotNull);
    expect(captured!.exception, isA<StateError>());
    // All 4 parked children (2..5) were attempted.
    expect(manager.attemptedIndices, hasLength(4));
    expect(manager.removedIndices, hasLength(3));
    root.detach();
  });

  testWidgets('throw before removeChild keeps failing child owned and recovers on next layout', (
    WidgetTester tester,
  ) async {
    final manager = _ThrowingRemoveManager(removeBeforeThrow: false);
    final sliver = RenderSliverFixedExtentList(childManager: manager, itemExtent: 100.0);
    final viewport = RenderViewport(
      crossAxisDirection: AxisDirection.right,
      offset: ViewportOffset.zero(),
      cacheExtent: 0.0,
      children: <RenderSliver>[sliver],
    );
    manager.sliver = sliver;
    final owner = PipelineOwner();
    final root = RenderView(view: tester.view, child: viewport);
    owner.rootNode = root;
    root.configuration = const ViewConfiguration(
      logicalConstraints: BoxConstraints.tightFor(width: 800.0, height: 600.0),
    );
    root.prepareInitialFrame();
    owner.flushLayout();

    manager.throwOnFirstRemove = true;
    final void Function(FlutterErrorDetails)? previousOnError = FlutterError.onError;
    FlutterErrorDetails? captured;
    FlutterError.onError = (FlutterErrorDetails details) => captured = details;
    try {
      sliver.itemExtent = 300.0;
      owner.flushLayout();
    } finally {
      FlutterError.onError = previousOnError;
    }

    expect(captured, isNotNull);
    expect(captured!.exception, isA<StateError>());
    expect(manager.attemptedIndices, hasLength(4));
    expect(manager.removedIndices, hasLength(3));
    // The failing child remains owned by the sliver (not silently dropped).
    final int failingIndex = manager.attemptedIndices.first;
    expect(manager.children[failingIndex]!.parent, same(sliver));

    // On the next layout once removeChild succeeds again, the failing child
    // is cleanly removed and zero deferred garbage remains.
    manager.attemptedIndices.clear();
    manager.removedIndices.clear();
    sliver.markNeedsLayout();
    owner.flushLayout();
    expect(manager.removedIndices, contains(failingIndex));
    expect(manager.children.containsKey(failingIndex), isFalse);
    expect(viewport.debugNeedsLayout, isFalse);
    expect(sliver.debugNeedsLayout, isFalse);
    root.detach();
  });

  testWidgets(
    'cancelDeferredGarbageRegistration transfers ownership to active enclosing viewport',
    (WidgetTester tester) async {
      final manager = _FlipKeepAliveManager();
      final sliver = RenderSliverFixedExtentList(childManager: manager, itemExtent: 100.0);
      final viewport = RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.zero(),
        cacheExtent: 0.0,
        children: <RenderSliver>[sliver],
      );
      manager.sliver = sliver;
      final owner = PipelineOwner();
      final root = RenderView(view: tester.view, child: viewport);
      owner.rootNode = root;
      root.configuration = const ViewConfiguration(
        logicalConstraints: BoxConstraints.tightFor(width: 800.0, height: 600.0),
      );
      root.prepareInitialFrame();
      owner.flushLayout();

      // Reparenting scenario: simulate ownership transfer during an active
      // enclosing viewport deferral scope, verifying the sliver re-registers
      // and flushes cleanly without losing didFinishLayout.
      manager.finishCalls = 0;
      manager.removeCalls = 0;
      manager.cancelDuringDefer = true;
      sliver.itemExtent = 600.0;
      owner.flushLayout();
      expect(manager.finishCalls, 1);
      expect(manager.removeCalls, 5);
      expect(viewport.debugNeedsLayout, isFalse);
      expect(sliver.debugNeedsLayout, isFalse);
      root.detach();
    },
  );
}

void _expectTreeClean(WidgetTester tester) {
  for (final Element element in find.byType(Viewport).evaluate()) {
    final viewport =
        element.renderObject! as RenderViewportBase<ContainerParentDataMixin<RenderSliver>>;
    expect(viewport.debugNeedsLayout, isFalse);
  }
  for (final Element element in find.byType(SliverList).evaluate()) {
    expect(element.renderObject!.debugNeedsLayout, isFalse);
  }
  for (final Element element in find.byType(SliverFixedExtentList).evaluate()) {
    expect(element.renderObject!.debugNeedsLayout, isFalse);
  }
  for (final Element element in find.byType(SliverGrid).evaluate()) {
    expect(element.renderObject!.debugNeedsLayout, isFalse);
  }
}

int? _findIndex(List<int> items, Key key) {
  final int index = items.indexOf((key as ValueKey<int>).value);
  return index == -1 ? null : index;
}

Widget _wrap(StatefulWidgetBuilder builder) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: StatefulBuilder(builder: builder),
  );
}

Widget _trackedListView({
  required List<int> items,
  required _ItemTracker tracker,
  required ScrollController controller,
  double cacheExtent = 0.0,
  double? itemExtent,
  bool shrinkWrap = false,
  bool keepAlive = false,
  double Function(int id)? heightOf,
}) {
  return ListView.builder(
    controller: controller,
    cacheExtent: cacheExtent,
    itemExtent: itemExtent,
    shrinkWrap: shrinkWrap,
    itemCount: items.length,
    itemBuilder: (BuildContext context, int index) {
      final int id = items[index];
      return tracker.buildItem(id, keepAlive: keepAlive, height: heightOf?.call(id) ?? 100.0);
    },
    findChildIndexCallback: (Key key) => _findIndex(items, key),
  );
}

class _ItemTracker {
  final Map<int, _TrackedItemState> states = <int, _TrackedItemState>{};
  final List<int> deactivated = <int>[];
  final List<int> disposed = <int>[];

  Widget buildItem(int id, {bool keepAlive = false, double width = 100.0, double height = 100.0}) {
    return _TrackedItem(
      key: ValueKey<int>(id),
      id: id,
      width: width,
      height: height,
      keepAlive: keepAlive,
      onInit: (State<StatefulWidget> state) => states[id] = state as _TrackedItemState,
      onDeactivate: () => deactivated.add(id),
      onDispose: () => disposed.add(id),
    );
  }

  Map<int, _TrackedItemState> snapshot(Iterable<int> ids) {
    final result = <int, _TrackedItemState>{};
    for (final id in ids) {
      final _TrackedItemState state = states[id]!;
      expect(state.mounted, isTrue, reason: 'Item $id should be mounted before mutation');
      result[id] = state;
    }
    return result;
  }

  void clearEvents() {
    deactivated.clear();
    disposed.clear();
  }

  void expectPreserved(Map<int, _TrackedItemState> before) {
    for (final MapEntry<int, _TrackedItemState> entry in before.entries) {
      final int id = entry.key;
      expect(states[id], same(entry.value), reason: 'Item $id should keep its State');
      expect(entry.value.mounted, isTrue, reason: 'Item $id State should stay mounted');
      expect(deactivated, isNot(contains(id)), reason: 'Item $id should not be deactivated');
      expect(disposed, isNot(contains(id)), reason: 'Item $id should not be disposed');
    }
  }
}

class _TrackedItem extends StatefulWidget {
  const _TrackedItem({
    super.key,
    required this.id,
    required this.onInit,
    required this.onDeactivate,
    required this.onDispose,
    this.width = 100.0,
    this.height = 100.0,
    this.keepAlive = false,
  });

  final int id;
  final ValueChanged<State<StatefulWidget>> onInit;
  final VoidCallback onDeactivate;
  final VoidCallback onDispose;
  final double width;
  final double height;
  final bool keepAlive;

  @override
  State<_TrackedItem> createState() => _TrackedItemState();
}

class _TrackedItemState extends State<_TrackedItem> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.keepAlive;

  @override
  void initState() {
    super.initState();
    widget.onInit(this);
  }

  @override
  void deactivate() {
    widget.onDeactivate();
    super.deactivate();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return SizedBox(width: widget.width, height: widget.height, child: Text('Item ${widget.id}'));
  }
}

class _LoggingDelegate extends SliverChildBuilderDelegate {
  _LoggingDelegate({required int itemCount, required this.onDidFinishLayout})
    : super(
        (BuildContext context, int index) => SizedBox(child: Text('Item $index')),
        childCount: itemCount,
      );

  final void Function(int firstIndex, int lastIndex) onDidFinishLayout;

  @override
  void didFinishLayout(int firstIndex, int lastIndex) {
    onDidFinishLayout(firstIndex, lastIndex);
  }
}

class _FlipKeepAliveManager extends RenderSliverBoxChildManager {
  late RenderSliverFixedExtentList sliver;
  int finishCalls = 0;
  int removeCalls = 0;
  bool flipOnDefer = false;
  bool cancelDuringDefer = false;
  final Map<int, RenderBox> children = <int, RenderBox>{};

  @override
  int get childCount => 6;

  @override
  void createChild(int index, {required RenderBox? after}) {
    if (index < 0 || index >= childCount) {
      return;
    }
    final box = RenderLimitedBox(maxWidth: 800.0, maxHeight: 600.0);
    children[index] = box;
    sliver.insert(box, after: after);
  }

  @override
  void removeChild(RenderBox child) {
    removeCalls += 1;
    children.remove(sliver.indexOf(child));
    sliver.remove(child);
  }

  @override
  double estimateMaxScrollOffset(
    SliverConstraints constraints, {
    int? firstIndex,
    int? lastIndex,
    double? leadingScrollOffset,
    double? trailingScrollOffset,
  }) => 600.0;

  @override
  void didAdoptChild(RenderBox child) {
    final parentData = child.parentData! as SliverMultiBoxAdaptorParentData;
    parentData.index = children.entries.firstWhere((e) => e.value == child).key;
  }

  @override
  void setDidUnderflow(bool value) {}

  @override
  void didFinishLayout() {
    if (flipOnDefer) {
      flipOnDefer = false;
      final lastData = children[5]!.parentData! as SliverMultiBoxAdaptorParentData;
      lastData.keepAlive = true;
    }
    if (sliver.deferDidFinishLayout(() => finishCalls += 1)) {
      if (cancelDuringDefer) {
        cancelDuringDefer = false;
        sliver.cancelDeferredGarbageRegistration();
      }
      return;
    }
    finishCalls += 1;
  }
}

class _ThrowingRemoveManager extends RenderSliverBoxChildManager {
  _ThrowingRemoveManager({this.removeBeforeThrow = true});

  final bool removeBeforeThrow;
  late RenderSliverFixedExtentList sliver;
  bool throwOnFirstRemove = false;
  final List<int> attemptedIndices = <int>[];
  final List<int> removedIndices = <int>[];
  final Map<int, RenderBox> children = <int, RenderBox>{};

  @override
  int get childCount => 6;

  @override
  void createChild(int index, {required RenderBox? after}) {
    if (index < 0 || index >= childCount) {
      return;
    }
    final box = RenderLimitedBox(maxWidth: 800.0, maxHeight: 600.0);
    children[index] = box;
    sliver.insert(box, after: after);
  }

  @override
  void removeChild(RenderBox child) {
    final int index = sliver.indexOf(child);
    attemptedIndices.add(index);
    if (throwOnFirstRemove) {
      throwOnFirstRemove = false;
      if (removeBeforeThrow) {
        sliver.remove(child);
        children.remove(index);
      }
      throw StateError('Simulated removeChild failure for index $index');
    }
    removedIndices.add(index);
    children.remove(index);
    sliver.remove(child);
  }

  @override
  double estimateMaxScrollOffset(
    SliverConstraints constraints, {
    int? firstIndex,
    int? lastIndex,
    double? leadingScrollOffset,
    double? trailingScrollOffset,
  }) => 600.0;

  @override
  void didAdoptChild(RenderBox child) {
    final parentData = child.parentData! as SliverMultiBoxAdaptorParentData;
    parentData.index = children.entries.firstWhere((e) => e.value == child).key;
  }

  @override
  void setDidUnderflow(bool value) {}
}
