// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'semantics_tester.dart';
import 'two_dimensional_utils.dart';

class _PinnedHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _PinnedHeaderDelegate({required double height}) : minExtent = height, maxExtent = height;

  const _PinnedHeaderDelegate.collapsing({required this.minExtent, required this.maxExtent});

  @override
  final double minExtent;

  @override
  final double maxExtent;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return const SizedBox.expand();
  }

  @override
  bool shouldRebuild(covariant _PinnedHeaderDelegate oldDelegate) {
    return oldDelegate.minExtent != minExtent || oldDelegate.maxExtent != maxExtent;
  }
}

const double _kToolbarHeight = 56.0;

void main() {
  setUp(() {
    debugResetSemanticsIdCounter();
  });

  testWidgets('scrollable exposes the correct semantic actions', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(children: List<Widget>.generate(80, (int i) => Text('$i'))),
      ),
    );

    expect(
      semantics,
      includesNodeWith(
        actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
      ),
    );

    await flingUp(tester);
    expect(
      semantics,
      includesNodeWith(
        actions: <SemanticsAction>[
          SemanticsAction.scrollUp,
          SemanticsAction.scrollDown,
          SemanticsAction.scrollToOffset,
        ],
      ),
    );

    await flingDown(tester, repetitions: 2);
    expect(
      semantics,
      includesNodeWith(
        actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
      ),
    );

    await flingUp(tester, repetitions: 5);
    expect(
      semantics,
      includesNodeWith(
        actions: <SemanticsAction>[SemanticsAction.scrollDown, SemanticsAction.scrollToOffset],
      ),
    );

    await flingDown(tester);
    expect(
      semantics,
      includesNodeWith(
        actions: <SemanticsAction>[
          SemanticsAction.scrollUp,
          SemanticsAction.scrollDown,
          SemanticsAction.scrollToOffset,
        ],
      ),
    );

    semantics.dispose();
  });

  testWidgets('Vertical scrollable responds to scrollToOffset', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);
    final controller = ScrollController();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          controller: controller,
          children: List<Widget>.generate(60, (int i) => Text('$i')),
        ),
      ),
    );
    final SemanticsOwner semanticsOwner = tester.binding.pipelineOwner.semanticsOwner!;
    final int scrollableId = semantics
        .nodesWith(
          actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
        )
        .single
        .id;

    assert(controller.offset == 0);
    semanticsOwner.performAction(
      scrollableId,
      SemanticsAction.scrollToOffset,
      Float64List.fromList(<double>[123.0, 456.0]),
    );
    expect(controller.offset, 456.0);
    controller.dispose();
    semantics.dispose();
  });

  testWidgets('Horizontal scrollable responds to scrollToOffset', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);
    final controller = ScrollController();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          children: List<Widget>.generate(60, (int i) => Text('$i')),
        ),
      ),
    );
    final SemanticsOwner semanticsOwner = tester.binding.pipelineOwner.semanticsOwner!;
    final int scrollableId = semantics
        .nodesWith(
          actions: <SemanticsAction>[SemanticsAction.scrollLeft, SemanticsAction.scrollToOffset],
        )
        .single
        .id;

    assert(controller.offset == 0);
    semanticsOwner.performAction(
      scrollableId,
      SemanticsAction.scrollToOffset,
      Float64List.fromList(<double>[123.0, 456.0]),
    );
    expect(controller.offset, 123.0);
    controller.dispose();
    semantics.dispose();
  });

  testWidgets('Unscrollable scrollable does not respond to scrollToOffset', (
    WidgetTester tester,
  ) async {
    final semantics = SemanticsTester(tester);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(children: List<Widget>.generate(3, (int i) => Text('$i'))),
      ),
    );
    expect(
      semantics.nodesWith(
        actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
      ),
      isEmpty,
    );
    semantics.dispose();
  });

  testWidgets('Scrollable exposes implicit scrolling before dimensions are available', (
    WidgetTester tester,
  ) async {
    final semantics = SemanticsTester(tester);
    final controller = _NoDimensionsDuringSemanticsScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          controller: controller,
          children: List<Widget>.generate(60, (int i) => Text('$i')),
        ),
      ),
    );

    expect(semantics, includesNodeWith(flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling]));
    expect(
      semantics.nodesWith(
        actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
      ),
      isEmpty,
    );
    semantics.dispose();
  });

  testWidgets('scrollToOffset respects implicit scrolling configuration', (
    WidgetTester tester,
  ) async {
    final semantics = SemanticsTester(tester);
    final ScrollPhysics physics = _NoImplicitScrollingScrollPhysics();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          physics: physics,
          children: List<Widget>.generate(60, (int i) => Text('$i')),
        ),
      ),
    );
    expect(
      semantics.nodesWith(
        actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
      ),
      isEmpty,
    );
    semantics.dispose();
  });

  testWidgets('showOnScreen works in scrollable', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester); // enables semantics tree generation

    const kItemHeight = 40.0;

    final containers = List<Widget>.generate(
      80,
      (int i) => MergeSemantics(
        child: SizedBox(
          height: kItemHeight,
          child: Text('container $i', textDirection: TextDirection.ltr),
        ),
      ),
    );

    final scrollController = ScrollController(initialScrollOffset: kItemHeight / 2);
    addTearDown(scrollController.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(controller: scrollController, children: containers),
      ),
    );

    expect(scrollController.offset, kItemHeight / 2);

    final int firstContainerId = tester
        .renderObject(find.byWidget(containers.first))
        .debugSemantics!
        .id;
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      firstContainerId,
      SemanticsAction.showOnScreen,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));

    expect(scrollController.offset, 0.0);

    semantics.dispose();
  });

  testWidgets('showOnScreen works with pinned app bar and sliver list', (
    WidgetTester tester,
  ) async {
    final semantics = SemanticsTester(tester); // enables semantics tree generation

    const kItemHeight = 100.0;
    const kExpandedAppBarHeight = 56.0;

    final containers = List<Widget>.generate(
      80,
      (int i) => MergeSemantics(
        child: SizedBox(height: kItemHeight, child: Text('container $i')),
      ),
    );

    final scrollController = ScrollController(initialScrollOffset: kItemHeight / 2);
    addTearDown(scrollController.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: const Locale('en', 'us'),
          delegates: const <LocalizationsDelegate<dynamic>>[DefaultWidgetsLocalizations.delegate],
          child: MediaQuery(
            data: const MediaQueryData(),
            child: Scrollable(
              controller: scrollController,
              viewportBuilder: (BuildContext context, ViewportOffset offset) {
                return Viewport(
                  offset: offset,
                  slivers: <Widget>[
                    const SliverPersistentHeader(
                      pinned: true,
                      delegate: _PinnedHeaderDelegate(height: kExpandedAppBarHeight),
                    ),
                    SliverList.list(children: containers),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    expect(scrollController.offset, kItemHeight / 2);

    final int firstContainerId = tester
        .renderObject(find.byWidget(containers.first))
        .debugSemantics!
        .id;
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      firstContainerId,
      SemanticsAction.showOnScreen,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(tester.getTopLeft(find.byWidget(containers.first)).dy, kExpandedAppBarHeight);

    semantics.dispose();
  });

  testWidgets('showOnScreen works with pinned app bar and individual slivers', (
    WidgetTester tester,
  ) async {
    final semantics = SemanticsTester(tester); // enables semantics tree generation

    const kItemHeight = 100.0;
    const kExpandedAppBarHeight = 256.0;

    final children = <Widget>[];
    final slivers = List<Widget>.generate(30, (int i) {
      final Widget child = MergeSemantics(child: SizedBox(height: 72.0, child: Text('Item $i')));
      children.add(child);
      return SliverToBoxAdapter(child: child);
    });

    final scrollController = ScrollController(initialScrollOffset: 2.5 * kItemHeight);
    addTearDown(scrollController.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(),
          child: Localizations(
            locale: const Locale('en', 'us'),
            delegates: const <LocalizationsDelegate<dynamic>>[DefaultWidgetsLocalizations.delegate],
            child: Scrollable(
              controller: scrollController,
              viewportBuilder: (BuildContext context, ViewportOffset offset) {
                return Viewport(
                  offset: offset,
                  slivers: <Widget>[
                    const SliverPersistentHeader(
                      pinned: true,
                      delegate: _PinnedHeaderDelegate.collapsing(
                        minExtent: _kToolbarHeight,
                        maxExtent: kExpandedAppBarHeight,
                      ),
                    ),
                    ...slivers,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    expect(scrollController.offset, 2.5 * kItemHeight);

    final int id0 = tester.renderObject(find.byWidget(children[0])).debugSemantics!.id;
    tester.binding.pipelineOwner.semanticsOwner!.performAction(id0, SemanticsAction.showOnScreen);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(tester.getTopLeft(find.byWidget(children[0])).dy, _kToolbarHeight);

    semantics.dispose();
  });

  testWidgets('correct scrollProgress', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(children: List<Widget>.generate(80, (int i) => Text('$i'))),
      ),
    );

    expect(
      semantics,
      includesNodeWith(
        scrollExtentMin: 0.0,
        scrollPosition: 0.0,
        scrollExtentMax: 520.0,
        actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
      ),
    );

    await flingUp(tester);

    expect(
      semantics,
      includesNodeWith(
        scrollExtentMin: 0.0,
        scrollPosition: 394.3,
        scrollExtentMax: 520.0,
        actions: <SemanticsAction>[
          SemanticsAction.scrollUp,
          SemanticsAction.scrollDown,
          SemanticsAction.scrollToOffset,
        ],
      ),
    );

    await flingUp(tester);

    expect(
      semantics,
      includesNodeWith(
        scrollExtentMin: 0.0,
        scrollPosition: 520.0,
        scrollExtentMax: 520.0,
        actions: <SemanticsAction>[SemanticsAction.scrollDown, SemanticsAction.scrollToOffset],
      ),
    );

    semantics.dispose();
  });

  testWidgets('correct scrollProgress for unbound', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          dragStartBehavior: DragStartBehavior.down,
          itemExtent: 20.0,
          itemBuilder: (BuildContext context, int index) {
            return Text('entry $index');
          },
        ),
      ),
    );

    expect(
      semantics,
      includesNodeWith(
        scrollExtentMin: 0.0,
        scrollPosition: 0.0,
        scrollExtentMax: double.infinity,
        actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
      ),
    );

    await flingUp(tester);

    expect(
      semantics,
      includesNodeWith(
        scrollExtentMin: 0.0,
        scrollPosition: 394.3,
        scrollExtentMax: double.infinity,
        actions: <SemanticsAction>[
          SemanticsAction.scrollUp,
          SemanticsAction.scrollDown,
          SemanticsAction.scrollToOffset,
        ],
      ),
    );

    await flingUp(tester);

    expect(
      semantics,
      includesNodeWith(
        scrollExtentMin: 0.0,
        scrollPosition: 788.6,
        scrollExtentMax: double.infinity,
        actions: <SemanticsAction>[
          SemanticsAction.scrollUp,
          SemanticsAction.scrollDown,
          SemanticsAction.scrollToOffset,
        ],
      ),
    );

    semantics.dispose();
  });

  testWidgets('Semantics tree is populated mid-scroll', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);

    final children = List<Widget>.generate(
      80,
      (int i) => SizedBox(height: 40.0, child: Text('Item $i')),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(children: children),
      ),
    );

    final TestGesture gesture = await tester.startGesture(tester.getCenter(find.byType(ListView)));
    await gesture.moveBy(const Offset(0.0, -40.0));
    await tester.pump();

    expect(semantics, includesNodeWith(label: 'Item 1'));
    expect(semantics, includesNodeWith(label: 'Item 2'));
    expect(semantics, includesNodeWith(label: 'Item 3'));

    semantics.dispose();
  });

  testWidgets('Can toggle semantics on, off, on without crash', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          children: List<Widget>.generate(40, (int i) {
            return SizedBox(height: 400.0, child: Text('item $i'));
          }),
        ),
      ),
    );

    final expectedSemantics = TestSemantics.root(
      children: <TestSemantics>[
        TestSemantics.rootChild(
          children: <TestSemantics>[
            TestSemantics(
              flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
              actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
              children: <TestSemantics>[
                TestSemantics(label: r'item 0', textDirection: TextDirection.ltr),
                TestSemantics(label: r'item 1', textDirection: TextDirection.ltr),
                TestSemantics(flags: <SemanticsFlag>[SemanticsFlag.isHidden], label: r'item 2'),
              ],
            ),
          ],
        ),
      ],
    );

    // Start with semantics off.
    expect(tester.binding.pipelineOwner.semanticsOwner, isNull);

    // Semantics on
    var semantics = SemanticsTester(tester);
    await tester.pumpAndSettle();
    expect(tester.binding.pipelineOwner.semanticsOwner, isNotNull);
    expect(
      semantics,
      hasSemantics(expectedSemantics, ignoreId: true, ignoreRect: true, ignoreTransform: true),
    );

    // Semantics off
    semantics.dispose();
    await tester.pumpAndSettle();
    expect(tester.binding.pipelineOwner.semanticsOwner, isNull);

    // Semantics on
    semantics = SemanticsTester(tester);
    await tester.pumpAndSettle();
    expect(tester.binding.pipelineOwner.semanticsOwner, isNotNull);
    expect(
      semantics,
      hasSemantics(expectedSemantics, ignoreId: true, ignoreRect: true, ignoreTransform: true),
    );

    semantics.dispose();
  }, semanticsEnabled: false);

  group('showOnScreen', () {
    const kItemHeight = 100.0;

    late List<Widget> children;
    late ScrollController scrollController;
    late Widget widgetUnderTest;

    setUp(() {
      children = List<Widget>.generate(10, (int i) {
        return MergeSemantics(
          child: SizedBox(height: kItemHeight, child: Text('container $i')),
        );
      });

      scrollController = ScrollController(initialScrollOffset: kItemHeight / 2);

      widgetUnderTest = Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            height: 2 * kItemHeight,
            child: ListView(controller: scrollController, children: children),
          ),
        ),
      );
    });

    testWidgets('brings item above leading edge to leading edge', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester); // enables semantics tree generation

      await tester.pumpWidget(widgetUnderTest);

      expect(scrollController.offset, kItemHeight / 2);

      final int firstContainerId = tester
          .renderObject(find.byWidget(children.first))
          .debugSemantics!
          .id;
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        firstContainerId,
        SemanticsAction.showOnScreen,
      );
      await tester.pumpAndSettle();

      expect(scrollController.offset, 0.0);

      semantics.dispose();
    });

    testWidgets('brings item below trailing edge to trailing edge', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester); // enables semantics tree generation

      await tester.pumpWidget(widgetUnderTest);

      expect(scrollController.offset, kItemHeight / 2);

      final int firstContainerId = tester
          .renderObject(find.byWidget(children[2]))
          .debugSemantics!
          .id;
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        firstContainerId,
        SemanticsAction.showOnScreen,
      );
      await tester.pumpAndSettle();

      expect(scrollController.offset, kItemHeight);

      semantics.dispose();
    });

    testWidgets('does not change position of items already fully on-screen', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester); // enables semantics tree generation

      await tester.pumpWidget(widgetUnderTest);

      expect(scrollController.offset, kItemHeight / 2);

      final int firstContainerId = tester
          .renderObject(find.byWidget(children[1]))
          .debugSemantics!
          .id;
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        firstContainerId,
        SemanticsAction.showOnScreen,
      );
      await tester.pumpAndSettle();

      expect(scrollController.offset, kItemHeight / 2);

      semantics.dispose();
    });
  });

  group('showOnScreen with negative children', () {
    const kItemHeight = 100.0;

    late List<Widget> children;
    late ScrollController scrollController;
    late Widget widgetUnderTest;

    setUp(() {
      final Key center = GlobalKey();

      children = List<Widget>.generate(10, (int i) {
        return SliverToBoxAdapter(
          key: i == 5 ? center : null,
          child: MergeSemantics(
            key: ValueKey<int>(i),
            child: SizedBox(height: kItemHeight, child: Text('container $i')),
          ),
        );
      });

      scrollController = ScrollController(initialScrollOffset: -2.5 * kItemHeight);

      // 'container 0' is at offset -500
      // 'container 1' is at offset -400
      // 'container 2' is at offset -300
      // 'container 3' is at offset -200
      // 'container 4' is at offset -100
      // 'container 5' is at offset 0

      widgetUnderTest = Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            height: 2 * kItemHeight,
            child: Scrollable(
              controller: scrollController,
              viewportBuilder: (BuildContext context, ViewportOffset offset) {
                return Viewport(
                  cacheExtent: 0.0,
                  offset: offset,
                  center: center,
                  slivers: children,
                );
              },
            ),
          ),
        ),
      );
    });

    tearDown(() {
      scrollController.dispose();
    });

    testWidgets('brings item above leading edge to leading edge', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester); // enables semantics tree generation

      await tester.pumpWidget(widgetUnderTest);

      expect(scrollController.offset, -250.0);

      final int firstContainerId = tester
          .renderObject(find.byKey(const ValueKey<int>(2)))
          .debugSemantics!
          .id;
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        firstContainerId,
        SemanticsAction.showOnScreen,
      );
      await tester.pumpAndSettle();

      expect(scrollController.offset, -300.0);

      semantics.dispose();
    });

    testWidgets('brings item below trailing edge to trailing edge', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester); // enables semantics tree generation

      await tester.pumpWidget(widgetUnderTest);

      expect(scrollController.offset, -250.0);

      final int firstContainerId = tester
          .renderObject(find.byKey(const ValueKey<int>(4)))
          .debugSemantics!
          .id;
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        firstContainerId,
        SemanticsAction.showOnScreen,
      );
      await tester.pumpAndSettle();

      expect(scrollController.offset, -200.0);

      semantics.dispose();
    });

    testWidgets('does not change position of items already fully on-screen', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester); // enables semantics tree generation

      await tester.pumpWidget(widgetUnderTest);

      expect(scrollController.offset, -250.0);

      final int firstContainerId = tester
          .renderObject(find.byKey(const ValueKey<int>(3)))
          .debugSemantics!
          .id;
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        firstContainerId,
        SemanticsAction.showOnScreen,
      );
      await tester.pumpAndSettle();

      expect(scrollController.offset, -250.0);

      semantics.dispose();
    });
  });

  testWidgets(
    'transform of inner node from useTwoPaneSemantics scrolls correctly with nested scrollables',
    (WidgetTester tester) async {
      final semantics = SemanticsTester(tester); // enables semantics tree generation

      // Context: https://github.com/flutter/flutter/issues/61631
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SingleChildScrollView(
            child: ListView(
              shrinkWrap: true,
              children: <Widget>[for (int i = 0; i < 50; ++i) Text('$i')],
            ),
          ),
        ),
      );

      final SemanticsNode rootScrollNode = semantics
          .nodesWith(
            actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
          )
          .single;
      final SemanticsNode innerListPane = semantics
          .nodesWith(ancestor: rootScrollNode, scrollExtentMax: 0)
          .single;
      final SemanticsNode outerListPane = innerListPane.parent!;
      final List<SemanticsNode> hiddenNodes = semantics
          .nodesWith(flags: <SemanticsFlag>[SemanticsFlag.isHidden])
          .toList();

      // This test is only valid if some children are offscreen.
      // Increase the number of Text children if this assert fails.
      assert(hiddenNodes.length >= 3);

      // Scroll to end -> beginning -> middle to test both directions.
      final targetNodes = <SemanticsNode>[
        hiddenNodes.last,
        hiddenNodes.first,
        hiddenNodes[hiddenNodes.length ~/ 2],
      ];

      expect(nodeGlobalRect(innerListPane), nodeGlobalRect(outerListPane));

      for (final node in targetNodes) {
        tester.binding.pipelineOwner.semanticsOwner!.performAction(
          node.id,
          SemanticsAction.showOnScreen,
        );
        await tester.pumpAndSettle();

        expect(nodeGlobalRect(innerListPane), nodeGlobalRect(outerListPane));
      }

      semantics.dispose();
    },
  );

  group('semantic scroll actions do not overscroll at the boundaries', () {
    // Bouncing ListView, tracking the extreme offsets seen.
    Future<(ScrollController, int Function(), List<double>)> pumpList(
      WidgetTester tester, {
      required SemanticsTester semantics,
    }) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final extremes = <double>[0.0, 0.0]; // [minObserved, maxObserved]
      controller.addListener(() {
        extremes[0] = controller.offset < extremes[0] ? controller.offset : extremes[0];
        extremes[1] = controller.offset > extremes[1] ? controller.offset : extremes[1];
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ListView(
            controller: controller,
            physics: const BouncingScrollPhysics(),
            children: List<Widget>.generate(
              80,
              (int i) => SizedBox(height: 40.0, child: Text('$i')),
            ),
          ),
        ),
      );

      // Inside the bounds the node exposes both directions plus scrollToOffset.
      int scrollableId() => semantics
          .nodesWith(
            actions: <SemanticsAction>[
              SemanticsAction.scrollUp,
              SemanticsAction.scrollDown,
              SemanticsAction.scrollToOffset,
            ],
          )
          .single
          .id;

      return (controller, scrollableId, extremes);
    }

    testWidgets('scroll up near the max extent clamps instead of overscrolling', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final (ScrollController controller, int Function() scrollableId, List<double> extremes) =
          await pumpList(tester, semantics: semantics);

      final double maxExtent = controller.position.maxScrollExtent;
      // Less room left than one semantic scroll step (size * scrollFactor).
      controller.jumpTo(maxExtent - 10.0);
      await tester.pump();

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        scrollableId(),
        SemanticsAction.scrollUp,
      );
      await tester.pumpAndSettle();

      // Never went past the edge, and settled on it.
      expect(extremes[1], lessThanOrEqualTo(maxExtent));
      expect(controller.offset, moreOrLessEquals(maxExtent));

      semantics.dispose();
    });

    testWidgets('scroll down near the min extent clamps instead of overscrolling', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final (ScrollController controller, int Function() scrollableId, List<double> extremes) =
          await pumpList(tester, semantics: semantics);

      final double minExtent = controller.position.minScrollExtent;
      controller.jumpTo(minExtent + 10.0);
      await tester.pump();

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        scrollableId(),
        SemanticsAction.scrollDown,
      );
      await tester.pumpAndSettle();

      // Never went past the edge, and settled on it.
      expect(extremes[0], greaterThanOrEqualTo(minExtent));
      expect(controller.offset, moreOrLessEquals(minExtent));

      semantics.dispose();
    });

    testWidgets('mid-list semantic scroll still scrolls and stays in bounds', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final (ScrollController controller, int Function() scrollableId, List<double> extremes) =
          await pumpList(tester, semantics: semantics);

      final double maxExtent = controller.position.maxScrollExtent;
      controller.jumpTo(maxExtent / 2.0);
      await tester.pump();
      final double before = controller.offset;

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        scrollableId(),
        SemanticsAction.scrollUp,
      );
      await tester.pumpAndSettle();

      // Still scrolled towards the end, and stayed in range.
      expect(controller.offset, greaterThan(before));
      expect(extremes[1], lessThanOrEqualTo(maxExtent));
      expect(controller.offset, lessThanOrEqualTo(maxExtent));

      semantics.dispose();
    });

    testWidgets('does not make a NeverScrollable view scrollable', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(accessibleNavigation: true),
            child: ListView(
              controller: controller,
              physics: const NeverScrollableScrollPhysics(),
              children: List<Widget>.generate(
                80,
                (int i) => SizedBox(height: 40.0, child: Text('$i')),
              ),
            ),
          ),
        ),
      );

      // Accessible navigation must not alter the effective physics, otherwise
      // a non-scrollable view would gain implicit scrolling (onScrollToOffset).
      expect(controller.position.physics, isA<NeverScrollableScrollPhysics>());
      expect(
        semantics.nodesWith(actions: <SemanticsAction>[SemanticsAction.scrollToOffset]),
        isEmpty,
      );

      semantics.dispose();
    });

    testWidgets('semantic scrolls land exactly on the scroll extents of a short list', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final extremes = <double>[0.0, 0.0]; // [minObserved, maxObserved]
      controller.addListener(() {
        extremes[0] = controller.offset < extremes[0] ? controller.offset : extremes[0];
        extremes[1] = controller.offset > extremes[1] ? controller.offset : extremes[1];
      });

      // The content is only 200 pixels taller than the 600 pixel viewport, so
      // a single semantic scroll (80% of the viewport) crosses the full scroll
      // extent in either direction.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(accessibleNavigation: true),
            child: ListView(
              controller: controller,
              physics: const BouncingScrollPhysics(),
              children: List<Widget>.generate(
                20,
                (int i) => SizedBox(height: 40.0, child: Text('$i')),
              ),
            ),
          ),
        ),
      );

      final double minExtent = controller.position.minScrollExtent;
      final double maxExtent = controller.position.maxScrollExtent;
      expect(controller.offset, minExtent);

      // At the top only the forward action is exposed.
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semantics
            .nodesWith(
              actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
            )
            .single
            .id,
        SemanticsAction.scrollUp,
      );
      await tester.pumpAndSettle();

      expect(controller.offset, maxExtent);

      // Landing exactly on the max extent leaves only the backward action.
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semantics
            .nodesWith(
              actions: <SemanticsAction>[
                SemanticsAction.scrollDown,
                SemanticsAction.scrollToOffset,
              ],
            )
            .single
            .id,
        SemanticsAction.scrollDown,
      );
      await tester.pumpAndSettle();

      expect(controller.offset, minExtent);
      // The position never left the scrollable range.
      expect(extremes[0], minExtent);
      expect(extremes[1], maxExtent);

      semantics.dispose();
    });

    testWidgets('ClampingScrollPhysics still dispatches OverscrollNotification at the boundary', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController(initialScrollOffset: 190.0);
      addTearDown(controller.dispose);
      final overscrolls = <OverscrollNotification>[];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: NotificationListener<OverscrollNotification>(
            onNotification: (OverscrollNotification notification) {
              overscrolls.add(notification);
              return false;
            },
            child: ListView(
              controller: controller,
              physics: const ClampingScrollPhysics(),
              children: List<Widget>.generate(
                20,
                (int i) => SizedBox(height: 40.0, child: Text('$i')),
              ),
            ),
          ),
        ),
      );
      expect(controller.position.maxScrollExtent, 200.0);

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semantics
            .nodesWith(
              actions: <SemanticsAction>[
                SemanticsAction.scrollUp,
                SemanticsAction.scrollDown,
                SemanticsAction.scrollToOffset,
              ],
            )
            .single
            .id,
        SemanticsAction.scrollUp,
      );
      await tester.pumpAndSettle();

      expect(controller.offset, 200.0);
      expect(overscrolls, isNotEmpty);

      semantics.dispose();
    });

    testWidgets('clamps the horizontal axis of a TwoDimensionalScrollable with diagonal dragging', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final horizontalController = ScrollController(initialScrollOffset: 190.0);
      final verticalController = ScrollController();
      addTearDown(horizontalController.dispose);
      addTearDown(verticalController.dispose);

      // A 1000 by 1000 table in an 800 by 600 viewport.
      final delegate = TwoDimensionalChildBuilderDelegate(
        maxXIndex: 4,
        maxYIndex: 4,
        builder: (BuildContext context, ChildVicinity vicinity) {
          return const SizedBox.square(dimension: 200.0);
        },
      );
      addTearDown(delegate.dispose);

      var maxHorizontalObserved = 190.0;
      horizontalController.addListener(() {
        if (horizontalController.offset > maxHorizontalObserved) {
          maxHorizontalObserved = horizontalController.offset;
        }
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(accessibleNavigation: true),
            child: SimpleBuilderTableView(
              diagonalDragBehavior: DiagonalDragBehavior.free,
              horizontalDetails: ScrollableDetails.horizontal(
                controller: horizontalController,
                physics: const BouncingScrollPhysics(),
              ),
              verticalDetails: ScrollableDetails.vertical(
                controller: verticalController,
                physics: const BouncingScrollPhysics(),
              ),
              delegate: delegate,
            ),
          ),
        ),
      );
      expect(horizontalController.position.maxScrollExtent, 200.0);
      expect(horizontalController.offset, 190.0);

      // The pan gesture recognizer of the vertical scrollable handles both
      // axes.
      tester
          .state<RawGestureDetectorState>(find.byType(RawGestureDetector).first)
          .replaceSemanticsActions(<SemanticsAction>{
            SemanticsAction.scrollUp,
            SemanticsAction.scrollDown,
            SemanticsAction.scrollLeft,
            SemanticsAction.scrollRight,
          });
      await tester.pump();

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semantics
            .nodesWith(
              actions: <SemanticsAction>[
                SemanticsAction.scrollUp,
                SemanticsAction.scrollDown,
                SemanticsAction.scrollLeft,
                SemanticsAction.scrollRight,
                SemanticsAction.scrollToOffset,
              ],
            )
            .single
            .id,
        SemanticsAction.scrollLeft,
      );
      await tester.pumpAndSettle();

      expect(horizontalController.offset, 200.0);
      expect(maxHorizontalObserved, 200.0);

      semantics.dispose();
    });

    testWidgets('stops at the estimated max extent then continues on the next scroll', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(accessibleNavigation: true),
            child: ListView.builder(
              controller: controller,
              cacheExtent: 0.0,
              physics: const BouncingScrollPhysics(),
              itemCount: 9,
              itemBuilder: (BuildContext context, int index) {
                return SizedBox(height: index < 8 ? 80.0 : 800.0, child: Text('Item $index'));
              },
            ),
          ),
        ),
      );
      // The last item is not laid out yet, so its extent is underestimated.
      expect(controller.position.maxScrollExtent, 120.0);

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semantics
            .nodesWith(
              actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
            )
            .single
            .id,
        SemanticsAction.scrollUp,
      );
      // Perform the whole scroll in a single frame, so that the last item is
      // only laid out after it.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(controller.offset, 120.0);
      expect(controller.position.maxScrollExtent, 840.0);

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semantics
            .nodesWith(
              actions: <SemanticsAction>[
                SemanticsAction.scrollUp,
                SemanticsAction.scrollDown,
                SemanticsAction.scrollToOffset,
              ],
            )
            .single
            .id,
        SemanticsAction.scrollUp,
      );
      await tester.pumpAndSettle();

      expect(controller.offset, 600.0);

      semantics.dispose();
    });

    testWidgets('does not reverse direction when the position is already out of range', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(accessibleNavigation: true),
            child: ListView(
              controller: controller,
              physics: const BouncingScrollPhysics(),
              children: List<Widget>.generate(
                20,
                (int i) => SizedBox(height: 40.0, child: Text('$i')),
              ),
            ),
          ),
        ),
      );

      controller.jumpTo(100.0);
      await tester.pump();

      final int scrollableId = semantics
          .nodesWith(
            actions: <SemanticsAction>[
              SemanticsAction.scrollUp,
              SemanticsAction.scrollDown,
              SemanticsAction.scrollToOffset,
            ],
          )
          .single
          .id;

      // Overscroll past the min extent with a pointer drag.
      final TestGesture gesture = await tester.startGesture(const Offset(400.0, 300.0));
      await gesture.moveBy(const Offset(0.0, 160.0));
      await gesture.up();
      final double overscrolledOffset = controller.offset;
      expect(overscrolledOffset, lessThan(0.0));

      var scrolledBy = 0.0;
      controller.addListener(() {
        scrolledBy = controller.offset - overscrolledOffset;
      });

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        scrollableId,
        SemanticsAction.scrollDown,
      );
      expect(scrolledBy, lessThanOrEqualTo(0.0));

      await tester.pumpAndSettle();
      expect(controller.offset, 0.0);

      semantics.dispose();
    });

    testWidgets('clamps both axes of a TwoDimensionalScrollable without diagonal dragging', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final horizontalController = ScrollController(initialScrollOffset: 190.0);
      final verticalController = ScrollController(initialScrollOffset: 390.0);
      addTearDown(horizontalController.dispose);
      addTearDown(verticalController.dispose);

      // A 1000 by 1000 table in an 800 by 600 viewport.
      final delegate = TwoDimensionalChildBuilderDelegate(
        maxXIndex: 4,
        maxYIndex: 4,
        builder: (BuildContext context, ChildVicinity vicinity) {
          return const SizedBox.square(dimension: 200.0);
        },
      );
      addTearDown(delegate.dispose);

      var maxHorizontalObserved = 190.0;
      horizontalController.addListener(() {
        if (horizontalController.offset > maxHorizontalObserved) {
          maxHorizontalObserved = horizontalController.offset;
        }
      });
      var maxVerticalObserved = 390.0;
      verticalController.addListener(() {
        if (verticalController.offset > maxVerticalObserved) {
          maxVerticalObserved = verticalController.offset;
        }
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SimpleBuilderTableView(
            horizontalDetails: ScrollableDetails.horizontal(
              controller: horizontalController,
              physics: const BouncingScrollPhysics(),
            ),
            verticalDetails: ScrollableDetails.vertical(
              controller: verticalController,
              physics: const BouncingScrollPhysics(),
            ),
            delegate: delegate,
          ),
        ),
      );
      expect(horizontalController.position.maxScrollExtent, 200.0);
      expect(verticalController.position.maxScrollExtent, 400.0);

      // Each axis has its own scrollable, which exposes its own actions.
      int idOfNodeWith(SemanticsAction action) {
        final ids = <int>[];
        bool visit(SemanticsNode node) {
          if (node.getSemanticsData().hasAction(action)) {
            ids.add(node.id);
          }
          node.visitChildren(visit);
          return true;
        }

        visit(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
        return ids.single;
      }

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        idOfNodeWith(SemanticsAction.scrollLeft),
        SemanticsAction.scrollLeft,
      );
      await tester.pumpAndSettle();

      expect(horizontalController.offset, 200.0);
      expect(maxHorizontalObserved, 200.0);
      expect(verticalController.offset, 390.0);

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        idOfNodeWith(SemanticsAction.scrollUp),
        SemanticsAction.scrollUp,
      );
      await tester.pumpAndSettle();

      expect(verticalController.offset, 400.0);
      expect(maxVerticalObserved, 400.0);
      expect(horizontalController.offset, 200.0);

      semantics.dispose();
    });

    testWidgets('stays in range when the next layout shrinks the max extent', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      var trailingHeight = 300.0;
      late StateSetter updateState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              updateState = setState;
              return ListView(
                controller: controller,
                physics: const BouncingScrollPhysics(),
                children: <Widget>[
                  const SizedBox(height: 300.0, child: Text('A')),
                  const SizedBox(height: 300.0, child: Text('B')),
                  SizedBox(height: trailingHeight, child: const Text('C')),
                ],
              );
            },
          ),
        ),
      );
      expect(controller.position.maxScrollExtent, 300.0);
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semantics
            .nodesWith(
              actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
            )
            .single
            .id,
        SemanticsAction.scrollUp,
      );
      await tester.pump();
      // The content shrinks in the same frame as the semantic scroll.
      updateState(() {
        trailingHeight = 150.0;
      });
      // Perform the whole scroll in this frame.
      await tester.pump(const Duration(milliseconds: 300));

      // Lands on the new max extent without bouncing back to it.
      expect(controller.position.maxScrollExtent, 150.0);
      expect(controller.offset, 150.0);

      await tester.pumpAndSettle();
      expect(controller.offset, 150.0);

      semantics.dispose();
    });

    testWidgets('stays in range when the next layout grows the min extent', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController(initialScrollOffset: 100.0);
      addTearDown(controller.dispose);

      const centerKey = ValueKey<String>('center');
      var leadingHeight = 300.0;
      late StateSetter updateState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              updateState = setState;
              return CustomScrollView(
                controller: controller,
                physics: const BouncingScrollPhysics(),
                center: centerKey,
                slivers: <Widget>[
                  SliverToBoxAdapter(child: SizedBox(height: leadingHeight)),
                  const SliverToBoxAdapter(key: centerKey, child: SizedBox(height: 1200.0)),
                ],
              );
            },
          ),
        ),
      );
      expect(controller.position.minScrollExtent, -300.0);
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semantics
            .nodesWith(
              actions: <SemanticsAction>[
                SemanticsAction.scrollUp,
                SemanticsAction.scrollDown,
                SemanticsAction.scrollToOffset,
              ],
            )
            .single
            .id,
        SemanticsAction.scrollDown,
      );
      await tester.pump();
      // The content before the center shrinks in the same frame as the
      // semantic scroll.
      updateState(() {
        leadingHeight = 100.0;
      });
      // Perform the whole scroll in this frame.
      await tester.pump(const Duration(milliseconds: 300));

      // Lands on the new min extent without bouncing back to it.
      expect(controller.position.minScrollExtent, -100.0);
      expect(controller.offset, -100.0);

      await tester.pumpAndSettle();
      expect(controller.offset, -100.0);

      semantics.dispose();
    });

    testWidgets('stays in range when the layout corrects the offset after a semantic scroll', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      var item0Height = 100.0;
      var middleHeight = 300.0;
      late StateSetter updateState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              height: 350.0,
              width: 400.0,
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  updateState = setState;
                  return ListView.builder(
                    controller: controller,
                    cacheExtent: 0.0,
                    physics: const BouncingScrollPhysics(),
                    itemCount: 7,
                    itemBuilder: (BuildContext context, int index) {
                      final double height = switch (index) {
                        0 => item0Height,
                        1 => middleHeight,
                        2 => 100.0,
                        _ => 10.0,
                      };
                      return SizedBox(height: height, child: Text('Item $index'));
                    },
                  );
                },
              ),
            ),
          ),
        ),
      );

      // Scrolls the first item out of the viewport, so it is garbage collected.
      controller.jumpTo(120.0);
      await tester.pump();

      final int scrollableId = semantics
          .nodesWith(
            actions: <SemanticsAction>[
              SemanticsAction.scrollUp,
              SemanticsAction.scrollDown,
              SemanticsAction.scrollToOffset,
            ],
          )
          .single
          .id;
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        scrollableId,
        SemanticsAction.scrollDown,
      );
      await tester.pump();
      // The first item grows while it is not laid out, so the sliver corrects
      // the scroll offset once the semantic scroll brings it back. The content
      // after it shrinks in the same frame.
      updateState(() {
        item0Height = 1100.0;
        middleHeight = 50.0;
      });
      // Perform the whole scroll in this frame.
      await tester.pump(const Duration(milliseconds: 300));

      expect(controller.position.maxScrollExtent, 940.0);
      expect(controller.offset, 940.0);

      await tester.pumpAndSettle();
      expect(controller.offset, 940.0);

      semantics.dispose();
    });

    testWidgets('does not clamp a pointer drag that follows a semantic scroll', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      var trailingHeight = 300.0;
      late StateSetter updateState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              updateState = setState;
              return ListView(
                controller: controller,
                physics: const BouncingScrollPhysics(),
                children: <Widget>[
                  const SizedBox(height: 300.0, child: Text('A')),
                  const SizedBox(height: 300.0, child: Text('B')),
                  SizedBox(height: trailingHeight, child: const Text('C')),
                ],
              );
            },
          ),
        ),
      );

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semantics
            .nodesWith(
              actions: <SemanticsAction>[SemanticsAction.scrollUp, SemanticsAction.scrollToOffset],
            )
            .single
            .id,
        SemanticsAction.scrollUp,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(controller.offset, 300.0);

      // A pointer drag takes over before the next frame, and the content
      // shrinks in that frame.
      final TestGesture gesture = await tester.startGesture(const Offset(400.0, 300.0));
      await gesture.moveBy(const Offset(0.0, 88.0));
      final double draggedOffset = controller.offset;
      expect(draggedOffset, greaterThan(150.0));
      updateState(() {
        trailingHeight = 150.0;
      });
      await tester.pump();

      // The content stays under the pointer, past the new max extent.
      expect(controller.position.maxScrollExtent, 150.0);
      expect(controller.offset, moreOrLessEquals(draggedOffset));

      await gesture.up();
      await tester.pumpAndSettle();
      expect(controller.offset, 150.0);

      semantics.dispose();
    });
  });

  testWidgets(
    'BouncingScrollPhysics allows overscroll drag on short list when accessibleNavigation is true',
    (WidgetTester tester) async {
      // A drag past the leading edge of a short bouncing list must still
      // produce negative overscroll (which gestures like pull-to-refresh
      // depend on) when a screen reader is active.
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var minOffset = 0.0;
      controller.addListener(() {
        minOffset = controller.offset < minOffset ? controller.offset : minOffset;
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(accessibleNavigation: true),
            child: ListView(
              controller: controller,
              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
              children: const <Widget>[SizedBox(height: 50.0, child: Text('Short List Item'))],
            ),
          ),
        ),
      );

      // Drag down past the top edge.
      await tester.drag(find.text('Short List Item'), const Offset(0.0, 100.0));
      await tester.pump();

      expect(minOffset, lessThan(0.0));

      await tester.pumpAndSettle();
    },
  );

  testWidgets('scroll feed keeps child actions and boundary nodes with accessibleNavigation', (
    WidgetTester tester,
  ) async {
    // The children of a bouncing scroll view and their semantics actions must
    // be unaffected by a screen reader being active.
    final semantics = SemanticsTester(tester);
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(accessibleNavigation: true),
          child: ListView.builder(
            controller: controller,
            physics: const BouncingScrollPhysics(),
            itemCount: 3,
            itemBuilder: (BuildContext context, int index) {
              final int itemNumber = index + 1;
              return SizedBox(
                height: 400.0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Semantics(
                      label: 'Video content',
                      onTapHint: 'Toggle mute',
                      onLongPressHint: 'Pause video',
                      child: const SizedBox(height: 100.0, width: double.infinity),
                    ),
                    const Text('Sponsored'),
                    Semantics(
                      button: true,
                      enabled: true,
                      label: 'More info',
                      child: const SizedBox(height: 30.0, width: 100.0),
                    ),
                    Semantics(
                      button: true,
                      enabled: true,
                      label: 'Show menu',
                      child: const SizedBox(height: 30.0, width: 100.0),
                    ),
                    Text(
                      'Test sponsor $itemNumber\nTest headline $itemNumber\nTest caption $itemNumber',
                    ),
                    Semantics(
                      button: true,
                      enabled: true,
                      label: 'Test button',
                      child: const SizedBox(height: 30.0, width: 100.0),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );

    // All 3 sponsor items are present, including the boundary item that is
    // built but not visible yet.
    expect(
      find.text('Test sponsor 1\nTest headline 1\nTest caption 1', skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.text('Test sponsor 2\nTest headline 2\nTest caption 2', skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.text('Test sponsor 3\nTest headline 3\nTest caption 3', skipOffstage: false),
      findsOneWidget,
    );

    expect(
      tester.getSemantics(find.bySemanticsLabel('More info').first),
      matchesSemantics(isButton: true, hasEnabledState: true, isEnabled: true, label: 'More info'),
    );

    semantics.dispose();
  });

  testWidgets('scrolling by a semantics action animates the scroll offset', (
    WidgetTester tester,
  ) async {
    final semantics = SemanticsTester(tester);
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView(
          controller: controller,
          children: List<Widget>.generate(80, (int i) => Text('$i')),
        ),
      ),
    );

    expect(controller.offset, 0.0);

    // 80% of the 600px tall viewport.
    const expectedOffset = 480.0;

    final SemanticsNode scrollable = findNodeWithAction(
      tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!,
      SemanticsAction.scrollUp,
    )!;
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      scrollable.id,
      SemanticsAction.scrollUp,
    );

    // The scroll offset is animated instead of jumping to its destination.
    await tester.pump();
    expect(controller.offset, 0.0);
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.offset, greaterThan(0.0));
    expect(controller.offset, lessThan(expectedOffset));

    await tester.pumpAndSettle();
    expect(controller.offset, expectedOffset);

    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      scrollable.id,
      SemanticsAction.scrollDown,
    );
    await tester.pump();
    expect(controller.offset, expectedOffset);
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.offset, lessThan(expectedOffset));
    expect(controller.offset, greaterThan(0.0));

    await tester.pumpAndSettle();
    expect(controller.offset, 0.0);

    semantics.dispose();
  });

  for (final Axis axis in Axis.values) {
    for (final reverse in <bool>[false, true]) {
      for (final TextDirection textDirection in TextDirection.values) {
        testWidgets('semantics scrolling respects $axis, reverse=$reverse, $textDirection', (
          WidgetTester tester,
        ) async {
          final semantics = SemanticsTester(tester);
          final controller = ScrollController();
          addTearDown(controller.dispose);
          final reversed =
              reverse != (axis == Axis.horizontal && textDirection == TextDirection.rtl);
          final SemanticsAction action = switch (axis) {
            Axis.vertical => reversed ? SemanticsAction.scrollDown : SemanticsAction.scrollUp,
            Axis.horizontal => reversed ? SemanticsAction.scrollRight : SemanticsAction.scrollLeft,
          };
          await tester.pumpWidget(
            Directionality(
              textDirection: textDirection,
              child: ListView(
                controller: controller,
                scrollDirection: axis,
                reverse: reverse,
                itemExtent: 100.0,
                children: List<Widget>.generate(20, (int i) => Text('$i')),
              ),
            ),
          );
          final SemanticsNode scrollable = findNodeWithAction(
            tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!,
            action,
          )!;
          tester.binding.pipelineOwner.semanticsOwner!.performAction(scrollable.id, action);
          await tester.pump();
          expect(controller.offset, 0.0);
          await tester.pump(const Duration(milliseconds: 50));
          final double expectedOffset = controller.position.viewportDimension * 0.8;
          expect(controller.offset, greaterThan(0.0));
          expect(controller.offset, lessThan(expectedOffset));
          await tester.pumpAndSettle();
          expect(controller.offset, expectedOffset);
          final SemanticsAction oppositeAction = switch (action) {
            SemanticsAction.scrollUp => SemanticsAction.scrollDown,
            SemanticsAction.scrollDown => SemanticsAction.scrollUp,
            SemanticsAction.scrollLeft => SemanticsAction.scrollRight,
            _ => SemanticsAction.scrollLeft,
          };
          tester.binding.pipelineOwner.semanticsOwner!.performAction(scrollable.id, oppositeAction);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(controller.offset, greaterThan(0.0));
          expect(controller.offset, lessThan(expectedOffset));
          await tester.pumpAndSettle();
          expect(controller.offset, 0.0);
          semantics.dispose();
        });
      }
    }
  }

  group('animated semantic scroll', () {
    Future<void> pumpList(
      WidgetTester tester,
      ScrollController controller, {
      ScrollPhysics? physics,
      NotificationListenerCallback<ScrollNotification>? onNotification,
    }) {
      return tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: NotificationListener<ScrollNotification>(
            onNotification: onNotification,
            child: ListView(
              controller: controller,
              physics: physics,
              itemExtent: 100.0,
              children: List<Widget>.generate(40, (int i) => Text('$i')),
            ),
          ),
        ),
      );
    }

    void performAction(WidgetTester tester, SemanticsAction action) {
      final SemanticsOwner owner = tester.binding.pipelineOwner.semanticsOwner!;
      owner.performAction(findNodeWithAction(owner.rootSemanticsNode!, action)!.id, action);
    }

    testWidgets('is a single drag', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final notifications = <ScrollNotification>[];
      await pumpList(
        tester,
        controller,
        onNotification: (ScrollNotification notification) {
          notifications.add(notification);
          return false;
        },
      );

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pumpAndSettle();

      expect(notifications.whereType<ScrollStartNotification>().single.dragDetails, isNotNull);
      expect(notifications.whereType<ScrollEndNotification>(), hasLength(1));
      final Iterable<ScrollUpdateNotification> updates = notifications
          .whereType<ScrollUpdateNotification>();
      expect(updates.length, greaterThan(1));
      expect(
        updates.every((ScrollUpdateNotification update) => update.dragDetails != null),
        isTrue,
      );
      expect(controller.offset, moreOrLessEquals(480.0));
      semantics.dispose();
    });

    testWidgets('scrolls the full distance of each action when they overlap', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpList(tester, controller);

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      performAction(tester, SemanticsAction.scrollUp);
      await tester.pumpAndSettle();
      expect(controller.offset, moreOrLessEquals(960.0));

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      performAction(tester, SemanticsAction.scrollDown);
      await tester.pumpAndSettle();
      expect(controller.offset, moreOrLessEquals(960.0));
      semantics.dispose();
    });

    testWidgets('reaches content that is laid out during the scroll', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ListView.builder(
            controller: controller,
            cacheExtent: 0.0,
            itemCount: 9,
            itemBuilder: (BuildContext context, int index) {
              return SizedBox(height: index < 8 ? 80.0 : 800.0, child: Text('Item $index'));
            },
          ),
        ),
      );
      // The last item is not laid out yet, so its extent is underestimated.
      expect(controller.position.maxScrollExtent, 120.0);

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pumpAndSettle();
      expect(controller.offset, moreOrLessEquals(480.0));
      semantics.dispose();
    });

    testWidgets('stays in range when the content shrinks while it is at the edge', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      Future<void> pumpContent(double height, Duration duration) => tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SingleChildScrollView(
            controller: controller,
            physics: const BouncingScrollPhysics(),
            child: SizedBox(height: height),
          ),
        ),
        duration: duration,
      );
      await pumpContent(900.0, Duration.zero);

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 230));
      await tester.pump(const Duration(milliseconds: 20));
      expect(controller.offset, 300.0);

      await pumpContent(750.0, const Duration(milliseconds: 20));
      expect(controller.position.maxScrollExtent, 150.0);
      expect(controller.offset, 150.0);
      await tester.pumpAndSettle();
      expect(controller.offset, 150.0);
      semantics.dispose();
    });

    testWidgets('stops when a pointer takes over', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpList(tester, controller);

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final double offset = controller.offset;
      expect(offset, greaterThan(0.0));

      final TestGesture gesture = await tester.startGesture(const Offset(400.0, 300.0));
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.offset, offset);
      await gesture.moveBy(const Offset(0.0, -20.0));
      await gesture.moveBy(const Offset(0.0, -30.0));
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.offset, greaterThan(offset));
      expect(controller.offset, lessThanOrEqualTo(offset + 50.0));
      await gesture.up();
      await tester.pumpAndSettle();
      semantics.dispose();
    });

    testWidgets('stops when the position is moved by its controller', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpList(tester, controller);

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      controller.jumpTo(1000.0);
      await tester.pumpAndSettle();
      expect(controller.offset, 1000.0);

      // The next action works as usual.
      performAction(tester, SemanticsAction.scrollUp);
      await tester.pumpAndSettle();
      expect(controller.offset, moreOrLessEquals(1480.0));
      semantics.dispose();
    });

    testWidgets('stops when a listener moves the position during the scroll', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpList(tester, controller);

      var jumped = false;
      controller.addListener(() {
        if (!jumped && controller.offset > 100.0) {
          jumped = true;
          controller.jumpTo(1000.0);
        }
      });
      performAction(tester, SemanticsAction.scrollUp);
      await tester.pumpAndSettle();
      expect(jumped, isTrue);
      expect(controller.offset, 1000.0);
      semantics.dispose();
    });

    testWidgets('stops when dragging is disabled', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpList(tester, controller);

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final double offset = controller.offset;
      await pumpList(tester, controller, physics: const NeverScrollableScrollPhysics());
      await tester.pumpAndSettle();
      expect(controller.offset, offset);
      semantics.dispose();
    });

    testWidgets('can be disposed', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpList(tester, controller);

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    testWidgets('moves the outer and inner positions of a NestedScrollView', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: NestedScrollView(
            controller: controller,
            headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
              const SliverToBoxAdapter(child: SizedBox(height: 200.0)),
            ],
            body: ListView(
              itemExtent: 100.0,
              children: List<Widget>.generate(40, (int i) => Text('$i')),
            ),
          ),
        ),
      );
      final ScrollPosition inner = tester
          .state<NestedScrollViewState>(find.byType(NestedScrollView))
          .innerController
          .position;

      performAction(tester, SemanticsAction.scrollUp);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // The header scrolls away first.
      expect(controller.offset, inExclusiveRange(0.0, 200.0));
      expect(inner.pixels, 0.0);

      await tester.pumpAndSettle();
      expect(controller.offset, moreOrLessEquals(200.0));
      expect(controller.offset + inner.pixels, moreOrLessEquals(480.0));
      semantics.dispose();
    });

    for (final DiagonalDragBehavior behavior in DiagonalDragBehavior.values) {
      testWidgets('scrolls a TwoDimensionalScrollable with $behavior', (WidgetTester tester) async {
        final semantics = SemanticsTester(tester);
        final horizontal = ScrollController();
        final vertical = ScrollController();
        addTearDown(horizontal.dispose);
        addTearDown(vertical.dispose);
        // A 4000 by 4000 table in an 800 by 600 viewport.
        final delegate = TwoDimensionalChildBuilderDelegate(
          maxXIndex: 19,
          maxYIndex: 19,
          builder: (BuildContext context, ChildVicinity vicinity) {
            return const SizedBox.square(dimension: 200.0);
          },
        );
        addTearDown(delegate.dispose);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: SimpleBuilderTableView(
              diagonalDragBehavior: behavior,
              horizontalDetails: ScrollableDetails.horizontal(controller: horizontal),
              verticalDetails: ScrollableDetails.vertical(controller: vertical),
              delegate: delegate,
            ),
          ),
        );
        Future<void> performTableAction(SemanticsAction action) async {
          if (behavior != DiagonalDragBehavior.none) {
            // The pan gesture recognizer of the vertical scrollable handles
            // both axes.
            tester
                .state<RawGestureDetectorState>(find.byType(RawGestureDetector).first)
                .replaceSemanticsActions(<SemanticsAction>{
                  SemanticsAction.scrollUp,
                  SemanticsAction.scrollLeft,
                });
            await tester.pump(Duration.zero);
          }
          performAction(tester, action);
        }

        await performTableAction(SemanticsAction.scrollLeft);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(horizontal.offset, inExclusiveRange(0.0, 640.0));
        // A second action, on the other axis, does not cut the first one short.
        await performTableAction(SemanticsAction.scrollUp);
        await tester.pumpAndSettle();
        expect(horizontal.offset, moreOrLessEquals(640.0));
        expect(vertical.offset, moreOrLessEquals(480.0));

        // A pointer takes over from the replay.
        await performTableAction(SemanticsAction.scrollLeft);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final double offset = horizontal.offset;
        final TestGesture gesture = await tester.startGesture(const Offset(400.0, 300.0));
        await tester.pump(const Duration(milliseconds: 400));
        expect(horizontal.offset, offset);
        await gesture.up();
        await tester.pumpAndSettle();
        semantics.dispose();
      });
    }
  });
}

Future<void> flingUp(WidgetTester tester, {int repetitions = 1}) =>
    fling(tester, const Offset(0.0, -200.0), repetitions);

Future<void> flingDown(WidgetTester tester, {int repetitions = 1}) =>
    fling(tester, const Offset(0.0, 200.0), repetitions);

Future<void> fling(WidgetTester tester, Offset offset, int repetitions) async {
  while (repetitions-- > 0) {
    await tester.fling(find.byType(ListView), offset, 1000.0);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
  }
}

Rect nodeGlobalRect(SemanticsNode node) {
  Matrix4 globalTransform = node.transform ?? Matrix4.identity();
  for (SemanticsNode? parent = node.parent; parent != null; parent = parent.parent) {
    if (parent.transform != null) {
      globalTransform = parent.transform!.multiplied(globalTransform);
    }
  }
  return MatrixUtils.transformRect(globalTransform, node.rect);
}

class _NoImplicitScrollingScrollPhysics extends ScrollPhysics {
  @override
  bool get allowImplicitScrolling => false;

  @override
  ScrollPhysics applyTo(ScrollPhysics? ancestor) => this;
}

class _NoDimensionsDuringSemanticsScrollController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _NoDimensionsDuringSemanticsScrollPosition(
      physics: physics,
      context: context,
      oldPosition: oldPosition,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      debugLabel: debugLabel,
    );
  }
}

class _NoDimensionsDuringSemanticsScrollPosition extends ScrollPositionWithSingleContext {
  _NoDimensionsDuringSemanticsScrollPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    super.initialPixels,
    super.keepScrollOffset,
    super.debugLabel,
  });

  bool _useRealDimensionsForLayout = false;

  @override
  bool get haveDimensions => _useRealDimensionsForLayout && super.haveDimensions;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // Let ScrollPosition update its layout state normally, then hide dimensions
    // again so semantics sees the transient no-dimensions state.
    _useRealDimensionsForLayout = true;
    final bool result = super.applyContentDimensions(minScrollExtent, maxScrollExtent);
    _useRealDimensionsForLayout = false;
    return result;
  }
}

SemanticsNode? findNodeWithAction(SemanticsNode node, SemanticsAction action) {
  if (node.getSemanticsData().hasAction(action)) {
    return node;
  }
  SemanticsNode? result;
  node.visitChildren((SemanticsNode child) {
    result ??= findNodeWithAction(child, action);
    return result == null;
  });
  return result;
}
