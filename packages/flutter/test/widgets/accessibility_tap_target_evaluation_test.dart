// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final Axis axis in Axis.values) {
    for (final reverse in <bool>[false, true]) {
      testWidgets('Undersized target in non-scrolling $axis viewport, reverse: $reverse', (
        WidgetTester tester,
      ) async {
        // Regression test for https://github.com/flutter/flutter/issues/173208.
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Center(
              child: SizedBox.square(
                dimension: 200.0,
                child: SingleChildScrollView(
                  scrollDirection: axis,
                  reverse: reverse,
                  child: Semantics(onTap: () {}, child: const SizedBox.square(dimension: 40.0)),
                ),
              ),
            ),
          ),
        );
        final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
          size: Size(48.0, 48.0),
        ).evaluate(tester.binding);
        expect(result.violations, hasLength(1));
      });

      testWidgets('Undersized targets at $axis scroll limits, reverse: $reverse', (
        WidgetTester tester,
      ) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Center(
              child: SizedBox.square(
                dimension: 200.0,
                child: SingleChildScrollView(
                  controller: controller,
                  scrollDirection: axis,
                  reverse: reverse,
                  child: Flex(
                    direction: axis,
                    children: <Widget>[
                      Semantics(onTap: () {}, child: const SizedBox.square(dimension: 40.0)),
                      const SizedBox.square(dimension: 520.0),
                      Semantics(onTap: () {}, child: const SizedBox.square(dimension: 40.0)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        for (final offset in <double>[0.0, 400.0]) {
          controller.jumpTo(offset);
          await tester.pump();
          final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
            size: Size(48.0, 48.0),
          ).evaluate(tester.binding);
          expect(result.violations, hasLength(1), reason: 'offset: $offset');
        }
      });

      testWidgets('Undersized target at $axis cross-axis boundary, reverse: $reverse', (
        WidgetTester tester,
      ) async {
        final controller = ScrollController(initialScrollOffset: 200.0);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Center(
              child: SizedBox.square(
                dimension: 200.0,
                child: SingleChildScrollView(
                  controller: controller,
                  scrollDirection: axis,
                  reverse: reverse,
                  child: Flex(
                    direction: axis,
                    crossAxisAlignment: .start,
                    children: <Widget>[
                      const SizedBox.square(dimension: 280.0),
                      Semantics(onTap: () {}, child: const SizedBox.square(dimension: 40.0)),
                      const SizedBox.square(dimension: 280.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
          size: Size(48.0, 48.0),
        ).evaluate(tester.binding);
        expect(result.violations, hasLength(1));
      });

      testWidgets('Clipped $axis targets can be revealed at scroll limits, reverse: $reverse', (
        WidgetTester tester,
      ) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Center(
              child: SizedBox.square(
                dimension: 200.0,
                child: SingleChildScrollView(
                  controller: controller,
                  scrollDirection: axis,
                  reverse: reverse,
                  child: Flex(
                    direction: axis,
                    children: <Widget>[
                      const SizedBox.square(dimension: 190.0),
                      Semantics(
                        key: const ValueKey<String>('leading target'),
                        onTap: () {},
                        child: const SizedBox.square(dimension: 100.0),
                      ),
                      const SizedBox.square(dimension: 20.0),
                      Semantics(
                        key: const ValueKey<String>('trailing target'),
                        onTap: () {},
                        child: const SizedBox.square(dimension: 100.0),
                      ),
                      const SizedBox.square(dimension: 190.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        for (final offset in <double>[0.0, 400.0]) {
          controller.jumpTo(offset);
          await tester.pump();
          final leadingTargetIsVisible = (offset == 0.0) != reverse;
          final Finder targetFinder = find.byKey(
            ValueKey<String>(leadingTargetIsVisible ? 'leading target' : 'trailing target'),
          );
          final SemanticsNode target = tester.getSemantics(targetFinder);
          expect(target.flagsCollection.isHidden, isFalse);
          expect(axis == Axis.vertical ? target.rect.height : target.rect.width, 10.0);

          SemanticsNode? scrollable = target.parent;
          while (scrollable != null && !scrollable.flagsCollection.hasImplicitScrolling) {
            scrollable = scrollable.parent;
          }
          expect(scrollable, isNotNull);
          final SemanticsAction revealAction = switch (axis) {
            Axis.horizontal =>
              leadingTargetIsVisible ? SemanticsAction.scrollLeft : SemanticsAction.scrollRight,
            Axis.vertical =>
              leadingTargetIsVisible ? SemanticsAction.scrollUp : SemanticsAction.scrollDown,
          };
          final SemanticsData scrollData = scrollable!.getSemanticsData();
          for (final action in <SemanticsAction>[
            SemanticsAction.scrollLeft,
            SemanticsAction.scrollRight,
            SemanticsAction.scrollUp,
            SemanticsAction.scrollDown,
          ]) {
            expect(scrollData.hasAction(action), action == revealAction);
          }
          final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
            size: Size(48.0, 48.0),
          ).evaluate(tester.binding);
          expect(result.violations, isEmpty);

          scrollable.owner!.performAction(scrollable.id, revealAction);
          await tester.pumpAndSettle();
          final SemanticsNode revealedTarget = tester.getSemantics(targetFinder);
          expect(revealedTarget.flagsCollection.isHidden, isFalse);
          expect(
            axis == Axis.vertical ? revealedTarget.rect.height : revealedTarget.rect.width,
            100.0,
          );
        }
      });

      testWidgets('Partially scrolled offscreen $axis targets are skipped, reverse: $reverse', (
        WidgetTester tester,
      ) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: Transform.scale(
                // The scaled viewport stays inside the bounds it has in its own
                // coordinate space, so the targets only touch its edges when the
                // bounds are compared before its transform is applied.
                scale: 0.5,
                child: SizedBox.square(
                  dimension: 200.0,
                  child: SingleChildScrollView(
                    controller: controller,
                    scrollDirection: axis,
                    reverse: reverse,
                    child: Flex(
                      direction: axis,
                      children: <Widget>[
                        Semantics(
                          key: const ValueKey<String>('leading target'),
                          onTap: () {},
                          child: const SizedBox.square(dimension: 100.0),
                        ),
                        const SizedBox.square(dimension: 400.0),
                        Semantics(
                          key: const ValueKey<String>('trailing target'),
                          onTap: () {},
                          child: const SizedBox.square(dimension: 100.0),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        for (final offset in <double>[90.0, 310.0]) {
          controller.jumpTo(offset);
          await tester.pump();
          final leadingTargetIsVisible = (offset == 90.0) != reverse;
          final SemanticsNode target = tester.getSemantics(
            find.byKey(
              ValueKey<String>(leadingTargetIsVisible ? 'leading target' : 'trailing target'),
            ),
          );
          expect(target.flagsCollection.isHidden, isFalse);
          expect(axis == Axis.vertical ? target.rect.height : target.rect.width, 10.0);
          final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
            size: Size(48.0, 48.0),
          ).evaluate(tester.binding);
          expect(result.violations, isEmpty);
        }
      });

      testWidgets('Clipped $axis target with undersized cross axis, reverse: $reverse', (
        WidgetTester tester,
      ) async {
        final controller = ScrollController(initialScrollOffset: 90.0);
        addTearDown(controller.dispose);
        final Widget target = Semantics(
          onTap: () {},
          child: SizedBox(
            width: axis == Axis.horizontal ? 100.0 : 20.0,
            height: axis == Axis.vertical ? 100.0 : 20.0,
          ),
        );
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Center(
              child: SizedBox.square(
                dimension: 200.0,
                child: SingleChildScrollView(
                  controller: controller,
                  scrollDirection: axis,
                  reverse: reverse,
                  child: Flex(
                    direction: axis,
                    children: <Widget>[target, const SizedBox.square(dimension: 400.0), target],
                  ),
                ),
              ),
            ),
          ),
        );
        // Scrolling reveals more of the target along the scroll axis, but never
        // along the cross axis.
        final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
          size: Size(48.0, 48.0),
        ).evaluate(tester.binding);
        expect(result.violations, hasLength(1));
      });
    }

    for (final undersized in <bool>[false, true]) {
      testWidgets(
        'Clipped $axis target in a rotated scrollable, undersized cross axis: $undersized',
        (WidgetTester tester) async {
          final controller = ScrollController(initialScrollOffset: 90.0);
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            TestWidgetsApp(
              home: Center(
                child: RotatedBox(
                  quarterTurns: 1,
                  child: SizedBox.square(
                    dimension: 200.0,
                    child: SingleChildScrollView(
                      controller: controller,
                      scrollDirection: axis,
                      child: Flex(
                        direction: axis,
                        children: <Widget>[
                          Semantics(
                            key: const ValueKey<String>('target'),
                            onTap: () {},
                            child: SizedBox(
                              width: undersized && axis == Axis.vertical ? 20.0 : 100.0,
                              height: undersized && axis == Axis.horizontal ? 20.0 : 100.0,
                            ),
                          ),
                          const SizedBox.square(dimension: 400.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          final SemanticsNode target = tester.getSemantics(
            find.byKey(const ValueKey<String>('target')),
          );
          expect(axis == Axis.vertical ? target.rect.height : target.rect.width, 10.0);
          final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
            size: Size(48.0, 48.0),
          ).evaluate(tester.binding);
          expect(result.violations, hasLength(undersized ? 1 : 0));
        },
      );
    }

    testWidgets('Targets at the boundary of a $axis ListView', (WidgetTester tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox.square(
              dimension: 200.0,
              child: ListView(
                controller: controller,
                scrollDirection: axis,
                children: <Widget>[
                  Semantics(
                    key: const ValueKey<String>('target'),
                    onTap: () {},
                    child: const SizedBox.square(dimension: 40.0),
                  ),
                  const SizedBox.square(dimension: 520.0),
                ],
              ),
            ),
          ),
        ),
      );
      final Finder targetFinder = find.byKey(const ValueKey<String>('target'));
      // A ListView keeps its scrolling children in an inner semantics node.
      expect(
        tester.getSemantics(targetFinder).isTagged(RenderViewport.useTwoPaneSemantics),
        isTrue,
      );

      AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
        size: Size(48.0, 48.0),
      ).evaluate(tester.binding);
      expect(result.violations, hasLength(1));

      controller.jumpTo(30.0);
      await tester.pump();
      final SemanticsNode target = tester.getSemantics(targetFinder);
      expect(axis == Axis.vertical ? target.rect.height : target.rect.width, 10.0);
      result = await const MinimumTapTargetEvaluation(size: Size(48.0, 48.0))
          .evaluate(tester.binding);
      expect(result.violations, isEmpty);
    });
  }

  for (final reverse in <bool>[false, true]) {
    testWidgets('Clipped targets in a right-to-left viewport are skipped, reverse: $reverse', (
      WidgetTester tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Center(
              child: SizedBox.square(
                dimension: 200.0,
                child: SingleChildScrollView(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  reverse: reverse,
                  child: Row(
                    children: <Widget>[
                      const SizedBox.square(dimension: 190.0),
                      Semantics(
                        key: const ValueKey<String>('leading target'),
                        onTap: () {},
                        child: const SizedBox.square(dimension: 100.0),
                      ),
                      const SizedBox.square(dimension: 20.0),
                      Semantics(
                        key: const ValueKey<String>('trailing target'),
                        onTap: () {},
                        child: const SizedBox.square(dimension: 100.0),
                      ),
                      const SizedBox.square(dimension: 190.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      for (final offset in <double>[0.0, 400.0]) {
        controller.jumpTo(offset);
        await tester.pump();
        final leadingTargetIsVisible = (offset == 0.0) != reverse;
        final SemanticsNode target = tester.getSemantics(
          find.byKey(
            ValueKey<String>(leadingTargetIsVisible ? 'leading target' : 'trailing target'),
          ),
        );
        expect(target.flagsCollection.isHidden, isFalse);
        expect(target.rect.width, 10.0);

        SemanticsNode? scrollable = target.parent;
        while (scrollable != null && !scrollable.flagsCollection.hasImplicitScrolling) {
          scrollable = scrollable.parent;
        }
        // The leading target is at the right, so it is clipped at the left edge.
        final SemanticsAction revealAction = leadingTargetIsVisible
            ? SemanticsAction.scrollRight
            : SemanticsAction.scrollLeft;
        final SemanticsData scrollData = scrollable!.getSemanticsData();
        for (final action in <SemanticsAction>[
          SemanticsAction.scrollLeft,
          SemanticsAction.scrollRight,
        ]) {
          expect(scrollData.hasAction(action), action == revealAction);
        }
        final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
          size: Size(48.0, 48.0),
        ).evaluate(tester.binding);
        expect(result.violations, isEmpty);
      }
    });
  }

  for (final grouped in <bool>[false, true]) {
    testWidgets('Target clipped by a pinned header, inside a semantics group: $grouped', (
      WidgetTester tester,
    ) async {
      final controller = ScrollController(initialScrollOffset: 90.0);
      addTearDown(controller.dispose);
      final Widget targetWidget = Semantics(
        key: const ValueKey<String>('pinned target'),
        onTap: () {},
        child: const SizedBox(height: 100.0),
      );
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox.square(
              dimension: 200.0,
              child: CustomScrollView(
                controller: controller,
                slivers: <Widget>[
                  const PinnedHeaderSliver(child: SizedBox(height: 60.0)),
                  SliverList.list(
                    children: <Widget>[
                      if (grouped)
                        Semantics(container: true, explicitChildNodes: true, child: targetWidget)
                      else
                        targetWidget,
                      const SizedBox(height: 400.0),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final Finder targetFinder = find.byKey(const ValueKey<String>('pinned target'));
      final SemanticsNode target = tester.getSemantics(targetFinder);
      expect(target.rect.height, 10.0);
      const evaluation = MinimumTapTargetEvaluation(size: Size(48.0, 48.0));
      expect((await evaluation.evaluate(tester.binding)).violations, isEmpty);
      controller.jumpTo(0.0);
      await tester.pump();
      expect(tester.getSemantics(targetFinder).rect.height, 100.0);
    });
  }

  testWidgets('Undersized target inside a ClipRRect is a violation', (WidgetTester tester) async {
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Center(
          child: SizedBox.square(
            dimension: 200.0,
            child: CustomScrollView(
              slivers: <Widget>[
                SliverToBoxAdapter(
                  child: ClipRRect(
                    child: Semantics(
                      key: const ValueKey<String>('target'),
                      onTap: () {},
                      child: const SizedBox(height: 40.0),
                    ),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 400.0)),
              ],
            ),
          ),
        ),
      ),
    );
    final SemanticsNode target = tester.getSemantics(find.byKey(const ValueKey<String>('target')));
    expect(target.rect.size, const Size(200.0, 40.0));
    // The ClipRRect clips to the target's own bounds, so scrolling can't reveal
    // more of it.
    const evaluation = MinimumTapTargetEvaluation(size: Size(48.0, 48.0));
    expect((await evaluation.evaluate(tester.binding)).violations, hasLength(1));
  });

  testWidgets('Full-size target inside a ClipRRect clipped by a pinned header is not a violation', (
    WidgetTester tester,
  ) async {
    final controller = ScrollController(initialScrollOffset: 90.0);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Center(
          child: SizedBox.square(
            dimension: 200.0,
            child: CustomScrollView(
              controller: controller,
              slivers: <Widget>[
                const PinnedHeaderSliver(child: SizedBox(height: 60.0)),
                SliverToBoxAdapter(
                  child: ClipRRect(
                    child: Semantics(
                      key: const ValueKey<String>('target'),
                      onTap: () {},
                      child: const SizedBox(height: 100.0),
                    ),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 400.0)),
              ],
            ),
          ),
        ),
      ),
    );
    final Finder targetFinder = find.byKey(const ValueKey<String>('target'));
    expect(tester.getSemantics(targetFinder).rect.height, 10.0);
    const evaluation = MinimumTapTargetEvaluation(size: Size(48.0, 48.0));
    expect((await evaluation.evaluate(tester.binding)).violations, isEmpty);
    controller.jumpTo(0.0);
    await tester.pump();
    expect(tester.getSemantics(targetFinder).rect.height, 100.0);
  });

  testWidgets('Clipped target in a NestedScrollView body is skipped', (WidgetTester tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Center(
          child: SizedBox(
            width: 200.0,
            height: 400.0,
            child: NestedScrollView(
              controller: controller,
              headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) {
                return const <Widget>[SliverToBoxAdapter(child: SizedBox(height: 100.0))];
              },
              body: ListView(
                padding: EdgeInsets.zero,
                children: <Widget>[
                  const SizedBox(height: 390.0),
                  Semantics(
                    key: const ValueKey<String>('target'),
                    onTap: () {},
                    child: const SizedBox(height: 100.0),
                  ),
                  const SizedBox(height: 1000.0),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // Scroll the header away. The body fills the viewport and can scroll on.
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    final SemanticsNode target = tester.getSemantics(find.byKey(const ValueKey<String>('target')));
    expect(target.flagsCollection.isHidden, isFalse);
    expect(target.rect.height, 10.0);

    // The body is dragged through the outer scrollable, so its own semantics
    // node has no directional scroll actions.
    SemanticsNode? scrollable = target.parent;
    while (scrollable != null && !scrollable.flagsCollection.hasImplicitScrolling) {
      scrollable = scrollable.parent;
    }
    final SemanticsData scrollData = scrollable!.getSemanticsData();
    expect(scrollData.scrollExtentMax, greaterThan(0.0));
    for (final action in <SemanticsAction>[
      SemanticsAction.scrollLeft,
      SemanticsAction.scrollRight,
      SemanticsAction.scrollUp,
      SemanticsAction.scrollDown,
    ]) {
      expect(scrollData.hasAction(action), isFalse);
    }
    final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
      size: Size(48.0, 48.0),
    ).evaluate(tester.binding);
    expect(result.violations, isEmpty);
  });

  testWidgets('Full-size target clipped by a nested viewport overlap is not a violation', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Center(
          child: SizedBox.square(
            dimension: 200.0,
            child: NestedScrollView(
              headerSliverBuilder: (BuildContext context, bool innerBoxIsScrolled) => <Widget>[
                SliverOverlapAbsorber(
                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                  sliver: const PinnedHeaderSliver(child: SizedBox(height: 60.0)),
                ),
              ],
              body: Builder(
                builder: (BuildContext context) => CustomScrollView(
                  slivers: <Widget>[
                    SliverOverlapInjector(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                    ),
                    SliverList.list(
                      children: <Widget>[
                        Semantics(
                          key: const ValueKey<String>('nested target'),
                          onTap: () {},
                          child: const SizedBox(height: 100.0),
                        ),
                        const SizedBox(height: 400.0),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final Finder targetFinder = find.byKey(const ValueKey<String>('nested target'));
    final ScrollPosition position = Scrollable.of(tester.element(targetFinder)).position;
    position.jumpTo(90.0);
    await tester.pump();
    expect(tester.getSemantics(targetFinder).rect.height, 10.0);
    const evaluation = MinimumTapTargetEvaluation(size: Size(48.0, 48.0));
    expect((await evaluation.evaluate(tester.binding)).violations, isEmpty);
    position.jumpTo(0.0);
    await tester.pump();
    expect(tester.getSemantics(targetFinder).rect.height, 100.0);
  });

  testWidgets('Undersized scrollable target is not skipped against itself', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const TestWidgetsApp(
        home: Center(child: SizedBox.square(dimension: 40.0, child: _TappableScrollable())),
      ),
    );
    final AccessibilityEvaluationResult result = await const MinimumTapTargetEvaluation(
      size: Size(48.0, 48.0),
    ).evaluate(tester.binding);
    expect(result.violations, hasLength(1));
  });
}

class _TappableScrollable extends LeafRenderObjectWidget {
  const _TappableScrollable();

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderTappableScrollable();
}

class _RenderTappableScrollable extends RenderProxyBox {
  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..hasImplicitScrolling = true
      ..onTap = () {}
      ..onScrollUp = () {};
  }
}
