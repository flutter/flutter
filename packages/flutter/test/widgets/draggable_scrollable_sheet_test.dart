// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';

import 'button_tester.dart';
import 'utils.dart';

void main() {
  Widget boilerplateWidget(
    VoidCallback? onButtonPressed, {
    DraggableScrollableController? controller,
    int itemCount = 100,
    double initialChildSize = .5,
    double maxChildSize = 1.0,
    double minChildSize = .25,
    bool snap = false,
    List<double>? snapSizes,
    Duration? snapAnimationDuration,
    double? itemExtent,
    Key? containerKey,
    Key? stackKey,
    NotificationListenerCallback<ScrollNotification>? onScrollNotification,
    NotificationListenerCallback<DraggableScrollableNotification>?
    onDraggableScrollableNotification,
    bool ignoreController = false,
    bool shouldCloseOnMinExtent = true,
  }) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: const MediaQueryData(),
        child: Stack(
          key: stackKey,
          children: <Widget>[
            TestButton(onPressed: onButtonPressed, child: const Text('TapHere')),
            DraggableScrollableActuator(
              child: DraggableScrollableSheet(
                controller: controller,
                maxChildSize: maxChildSize,
                minChildSize: minChildSize,
                initialChildSize: initialChildSize,
                snap: snap,
                snapSizes: snapSizes,
                snapAnimationDuration: snapAnimationDuration,
                shouldCloseOnMinExtent: shouldCloseOnMinExtent,
                builder: (BuildContext context, ScrollController scrollController) {
                  return NotificationListener<ScrollNotification>(
                    onNotification: onScrollNotification,
                    child: NotificationListener<DraggableScrollableNotification>(
                      onNotification: onDraggableScrollableNotification,
                      child: ColoredBox(
                        key: containerKey,
                        color: const Color(0xFFABCDEF),
                        child: ListView.builder(
                          controller: ignoreController ? null : scrollController,
                          itemExtent: itemExtent,
                          itemCount: itemCount,
                          itemBuilder: (BuildContext context, int index) => Text('Item $index'),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  testWidgets('Do not crash when replacing scroll position during the drag', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/89681
    var showScrollbars = false;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: DraggableScrollableSheet(
              initialChildSize: 0.7,
              minChildSize: 0.2,
              maxChildSize: 0.9,
              expand: false,
              builder: (BuildContext context, ScrollController scrollController) {
                showScrollbars = !showScrollbars;
                // Change the scroll behavior will trigger scroll position replace.
                final ScrollBehavior behavior = const ScrollBehavior().copyWith(
                  scrollbars: showScrollbars,
                );
                return ScrollConfiguration(
                  behavior: behavior,
                  child: ListView.builder(
                    physics: const BouncingScrollPhysics(),
                    controller: scrollController,
                    itemCount: 100,
                    itemBuilder: (_, int index) => SizedBox(
                      height: 100,
                      child: ColoredBox(color: getTestColor(index), child: Text('Item $index')),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );

    await tester.fling(find.text('Item 1'), const Offset(0, 200), 350);
    await tester.pumpAndSettle();

    // Go without throw.
  });

  testWidgets('Scrolls correct amount when maxChildSize < 1.0', (WidgetTester tester) async {
    const Key key = ValueKey<String>('container');
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        maxChildSize: .6,
        initialChildSize: .25,
        itemExtent: 25.0,
        containerKey: key,
      ),
    );

    expect(tester.getRect(find.byKey(key)), const Rect.fromLTRB(0.0, 450.0, 800.0, 600.0));
    await tester.drag(find.text('Item 5'), const Offset(0, -125));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(key)), const Rect.fromLTRB(0.0, 325.0, 800.0, 600.0));
  });

  testWidgets('Scrolls correct amount when maxChildSize == 1.0', (WidgetTester tester) async {
    const Key key = ValueKey<String>('container');
    await tester.pumpWidget(
      boilerplateWidget(null, initialChildSize: .25, itemExtent: 25.0, containerKey: key),
    );

    expect(tester.getRect(find.byKey(key)), const Rect.fromLTRB(0.0, 450.0, 800.0, 600.0));
    await tester.drag(find.text('Item 5'), const Offset(0, -125));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(key)), const Rect.fromLTRB(0.0, 325.0, 800.0, 600.0));
  });

  testWidgets(
    'Invalid snap targets throw assertion errors.',
    experimentalLeakTesting: LeakTesting.settings
        .withIgnoredAll(), // leaking by design because of exception
    (WidgetTester tester) async {
      await tester.pumpWidget(boilerplateWidget(null, maxChildSize: .8, snapSizes: <double>[.9]));
      expect(tester.takeException(), isAssertionError);

      await tester.pumpWidget(boilerplateWidget(null, snapSizes: <double>[.1]));
      expect(tester.takeException(), isAssertionError);

      await tester.pumpWidget(boilerplateWidget(null, snapSizes: <double>[.6, .6, .9]));
      expect(tester.takeException(), isAssertionError);
    },
  );

  group('Scroll Physics', () {
    testWidgets('Can be dragged up without covering its container', (WidgetTester tester) async {
      var taps = 0;
      await tester.pumpWidget(boilerplateWidget(() => taps++));

      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'));
      expect(taps, 1);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsOneWidget);
      expect(find.text('Item 31'), findsNothing);

      await tester.drag(find.text('Item 1'), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'));
      expect(taps, 2);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsOneWidget);
      expect(find.text('Item 31'), findsOneWidget);
    }, variant: TargetPlatformVariant.all());

    testWidgets('Can be dragged down when not full height', (WidgetTester tester) async {
      await tester.pumpWidget(boilerplateWidget(null));
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsOneWidget);
      expect(find.text('Item 36'), findsNothing);

      await tester.drag(find.text('Item 1'), const Offset(0, 325));
      await tester.pumpAndSettle();
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsNothing);
      expect(find.text('Item 36'), findsNothing);
    }, variant: TargetPlatformVariant.all());

    testWidgets('Can be dragged down when list is shorter than full height', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(boilerplateWidget(null, itemCount: 30, initialChildSize: .25));

      expect(find.text('Item 1').hitTestable(), findsOneWidget);
      expect(find.text('Item 29').hitTestable(), findsNothing);

      await tester.drag(find.text('Item 1'), const Offset(0, -325));
      await tester.pumpAndSettle();
      expect(find.text('Item 1').hitTestable(), findsOneWidget);
      expect(find.text('Item 29').hitTestable(), findsOneWidget);

      await tester.drag(find.text('Item 1'), const Offset(0, 325));
      await tester.pumpAndSettle();
      expect(find.text('Item 1').hitTestable(), findsOneWidget);
      expect(find.text('Item 29').hitTestable(), findsNothing);
    }, variant: TargetPlatformVariant.all());

    testWidgets(
      'Can be dragged up and cover its container and scroll in single motion, and then dragged back down',
      (WidgetTester tester) async {
        var taps = 0;
        await tester.pumpWidget(boilerplateWidget(() => taps++));

        expect(find.text('TapHere'), findsOneWidget);
        await tester.tap(find.text('TapHere'));
        expect(taps, 1);
        expect(find.text('Item 1'), findsOneWidget);
        expect(find.text('Item 21'), findsOneWidget);
        expect(find.text('Item 36'), findsNothing);

        await tester.drag(find.text('Item 1'), const Offset(0, -325));
        await tester.pumpAndSettle();
        expect(find.text('TapHere'), findsOneWidget);
        await tester.tap(find.text('TapHere'), warnIfMissed: false);
        expect(taps, 1);
        expect(find.text('Item 1'), findsOneWidget);
        expect(find.text('Item 21'), findsOneWidget);
        expect(find.text('Item 36'), findsOneWidget);

        await tester.dragFrom(const Offset(20, 20), const Offset(0, 325));
        await tester.pumpAndSettle();
        await tester.tap(find.text('TapHere'));
        expect(taps, 2);
        expect(find.text('Item 1'), findsOneWidget);
        expect(find.text('Item 18'), findsOneWidget);
        expect(find.text('Item 36'), findsNothing);
      },
      variant: TargetPlatformVariant.all(),
    );

    testWidgets('Can be flung up gently', (WidgetTester tester) async {
      var taps = 0;
      await tester.pumpWidget(boilerplateWidget(() => taps++));

      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'));
      expect(taps, 1);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsOneWidget);
      expect(find.text('Item 36'), findsNothing);
      expect(find.text('Item 70'), findsNothing);

      await tester.fling(find.text('Item 1'), const Offset(0, -200), 350);
      await tester.pumpAndSettle();
      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'));
      expect(taps, 2);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsOneWidget);
      expect(find.text('Item 36'), findsOneWidget);
      expect(find.text('Item 70'), findsNothing);
    }, variant: TargetPlatformVariant.all());

    testWidgets('Can be flung up', (WidgetTester tester) async {
      var taps = 0;
      await tester.pumpWidget(boilerplateWidget(() => taps++));

      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'));
      expect(taps, 1);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsOneWidget);
      expect(find.text('Item 70'), findsNothing);

      await tester.fling(find.text('Item 1'), const Offset(0, -200), 2000);
      await tester.pumpAndSettle();
      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'), warnIfMissed: false);
      expect(taps, 1);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 21'), findsNothing);
      if (debugDefaultTargetPlatformOverride == TargetPlatform.macOS) {
        expect(find.text('Item 40'), findsOneWidget);
      } else {
        expect(find.text('Item 70'), findsOneWidget);
      }
    }, variant: TargetPlatformVariant.all());

    testWidgets('Can be flung down when not full height', (WidgetTester tester) async {
      await tester.pumpWidget(boilerplateWidget(null));
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsOneWidget);
      expect(find.text('Item 36'), findsNothing);

      await tester.fling(find.text('Item 1'), const Offset(0, 325), 2000);
      await tester.pumpAndSettle();
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsNothing);
      expect(find.text('Item 36'), findsNothing);
    }, variant: TargetPlatformVariant.all());

    testWidgets('Can be flung up and then back down', (WidgetTester tester) async {
      var taps = 0;
      await tester.pumpWidget(boilerplateWidget(() => taps++));

      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'));
      expect(taps, 1);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsOneWidget);
      expect(find.text('Item 70'), findsNothing);

      await tester.fling(find.text('Item 1'), const Offset(0, -200), 2000);
      await tester.pumpAndSettle();
      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'), warnIfMissed: false);
      expect(taps, 1);
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 21'), findsNothing);
      if (debugDefaultTargetPlatformOverride == TargetPlatform.macOS) {
        expect(find.text('Item 40'), findsOneWidget);
        await tester.fling(find.text('Item 40'), const Offset(0, 200), 2000);
      } else {
        expect(find.text('Item 70'), findsOneWidget);
        await tester.fling(find.text('Item 70'), const Offset(0, 200), 2000);
      }
      await tester.pumpAndSettle();
      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'), warnIfMissed: false);
      expect(taps, 1);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsOneWidget);
      expect(find.text('Item 70'), findsNothing);

      await tester.fling(find.text('Item 1'), const Offset(0, 200), 2000);
      await tester.pumpAndSettle();
      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'));
      expect(taps, 2);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 21'), findsNothing);
      expect(find.text('Item 70'), findsNothing);
    }, variant: TargetPlatformVariant.all());

    testWidgets('Ballistic animation on fling can be interrupted', (WidgetTester tester) async {
      var taps = 0;
      await tester.pumpWidget(boilerplateWidget(() => taps++));

      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'));
      expect(taps, 1);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 31'), findsNothing);
      expect(find.text('Item 70'), findsNothing);

      await tester.fling(find.text('Item 1'), const Offset(0, -200), 2000);
      // Don't pump and settle because we want to interrupt the ballistic scrolling animation.
      expect(find.text('TapHere'), findsOneWidget);
      await tester.tap(find.text('TapHere'), warnIfMissed: false);
      expect(taps, 2);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 31'), findsOneWidget);
      expect(find.text('Item 70'), findsNothing);

      // Use `dragFrom` here because calling `drag` on a list item without
      // first calling `pumpAndSettle` fails with a hit test error.
      await tester.dragFrom(const Offset(0, 200), const Offset(0, 200));
      await tester.pumpAndSettle();

      // Verify that the ballistic animation has canceled and the sheet has
      // returned to it's original position.
      await tester.tap(find.text('TapHere'));
      expect(taps, 3);
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 31'), findsNothing);
      expect(find.text('Item 70'), findsNothing);
    }, variant: TargetPlatformVariant.all());

    testWidgets('Ballistic animation on fling should not leak Ticker', (WidgetTester tester) async {
      // Regression test for https://github.com/flutter/flutter/issues/101061
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: DraggableScrollableSheet(
                initialChildSize: 0.8,
                minChildSize: 0.2,
                maxChildSize: 0.9,
                expand: false,
                builder: (_, ScrollController scrollController) {
                  return ListView.builder(
                    physics: const BouncingScrollPhysics(),
                    controller: scrollController,
                    itemCount: 100,
                    itemBuilder: (_, int index) => SizedBox(
                      height: 100,
                      child: ColoredBox(color: getTestColor(index), child: Text('Item $index')),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );

      await tester.flingFrom(tester.getCenter(find.text('Item 1')), const Offset(0, 50), 10000);

      // Pumps several times to let the DraggableScrollableSheet react to scroll position changes.
      const numberOfPumpsBeforeError = 22;
      for (var i = 0; i < numberOfPumpsBeforeError; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }

      // Dispose the DraggableScrollableSheet
      await tester.pumpWidget(const SizedBox.shrink());

      // When a Ticker leaks an exception is thrown
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Does not snap away from initial child on build', (WidgetTester tester) async {
    const Key containerKey = ValueKey<String>('container');
    const Key stackKey = ValueKey<String>('stack');
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        snap: true,
        initialChildSize: .7,
        containerKey: containerKey,
        stackKey: stackKey,
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    // The sheet should not have snapped.
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.7, precisionErrorTolerance),
    );
  }, variant: TargetPlatformVariant.all());

  for (final useActuator in <bool>[false, true]) {
    testWidgets(
      'Does not snap away from initial child on ${useActuator ? 'actuator' : 'controller'}.reset()',
      (WidgetTester tester) async {
        const Key containerKey = ValueKey<String>('container');
        const Key stackKey = ValueKey<String>('stack');
        final controller = DraggableScrollableController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          boilerplateWidget(
            null,
            controller: controller,
            snap: true,
            containerKey: containerKey,
            stackKey: stackKey,
          ),
        );
        await tester.pumpAndSettle();
        final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

        await tester.drag(find.text('Item 1'), Offset(0, -.4 * screenHeight));
        await tester.pumpAndSettle();
        expect(
          tester.getSize(find.byKey(containerKey)).height / screenHeight,
          closeTo(1.0, precisionErrorTolerance),
        );

        if (useActuator) {
          DraggableScrollableActuator.reset(tester.element(find.byKey(containerKey)));
        } else {
          controller.reset();
        }
        await tester.pumpAndSettle();

        // The sheet should have reset without snapping away from initial child.
        expect(
          tester.getSize(find.byKey(containerKey)).height / screenHeight,
          closeTo(.5, precisionErrorTolerance),
        );
      },
    );
  }

  for (final snapAnimationDuration in <Duration?>[null, const Duration(seconds: 2)]) {
    testWidgets('Zero velocity drag snaps to nearest snap target with '
        'snapAnimationDuration: $snapAnimationDuration', (WidgetTester tester) async {
      const Key stackKey = ValueKey<String>('stack');
      const Key containerKey = ValueKey<String>('container');
      await tester.pumpWidget(
        boilerplateWidget(
          null,
          snap: true,
          stackKey: stackKey,
          containerKey: containerKey,
          snapSizes: <double>[.25, .5, .75, 1.0],
          snapAnimationDuration: snapAnimationDuration,
        ),
      );
      await tester.pumpAndSettle();
      final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

      // We are dragging up, but we'll snap down because we're closer to .75 than 1.
      await tester.drag(find.text('Item 1'), Offset(0, -.35 * screenHeight));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(.75, precisionErrorTolerance),
      );

      // Drag up and snap up.
      await tester.drag(find.text('Item 1'), Offset(0, -.2 * screenHeight));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(1.0, precisionErrorTolerance),
      );

      // Drag down and snap up.
      await tester.drag(find.text('Item 1'), Offset(0, .1 * screenHeight));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(1.0, precisionErrorTolerance),
      );

      // Drag down and snap down.
      await tester.drag(find.text('Item 1'), Offset(0, .45 * screenHeight));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(.5, precisionErrorTolerance),
      );

      // Fling up with negligible velocity and snap down.
      await tester.fling(find.text('Item 1'), Offset(0, .1 * screenHeight), 1);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(.5, precisionErrorTolerance),
      );
    }, variant: TargetPlatformVariant.all());
  }

  for (final snapSizes in <List<double>?>[null, <double>[]]) {
    testWidgets('Setting snapSizes to $snapSizes resolves to min and max', (
      WidgetTester tester,
    ) async {
      const Key stackKey = ValueKey<String>('stack');
      const Key containerKey = ValueKey<String>('container');
      await tester.pumpWidget(
        boilerplateWidget(
          null,
          snap: true,
          stackKey: stackKey,
          containerKey: containerKey,
          snapSizes: snapSizes,
        ),
      );
      await tester.pumpAndSettle();
      final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

      await tester.drag(find.text('Item 1'), Offset(0, -.4 * screenHeight));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(1.0, precisionErrorTolerance),
      );

      await tester.drag(find.text('Item 1'), Offset(0, .7 * screenHeight));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(.25, precisionErrorTolerance),
      );
    }, variant: TargetPlatformVariant.all());
  }

  testWidgets('Min and max are implicitly added to snapSizes', (WidgetTester tester) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        snap: true,
        stackKey: stackKey,
        containerKey: containerKey,
        snapSizes: <double>[.5],
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    await tester.drag(find.text('Item 1'), Offset(0, -.4 * screenHeight));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(1.0, precisionErrorTolerance),
    );

    await tester.drag(find.text('Item 1'), Offset(0, .7 * screenHeight));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.25, precisionErrorTolerance),
    );
  }, variant: TargetPlatformVariant.all());

  testWidgets('Changes to widget parameters are propagated', (WidgetTester tester) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    await tester.pumpWidget(
      boilerplateWidget(null, stackKey: stackKey, containerKey: containerKey),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.5, precisionErrorTolerance),
    );

    // Pump the same widget but with a new initial child size.
    await tester.pumpWidget(
      boilerplateWidget(null, stackKey: stackKey, containerKey: containerKey, initialChildSize: .6),
    );
    await tester.pumpAndSettle();

    // We jump to the new initial size because the sheet hasn't changed yet.
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );

    // Pump the same widget but with a new max child size.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        stackKey: stackKey,
        containerKey: containerKey,
        initialChildSize: .6,
        maxChildSize: .9,
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );

    await tester.drag(find.text('Item 1'), Offset(0, -.6 * screenHeight));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.9, precisionErrorTolerance),
    );

    // Pump the same widget but with a new max child size and initial size.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        stackKey: stackKey,
        containerKey: containerKey,
        maxChildSize: .8,
        initialChildSize: .7,
      ),
    );
    await tester.pumpAndSettle();

    // The max child size has been reduced, we should be rebuilt at the new
    // max of .8. We changed the initial size again, but the sheet has already
    // been changed so the new initial is ignored.
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.8, precisionErrorTolerance),
    );

    await tester.drag(find.text('Item 1'), Offset(0, .2 * screenHeight));

    // Pump the same widget but with snapping enabled.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        snap: true,
        stackKey: stackKey,
        containerKey: containerKey,
        maxChildSize: .8,
        snapSizes: <double>[.5],
      ),
    );
    await tester.pumpAndSettle();

    // Sheet snaps immediately on a change to snap.
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.5, precisionErrorTolerance),
    );

    final snapSizes = <double>[.6];

    // Change the snap sizes.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        snap: true,
        stackKey: stackKey,
        containerKey: containerKey,
        maxChildSize: .8,
        snapSizes: snapSizes,
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );
  }, variant: TargetPlatformVariant.all());

  testWidgets('Fling snaps in direction of momentum', (WidgetTester tester) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        snap: true,
        stackKey: stackKey,
        containerKey: containerKey,
        snapSizes: <double>[.5, .75],
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    await tester.fling(find.text('Item 1'), Offset(0, -.1 * screenHeight), 1000);
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.75, precisionErrorTolerance),
    );

    await tester.fling(find.text('Item 1'), Offset(0, .3 * screenHeight), 1000);
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.25, precisionErrorTolerance),
    );
  }, variant: TargetPlatformVariant.all());

  testWidgets("Changing parameters with an un-listened controller doesn't throw", (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        snap: true,
        // Will prevent the sheet's child from listening to the controller.
        ignoreController: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(boilerplateWidget(null, snap: true));
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.all());

  testWidgets(
    'Transitioning between scrollable children sharing a scroll controller will not throw',
    (WidgetTester tester) async {
      var s = 0;
      await tester.pumpWidget(
        TestWidgetsApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              return DraggableScrollableSheet(
                initialChildSize: 0.25,
                snap: true,
                snapSizes: const <double>[0.25, 0.5, 1.0],
                builder: (BuildContext context, ScrollController scrollController) {
                  return PrimaryScrollController(
                    controller: scrollController,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 500),
                      child: s.isEven
                          ? ListView(
                              children: <Widget>[
                                TestButton(
                                  onPressed: () => setState(() => ++s),
                                  child: const Text('Switch to 2'),
                                ),
                                Container(height: 400, color: const Color(0xFF0000FF)),
                              ],
                            )
                          : SingleChildScrollView(
                              child: Column(
                                children: <Widget>[
                                  TestButton(
                                    onPressed: () => setState(() => ++s),
                                    child: const Text('Switch to 1'),
                                  ),
                                  Container(height: 400, color: const Color(0xFF0000FF)),
                                ],
                              ),
                            ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      );

      // Trigger the AnimatedSwitcher between ListViews
      await tester.tap(find.text('Switch to 2'));
      await tester.pump();
      // Completes without throwing
    },
  );

  testWidgets('ScrollNotification correctly dispatched when flung without covering its container', (
    WidgetTester tester,
  ) async {
    final notificationTypes = <Type>[];
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        onScrollNotification: (ScrollNotification notification) {
          notificationTypes.add(notification.runtimeType);
          return false;
        },
      ),
    );

    await tester.fling(find.text('Item 1'), const Offset(0, -200), 200);
    await tester.pumpAndSettle();

    // TODO(itome): Make sure UserScrollNotification and ScrollUpdateNotification are called correctly.
    final types = <Type>[ScrollStartNotification, ScrollEndNotification];
    expect(notificationTypes, equals(types));
  });

  testWidgets('ScrollNotification correctly dispatched when flung with contents scroll', (
    WidgetTester tester,
  ) async {
    final notificationTypes = <Type>[];
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        onScrollNotification: (ScrollNotification notification) {
          notificationTypes.add(notification.runtimeType);
          return false;
        },
      ),
    );

    await tester.flingFrom(const Offset(0, 325), const Offset(0, -325), 200);
    await tester.pumpAndSettle();

    final types = <Type>[
      ScrollStartNotification,
      UserScrollNotification,
      ...List<Type>.filled(5, ScrollUpdateNotification),
      ScrollEndNotification,
      UserScrollNotification,
    ];
    expect(notificationTypes, types);
  });

  testWidgets(
    'Emits DraggableScrollableNotification with shouldCloseOnMinExtent set to non-default value',
    (WidgetTester tester) async {
      DraggableScrollableNotification? receivedNotification;
      await tester.pumpWidget(
        boilerplateWidget(
          null,
          shouldCloseOnMinExtent: false,
          onDraggableScrollableNotification: (DraggableScrollableNotification notification) {
            receivedNotification = notification;
            return false;
          },
        ),
      );

      await tester.flingFrom(const Offset(0, 325), const Offset(0, -325), 200);
      await tester.pumpAndSettle();
      expect(receivedNotification!.shouldCloseOnMinExtent, isFalse);
    },
  );

  testWidgets('Do not crash when remove the tree during animation.', (WidgetTester tester) async {
    // Regression test for https://github.com/flutter/flutter/issues/89214
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        onScrollNotification: (ScrollNotification notification) {
          return false;
        },
      ),
    );

    await tester.flingFrom(const Offset(0, 325), const Offset(0, 325), 200);

    // The animation is running.

    await tester.pumpWidget(const SizedBox.shrink());

    expect(tester.takeException(), isNull);
  });

  for (final shouldAnimate in <bool>[true, false]) {
    testWidgets('Can ${shouldAnimate ? 'animate' : 'jump'} to arbitrary positions', (
      WidgetTester tester,
    ) async {
      const Key stackKey = ValueKey<String>('stack');
      const Key containerKey = ValueKey<String>('container');
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        boilerplateWidget(
          null,
          controller: controller,
          stackKey: stackKey,
          containerKey: containerKey,
        ),
      );
      await tester.pumpAndSettle();
      final double screenHeight = tester.getSize(find.byKey(stackKey)).height;
      // Use a local helper to animate so we can share code across a jumpTo test
      // and an animateTo test.
      void goTo(double size) => shouldAnimate
          ? controller.animateTo(
              size,
              duration: const Duration(milliseconds: 200),
              curve: Curves.linear,
            )
          : controller.jumpTo(size);
      // If we're animating, pump will call four times, two of which are for the
      // animation duration.
      final expectedPumpCount = shouldAnimate ? 4 : 2;

      goTo(.6);
      expect(await tester.pumpAndSettle(), expectedPumpCount);
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(.6, precisionErrorTolerance),
      );
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 20'), findsOneWidget);
      expect(find.text('Item 70'), findsNothing);

      goTo(.4);
      expect(await tester.pumpAndSettle(), expectedPumpCount);
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(.4, precisionErrorTolerance),
      );
      expect(find.text('Item 1'), findsOneWidget);
      expect(find.text('Item 20'), findsNothing);
      expect(find.text('Item 70'), findsNothing);

      await tester.fling(find.text('Item 1'), Offset(0, -screenHeight), 100);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(1, precisionErrorTolerance),
      );
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 20'), findsOneWidget);
      expect(find.text('Item 70'), findsNothing);

      // Programmatic control does not affect the inner scrollable's position.
      goTo(.8);
      expect(await tester.pumpAndSettle(), expectedPumpCount);
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(.8, precisionErrorTolerance),
      );
      expect(find.text('Item 1'), findsNothing);
      expect(find.text('Item 20'), findsOneWidget);
      expect(find.text('Item 70'), findsNothing);

      // Attempting to move to a size too big or too small instead moves to the
      // min or max child size.
      goTo(.5);
      await tester.pumpAndSettle();
      goTo(0);
      expect(await tester.pumpAndSettle(), expectedPumpCount);
      expect(
        tester.getSize(find.byKey(containerKey)).height / screenHeight,
        closeTo(.25, precisionErrorTolerance),
      );
    });
  }

  testWidgets('Can animateTo with a nonlinear curve', (WidgetTester tester) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    controller.animateTo(.6, curve: Curves.linear, duration: const Duration(milliseconds: 100));
    // We need to call one pump first to get the animation to start.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.55, precisionErrorTolerance),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );

    controller.animateTo(
      .7,
      curve: const Interval(.5, 1),
      duration: const Duration(milliseconds: 100),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // The curve should result in the sheet not moving for the first 50 ms.
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );
    await tester.pump(const Duration(milliseconds: 25));
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.65, precisionErrorTolerance),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.7, precisionErrorTolerance),
    );
  });

  testWidgets('Can animateTo with a Curves.easeInOutBack curve begin min-size', (
    WidgetTester tester,
  ) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        initialChildSize: 0.25,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    controller.animateTo(
      .6,
      curve: Curves.easeInOutBack,
      duration: const Duration(milliseconds: 500),
    );

    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );
  });

  testWidgets('Can reuse a controller after the old controller is disposed', (
    WidgetTester tester,
  ) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    await tester.pumpAndSettle();

    // Pump a new sheet with the same controller. This will dispose of the old sheet first.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    controller.jumpTo(.6);
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );
  });

  testWidgets('animateTo interrupts other animations', (WidgetTester tester) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: boilerplateWidget(
          null,
          controller: controller,
          stackKey: stackKey,
          containerKey: containerKey,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    await tester.flingFrom(Offset(0, .5 * screenHeight), Offset(0, -.5 * screenHeight), 2000);
    // Wait until `flinFrom` finished dragging, but before the scrollable goes ballistic.
    await tester.pump(const Duration(seconds: 1));

    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(1, precisionErrorTolerance),
    );
    expect(find.text('Item 1'), findsOneWidget);

    controller.animateTo(.9, duration: const Duration(milliseconds: 200), curve: Curves.linear);
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.9, precisionErrorTolerance),
    );
    // The ballistic animation should have been canceled so item 1 should still be visible.
    expect(find.text('Item 1'), findsOneWidget);
  });

  testWidgets('Other animations interrupt animateTo', (WidgetTester tester) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: boilerplateWidget(
          null,
          controller: controller,
          stackKey: stackKey,
          containerKey: containerKey,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    controller.animateTo(1, duration: const Duration(milliseconds: 200), curve: Curves.linear);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.75, precisionErrorTolerance),
    );

    // Interrupt animation and drag downward.
    await tester.drag(find.text('Item 1'), Offset(0, .1 * screenHeight));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.65, precisionErrorTolerance),
    );
  });

  testWidgets('animateTo can be interrupted by other animateTo or jumpTo', (
    WidgetTester tester,
  ) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: boilerplateWidget(
          null,
          controller: controller,
          stackKey: stackKey,
          containerKey: containerKey,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    controller.animateTo(1, duration: const Duration(milliseconds: 200), curve: Curves.linear);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.75, precisionErrorTolerance),
    );

    // Interrupt animation with a new `animateTo`.
    controller.animateTo(.25, duration: const Duration(milliseconds: 200), curve: Curves.linear);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.5, precisionErrorTolerance),
    );

    // Interrupt animation with a jump.
    controller.jumpTo(.6);
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );
  });

  testWidgets('Can get size and pixels', (WidgetTester tester) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    expect(controller.sizeToPixels(.25), .25 * screenHeight);
    expect(controller.pixelsToSize(.25 * screenHeight), .25);

    controller.animateTo(.6, duration: const Duration(milliseconds: 200), curve: Curves.linear);
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );
    expect(controller.size, closeTo(.6, precisionErrorTolerance));
    expect(controller.pixels, closeTo(.6 * screenHeight, precisionErrorTolerance));

    await tester.drag(find.text('Item 5'), Offset(0, .2 * screenHeight));
    expect(controller.size, closeTo(.4, precisionErrorTolerance));
    expect(controller.pixels, closeTo(.4 * screenHeight, precisionErrorTolerance));
  });

  testWidgets('Cannot use a controller in multiple sheets at once', (WidgetTester tester) async {
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            boilerplateWidget(null, controller: controller),
            boilerplateWidget(null, controller: controller),
          ],
        ),
      ),
    );
    final Object? exception = tester.takeException();
    expect(exception, isFlutterError);
    expect(
      (exception! as FlutterError).toStringDeep(),
      'FlutterError\n'
      '   A DraggableScrollableController was used by more than one\n'
      '   DraggableScrollableSheet at the same time.\n'
      '   A DraggableScrollableController can only control one sheet at a\n'
      '   time, but at the end of the frame two sheets that use it were in\n'
      '   the tree.\n'
      '   Use a separate DraggableScrollableController for each sheet.\n',
    );
  });

  testWidgets('Can listen for changes in sheet size', (WidgetTester tester) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final loggedSizes = <double>[];
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    controller.addListener(() {
      loggedSizes.add(controller.size);
    });
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    // The initial size shouldn't be logged because no change has occurred yet.
    expect(loggedSizes.isEmpty, true);

    await tester.drag(find.text('Item 1'), Offset(0, .1 * screenHeight), touchSlopY: 0);
    await tester.pumpAndSettle();
    expect(loggedSizes, <double>[.4].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();

    await tester.timedDrag(
      find.text('Item 1'),
      Offset(0, -.1 * screenHeight),
      const Duration(seconds: 1),
      frequency: 2,
    );
    await tester.pumpAndSettle();
    expect(loggedSizes, <double>[.45, .5].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();

    controller.jumpTo(.6);
    await tester.pumpAndSettle();
    expect(loggedSizes, <double>[.6].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();

    controller.animateTo(1, duration: const Duration(milliseconds: 400), curve: Curves.linear);
    await tester.pumpAndSettle();
    expect(
      loggedSizes,
      <double>[.7, .8, .9, 1].map((double v) => closeTo(v, precisionErrorTolerance)),
    );
    loggedSizes.clear();

    DraggableScrollableActuator.reset(tester.element(find.byKey(containerKey)));
    await tester.pumpAndSettle();
    expect(loggedSizes, <double>[.5].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();
  });

  testWidgets('Listener does not fire on parameter change and persists after change', (
    WidgetTester tester,
  ) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final loggedSizes = <double>[];
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    controller.addListener(() {
      loggedSizes.add(controller.size);
    });
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    expect(loggedSizes.isEmpty, true);

    await tester.drag(find.text('Item 1'), Offset(0, .1 * screenHeight), touchSlopY: 0);
    await tester.pumpAndSettle();
    expect(loggedSizes, <double>[.4].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();

    // Update a parameter without forcing a change in the current size.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        minChildSize: .1,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    expect(loggedSizes.isEmpty, true);

    await tester.drag(find.text('Item 1'), Offset(0, .1 * screenHeight), touchSlopY: 0);
    await tester.pumpAndSettle();
    expect(loggedSizes, <double>[.3].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();
  });

  testWidgets('Listener fires if a parameter change forces a change in size', (
    WidgetTester tester,
  ) async {
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final loggedSizes = <double>[];
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    controller.addListener(() {
      loggedSizes.add(controller.size);
    });
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    expect(loggedSizes.isEmpty, true);

    // Set a new `initialChildSize` which will trigger a size change because we
    // haven't moved away initial size yet.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        initialChildSize: .6,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    expect(loggedSizes, <double>[.6].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();

    // Move away from initial child size.
    await tester.drag(find.text('Item 1'), Offset(0, .3 * screenHeight), touchSlopY: 0);
    await tester.pumpAndSettle();
    expect(loggedSizes, <double>[.3].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();

    // Set a `minChildSize` greater than the current size.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        minChildSize: .4,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    expect(loggedSizes, <double>[.4].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();
  });

  testWidgets('Invalid controller interactions throw assertion errors', (
    WidgetTester tester,
  ) async {
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    // Can't use a controller before attaching it.
    expect(() => controller.jumpTo(.1), throwsAssertionError);

    expect(() => controller.pixels, throwsAssertionError);
    expect(() => controller.size, throwsAssertionError);
    expect(() => controller.pixelsToSize(0), throwsAssertionError);
    expect(() => controller.sizeToPixels(0), throwsAssertionError);

    await tester.pumpWidget(boilerplateWidget(null, controller: controller));

    // Can't jump or animate to invalid sizes.
    expect(() => controller.jumpTo(-1), throwsAssertionError);
    expect(() => controller.jumpTo(1.1), throwsAssertionError);
    expect(
      () =>
          controller.animateTo(-1, duration: const Duration(milliseconds: 1), curve: Curves.linear),
      throwsAssertionError,
    );
    expect(
      () => controller.animateTo(
        1.1,
        duration: const Duration(milliseconds: 1),
        curve: Curves.linear,
      ),
      throwsAssertionError,
    );

    // Can't use animateTo with a zero duration.
    expect(
      () => controller.animateTo(.5, duration: Duration.zero, curve: Curves.linear),
      throwsAssertionError,
    );
  });

  group('DraggableScrollableSheet recreated with the same controller', () {
    Widget sheet(DraggableScrollableController controller, {Key? key}) {
      return DraggableScrollableSheet(
        key: key,
        controller: controller,
        builder: (BuildContext context, ScrollController scrollController) {
          return SingleChildScrollView(
            controller: scrollController,
            child: const SizedBox(height: 1000),
          );
        },
      );
    }

    Widget column({
      required bool insertSibling,
      required DraggableScrollableController controller,
    }) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: <Widget>[
            if (insertSibling) const Expanded(child: SizedBox.expand()),
            Expanded(child: sheet(controller)),
          ],
        ),
      );
    }

    testWidgets('stays attached when an un-keyed sibling is inserted before the sheet', (
      WidgetTester tester,
    ) async {
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(column(insertSibling: false, controller: controller));
      expect(controller.isAttached, isTrue);

      // The sibling makes the sheet's State be recreated: the old State is
      // deactivated and detaches before the new one attaches.
      await tester.pumpWidget(column(insertSibling: true, controller: controller));
      expect(tester.takeException(), isNull);
      // Disposing the old State must not detach the new one.
      expect(controller.isAttached, isTrue);

      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.jumpTo(0.3);
      await tester.pump();
      expect(controller.size, moreOrLessEquals(0.3));
      expect(notifications, 1);
    });

    testWidgets('can be reattached after the recreated sheet is removed', (
      WidgetTester tester,
    ) async {
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(column(insertSibling: false, controller: controller));
      await tester.pumpWidget(column(insertSibling: true, controller: controller));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(controller.isAttached, isFalse);

      await tester.pumpWidget(column(insertSibling: false, controller: controller));
      expect(tester.takeException(), isNull);
      expect(controller.isAttached, isTrue);
    });

    testWidgets('reattaches when the sheet is moved with a GlobalKey', (WidgetTester tester) async {
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      final GlobalKey sheetKey = GlobalKey();
      Widget build({required bool wrapped}) {
        final Widget keyedSheet = sheet(controller, key: sheetKey);
        return Directionality(
          textDirection: TextDirection.ltr,
          child: wrapped ? Padding(padding: EdgeInsets.zero, child: keyedSheet) : keyedSheet,
        );
      }

      await tester.pumpWidget(build(wrapped: false));
      final State<StatefulWidget> state = sheetKey.currentState!;
      expect(controller.isAttached, isTrue);

      // Moving the sheet deactivates its State and activates it again.
      await tester.pumpWidget(build(wrapped: true));
      expect(tester.takeException(), isNull);
      expect(sheetKey.currentState, same(state));
      expect(controller.isAttached, isTrue);

      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.jumpTo(0.3);
      await tester.pump();
      expect(controller.size, moreOrLessEquals(0.3));
      expect(notifications, 1);
    });

    testWidgets('stays attached when an un-keyed sibling before the sheet is removed', (
      WidgetTester tester,
    ) async {
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(column(insertSibling: true, controller: controller));
      expect(controller.isAttached, isTrue);

      // The first Expanded is updated to hold a new sheet before the second
      // Expanded, with the old sheet, is removed. The new sheet takes the
      // controller over.
      await tester.pumpWidget(column(insertSibling: false, controller: controller));
      expect(tester.takeException(), isNull);
      expect(controller.isAttached, isTrue);

      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.jumpTo(0.3);
      await tester.pump();
      expect(controller.size, moreOrLessEquals(0.3));
      expect(notifications, 1);
    });

    testWidgets('stays attached when the key of the sheet changes under an un-keyed parent', (
      WidgetTester tester,
    ) async {
      // Regression test for https://github.com/flutter/flutter/issues/178145.
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      Widget build(Key key) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: <Widget>[Expanded(child: sheet(controller, key: key))],
          ),
        );
      }

      await tester.pumpWidget(build(const ValueKey<int>(1)));
      await tester.pumpWidget(build(const ValueKey<int>(2)));
      expect(tester.takeException(), isNull);
      expect(controller.isAttached, isTrue);

      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.jumpTo(0.3);
      await tester.pump();
      expect(controller.size, moreOrLessEquals(0.3));
      expect(notifications, 1);
    });

    testWidgets('stays attached when the key of a parent in a Column changes', (
      WidgetTester tester,
    ) async {
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      Widget build(Key key) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: <Widget>[Expanded(key: key, child: sheet(controller))],
          ),
        );
      }

      await tester.pumpWidget(build(const ValueKey<int>(1)));
      // The new Expanded, with a new sheet, is built before the old one is
      // removed.
      await tester.pumpWidget(build(const ValueKey<int>(2)));
      expect(tester.takeException(), isNull);
      expect(controller.isAttached, isTrue);

      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.jumpTo(0.3);
      await tester.pump();
      expect(controller.size, moreOrLessEquals(0.3));
      expect(notifications, 1);
    });

    testWidgets('a GlobalKey sheet can be put back after another sheet took its controller', (
      WidgetTester tester,
    ) async {
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      final GlobalKey sheetKey = GlobalKey();
      Widget build({required bool keyedSheet}) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: <Widget>[
              // Keying the parents makes the new sheet be built before the old
              // one is removed.
              Expanded(
                key: ValueKey<bool>(keyedSheet),
                child: keyedSheet ? sheet(controller, key: sheetKey) : sheet(controller),
              ),
            ],
          ),
        );
      }

      await tester.pumpWidget(build(keyedSheet: true));
      await tester.pumpWidget(build(keyedSheet: false));
      expect(tester.takeException(), isNull);
      expect(sheetKey.currentState, isNull);
      expect(controller.isAttached, isTrue);

      await tester.pumpWidget(build(keyedSheet: true));
      expect(tester.takeException(), isNull);
      expect(sheetKey.currentState, isNotNull);
      expect(controller.isAttached, isTrue);

      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.jumpTo(0.3);
      await tester.pump();
      expect(controller.size, moreOrLessEquals(0.3));
      expect(notifications, 1);
    });
  });

  testWidgets('DraggableScrollableController must be attached before using any of its parameters', (
    WidgetTester tester,
  ) async {
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    expect(controller.isAttached, false);
    expect(() => controller.size, throwsAssertionError);
    final Widget boilerplate = boilerplateWidget(null, minChildSize: 0.4, controller: controller);
    await tester.pumpWidget(boilerplate);
    expect(controller.isAttached, true);
    expect(controller.size, isNotNull);
  });

  testWidgets('DraggableScrollableController.animateTo after detach', (WidgetTester tester) async {
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(boilerplateWidget(() {}, controller: controller));

    controller.animateTo(0.0, curve: Curves.linear, duration: const Duration(milliseconds: 200));
    await tester.pump();

    // Dispose the DraggableScrollableSheet
    await tester.pumpWidget(const SizedBox.shrink());
    // Controller should be detached and no exception should be thrown
    expect(controller.isAttached, false);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DraggableScrollableSheet should not reset programmatic drag on rebuild', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/101114
    const Key stackKey = ValueKey<String>('stack');
    const Key containerKey = ValueKey<String>('container');
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    await tester.pumpAndSettle();
    final double screenHeight = tester.getSize(find.byKey(stackKey)).height;

    controller.jumpTo(.6);
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );

    // Force an arbitrary rebuild by pushing a new widget.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    // Sheet remains at .6.
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );

    controller.reset();
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.5, precisionErrorTolerance),
    );

    controller.animateTo(.6, curve: Curves.linear, duration: const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );

    // Force an arbitrary rebuild by pushing a new widget.
    await tester.pumpWidget(
      boilerplateWidget(
        null,
        controller: controller,
        stackKey: stackKey,
        containerKey: containerKey,
      ),
    );
    // Sheet remains at .6.
    expect(
      tester.getSize(find.byKey(containerKey)).height / screenHeight,
      closeTo(.6, precisionErrorTolerance),
    );
  });

  testWidgets('DraggableScrollableSheet should respect NeverScrollableScrollPhysics', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/121021
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    Widget buildFrame(ScrollPhysics? physics) {
      return TestWidgetsApp(
        home: DraggableScrollableSheet(
          controller: controller,
          initialChildSize: 0.25,
          builder: (BuildContext context, ScrollController scrollController) {
            return ListView(
              physics: physics,
              controller: scrollController,
              children: <Widget>[
                const Text('Drag me!'),
                Container(height: 10000.0, color: const Color(0xFF0000FF)),
              ],
            );
          },
        ),
      );
    }

    await tester.pumpWidget(buildFrame(const NeverScrollableScrollPhysics()));

    final double initPixels = controller.pixels;

    await tester.drag(find.text('Drag me!'), const Offset(0, -300));
    await tester.pumpAndSettle();

    //Should not allow user scrolling.
    expect(controller.pixels, initPixels);

    await tester.pumpWidget(buildFrame(null));

    await tester.drag(find.text('Drag me!'), const Offset(0, -300.0));
    await tester.pumpAndSettle();

    //Allow user scrolling.
    expect(controller.pixels, initPixels + 300.0);
  });

  testWidgets('DraggableScrollableSheet should not rebuild every frame while dragging', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/67219
    var buildCount = 0;
    await tester.pumpWidget(
      TestWidgetsApp(
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return DraggableScrollableSheet(
              initialChildSize: 0.25,
              snap: true,
              snapSizes: const <double>[0.25, 0.5, 1.0],
              builder: (BuildContext context, ScrollController scrollController) {
                buildCount++;
                return ListView(
                  controller: scrollController,
                  children: <Widget>[
                    const Text('Drag me!'),
                    TestButton(onPressed: () => setState(() {}), child: const Text('Rebuild')),
                    Container(height: 10000, color: const Color(0xFF0000FF)),
                  ],
                );
              },
            );
          },
        ),
      ),
    );

    expect(buildCount, 1);

    await tester.fling(find.text('Drag me!'), const Offset(0, -300), 300);
    await tester.pumpAndSettle();

    // No need to rebuild the scrollable sheet, as only position has changed.
    expect(buildCount, 1);

    await tester.tap(find.text('Rebuild'));
    await tester.pump();

    // DraggableScrollableSheet has rebuilt, so expect the builder to be called.
    expect(buildCount, 2);
  });

  testWidgets('DraggableScrollableSheet controller can be changed', (WidgetTester tester) async {
    final controller1 = DraggableScrollableController();
    addTearDown(controller1.dispose);
    final controller2 = DraggableScrollableController();
    addTearDown(controller2.dispose);
    final loggedSizes = <double>[];

    var controller = controller1;
    await tester.pumpWidget(
      TestWidgetsApp(
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return DraggableScrollableSheet(
              initialChildSize: 0.25,
              snap: true,
              snapSizes: const <double>[0.25, 0.5, 1.0],
              controller: controller,
              builder: (BuildContext context, ScrollController scrollController) {
                return ListView(
                  controller: scrollController,
                  children: <Widget>[
                    TestButton(
                      onPressed: () => setState(() {
                        controller = controller2;
                      }),
                      child: const Text('Switch controller'),
                    ),
                    Container(height: 10000, color: const Color(0xFF0000FF)),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
    expect(controller1.isAttached, true);
    expect(controller2.isAttached, false);

    controller1.addListener(() {
      loggedSizes.add(controller1.size);
    });
    controller1.jumpTo(0.5);
    expect(loggedSizes, <double>[0.5].map((double v) => closeTo(v, precisionErrorTolerance)));
    loggedSizes.clear();

    await tester.tap(find.text('Switch controller'));
    await tester.pump();

    expect(controller1.isAttached, false);
    expect(controller2.isAttached, true);

    controller2.addListener(() {
      loggedSizes.add(controller2.size);
    });
    controller2.jumpTo(1.0);
    expect(loggedSizes, <double>[1.0].map((double v) => closeTo(v, precisionErrorTolerance)));
  });

  testWidgets('DraggableScrollableSheet controller can be changed while animating', (
    WidgetTester tester,
  ) async {
    final controller1 = DraggableScrollableController();
    addTearDown(controller1.dispose);
    final controller2 = DraggableScrollableController();
    addTearDown(controller2.dispose);

    var controller = controller1;
    await tester.pumpWidget(
      TestWidgetsApp(
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return DraggableScrollableSheet(
              initialChildSize: 0.25,
              snap: true,
              snapSizes: const <double>[0.25, 0.5, 1.0],
              controller: controller,
              builder: (BuildContext context, ScrollController scrollController) {
                return ListView(
                  controller: scrollController,
                  children: <Widget>[
                    TestButton(
                      onPressed: () => setState(() {
                        controller = controller2;
                      }),
                      child: const Text('Switch controller'),
                    ),
                    Container(height: 10000, color: const Color(0xFF0000FF)),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
    expect(controller1.isAttached, true);
    expect(controller2.isAttached, false);

    controller1.animateTo(0.5, curve: Curves.linear, duration: const Duration(milliseconds: 200));
    await tester.pump();

    await tester.tap(find.text('Switch controller'));
    await tester.pump();

    expect(controller1.isAttached, false);
    expect(controller2.isAttached, true);

    controller2.animateTo(1.0, curve: Curves.linear, duration: const Duration(milliseconds: 200));
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    expect(controller1.isAttached, false);
    expect(controller2.isAttached, false);
  });

  testWidgets('$DraggableScrollableController dispatches creation in constructor.', (
    WidgetTester widgetTester,
  ) async {
    await expectLater(
      await memoryEvents(
        () async => DraggableScrollableController().dispose(),
        DraggableScrollableController,
      ),
      areCreateAndDispose,
    );
  });

  testWidgets('DraggableScrollableSheet respects shouldCloseOnMinExtent', (
    WidgetTester tester,
  ) async {
    final controller = DraggableScrollableController();
    DraggableScrollableNotification? receivedNotification;

    Future<void> pumpWidgetAndFling() async {
      await tester.pumpWidget(
        boilerplateWidget(
          null,
          controller: controller,
          shouldCloseOnMinExtent: false,
          onDraggableScrollableNotification: (DraggableScrollableNotification notification) {
            receivedNotification = notification;
            return false;
          },
        ),
      );

      await tester.flingFrom(const Offset(0, 325), const Offset(0, -325), 200);
      await tester.pumpAndSettle();
    }

    await pumpWidgetAndFling();
    expect(receivedNotification!.shouldCloseOnMinExtent, isFalse);

    receivedNotification = null;
    controller.jumpTo(0.5);

    // Construct the widget a second time, to ensure didUpdateWidget is called.
    await pumpWidgetAndFling();
    expect(receivedNotification!.shouldCloseOnMinExtent, isFalse);
    controller.dispose();
  });

  // Regression test for https://github.com/flutter/flutter/issues/140701
  testWidgets('DraggableScrollableSheet snaps exactly to minChildSize', (
    WidgetTester tester,
  ) async {
    double? lastExtent;

    await tester.pumpWidget(
      boilerplateWidget(
        null,
        snap: true,
        onDraggableScrollableNotification: (DraggableScrollableNotification notification) {
          lastExtent = notification.extent;
          return false;
        },
      ),
    );

    // One of the conditions for reproducing the round-off error.
    await tester.fling(find.text('Item 1'), const Offset(0, 100), 2000);
    await tester.pumpFrames(
      tester.widget(find.byType(Directionality)),
      const Duration(milliseconds: 500),
    );
    expect(lastExtent, .25);
  });

  testWidgets(
    'DraggableScrollableSheet with BouncingScrollPhysics snaps when bouncing over max extent',
    (WidgetTester tester) async {
      double? lastExtent;

      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);

      final children = List<Widget>.generate(12, (int index) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Container(color: const Color(0xFF00FF00), height: 100, child: Text('Item $index')),
        );
      });
      children.insert(0, Container(color: const Color(0xFF00FF00), height: 100));

      await tester.pumpWidget(
        TestWidgetsApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              return DraggableScrollableSheet(
                initialChildSize: 0.25,
                snap: true,
                snapSizes: const <double>[0.25, 0.5, 1.0],
                controller: controller,
                builder: (BuildContext context, ScrollController scrollController) {
                  return NotificationListener<DraggableScrollableNotification>(
                    onNotification: (DraggableScrollableNotification notification) {
                      lastExtent = notification.extent;
                      return false;
                    },
                    child: ColoredBox(
                      color: const Color(0xFFABCDEF),
                      child: CustomScrollView(
                        physics: const BouncingScrollPhysics(),
                        controller: scrollController,
                        slivers: <Widget>[
                          SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (_, int index) => children[index],
                              childCount: children.length,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      );

      await tester.pumpAndSettle();
      final double itemHeight = tester.getSize(find.text('Item 0')).height;

      controller.jumpTo(1.0);
      await tester.pumpAndSettle();

      await tester.fling(find.text('Item 0'), Offset(0, -itemHeight), 100);
      await tester.pumpFrames(
        tester.widget(find.byType(TestWidgetsApp)),
        const Duration(milliseconds: 500),
      );

      await tester.fling(find.text('Item 2'), Offset(0, itemHeight), 500);
      await tester.pumpFrames(
        tester.widget(find.byType(TestWidgetsApp)),
        const Duration(milliseconds: 500),
      );

      expect(lastExtent, 1.0);
    },
  );

  testWidgets('A touch lifted while the sheet snaps does not assert _hold == null', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/195744
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      TestWidgetsApp(
        home: GestureDetector(
          // A competing gesture recognizer ensures that the drag recognizer
          // does not win the arena unconditionally on pointer down, reproducing
          // _handleDragCancel when a touch lifts without dragging.
          onTap: () {},
          child: DraggableScrollableSheet(
            controller: controller,
            initialChildSize: 2 / 3,
            minChildSize: 1 / 3,
            snap: true,
            snapSizes: const <double>[2 / 3],
            builder: (BuildContext context, ScrollController scrollController) {
              return SingleChildScrollView(
                controller: scrollController,
                child: Column(children: <Widget>[for (int i = 0; i < 40; i++) Text('Line $i')]),
              );
            },
          ),
        ),
      ),
    );

    expect(controller.size, 2 / 3);

    final Finder line = find.text('Line 3');
    final TestGesture drag = await tester.startGesture(tester.getCenter(line));
    await drag.moveBy(const Offset(0.0, -60.0));
    await tester.pump();
    await drag.moveBy(const Offset(0.0, -60.0));
    await tester.pump();
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    // Assert mid-snap state: sheet has started snapping towards 2 / 3.
    final double midSnapSize = controller.size;
    expect(midSnapSize, greaterThan(2 / 3));
    expect(midSnapSize, lessThan(1.0));

    // Touch the sheet while it is snapping, then lift without dragging.
    final TestGesture touch = await tester.startGesture(tester.getCenter(line));
    await tester.pump();

    // Assert hold callback contract: touching the sheet halts the snap animation
    // and holds the position stationary.
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.size, midSnapSize);

    // Lifting touch releases the hold.
    await touch.up();
    await tester.pump();

    expect(tester.takeException(), isNull);

    // Let the sheet finish settling to its final snapped size.
    await tester.pumpAndSettle();
    expect(controller.size, 2 / 3);
  });

  testWidgets('position.hold callback is called once when superseded by snap and drag', (
    WidgetTester tester,
  ) async {
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    late ScrollController innerController;

    await tester.pumpWidget(
      TestWidgetsApp(
        home: DraggableScrollableSheet(
          controller: controller,
          snap: true,
          snapSizes: const <double>[0.5, 1.0],
          builder: (BuildContext context, ScrollController scrollController) {
            innerController = scrollController;
            return SingleChildScrollView(
              controller: scrollController,
              child: const SizedBox(height: 1000),
            );
          },
        ),
      ),
    );

    // Drag the sheet midway between 0.5 and 1.0 so extent.hasDragged is true
    // and _shouldSnap() is true.
    final Drag initialDrag = innerController.position.drag(DragStartDetails(), () {});
    initialDrag.update(
      DragUpdateDetails(
        globalPosition: Offset.zero,
        delta: const Offset(0.0, -90.0),
        primaryDelta: -90.0,
      ),
    );
    expect(controller.size, greaterThan(0.5));
    expect(controller.size, lessThan(1.0));

    var holdCanceledCount = 0;
    final ScrollHoldController hold = innerController.position.hold(() {
      holdCanceledCount++;
    });
    expect(holdCanceledCount, 0);

    // Cancelled when superseded by snap (hold.cancel() calls goBallistic(0.0)):
    hold.cancel();
    expect(holdCanceledCount, 1);
    await tester.pumpAndSettle();
    expect(holdCanceledCount, 1);
    expect(controller.size, 0.5);

    // Re-register hold callback:
    innerController.position.hold(() {
      holdCanceledCount++;
    });
    expect(holdCanceledCount, 1);

    // Cancelled when superseded by drag:
    final Drag drag = innerController.position.drag(DragStartDetails(), () {});
    expect(holdCanceledCount, 2);
    drag.update(
      DragUpdateDetails(
        globalPosition: Offset.zero,
        delta: const Offset(0.0, 90.0),
        primaryDelta: 90.0,
      ),
    );
    drag.end(DragEndDetails(primaryVelocity: 0.0));
    await tester.pumpAndSettle();
    expect(holdCanceledCount, 2);
  });

  testWidgets('snapAnimationDuration settles within the specified duration without pumpAndSettle', (
    WidgetTester tester,
  ) async {
    const snapDuration = Duration(milliseconds: 500);
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      TestWidgetsApp(
        home: DraggableScrollableSheet(
          controller: controller,
          snap: true,
          snapAnimationDuration: snapDuration,
          snapSizes: const <double>[0.5, 1.0],
          builder: (BuildContext context, ScrollController scrollController) {
            return SingleChildScrollView(
              controller: scrollController,
              child: Column(children: <Widget>[for (var i = 0; i < 40; i++) Text('Item $i')]),
            );
          },
        ),
      ),
    );

    expect(controller.size, 0.5);

    // Drag up past the midpoint (0.75) and release to trigger snap towards 1.0.
    final TestGesture drag = await tester.startGesture(tester.getCenter(find.text('Item 0')));
    await drag.moveBy(const Offset(0.0, -100.0));
    await tester.pump();
    await drag.moveBy(const Offset(0.0, -100.0));
    await tester.pump();
    await drag.up();
    await tester.pump();

    // Pump 16ms frames covering snapDuration (32 frames * 16ms = 512ms >= 500ms).
    for (var i = 0; i < 32; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    // Must be fully settled at 1.0 without pumpAndSettle().
    expect(controller.size, 1.0);
  });

  testWidgets(
    'Tapping child during snap halts sheet without firing child onTap, and fires onTap once settled',
    (WidgetTester tester) async {
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      var childTaps = 0;

      await tester.pumpWidget(
        TestWidgetsApp(
          home: DraggableScrollableSheet(
            controller: controller,
            snap: true,
            snapSizes: const <double>[0.5, 1.0],
            builder: (BuildContext context, ScrollController scrollController) {
              return SingleChildScrollView(
                controller: scrollController,
                child: Column(
                  children: <Widget>[
                    GestureDetector(
                      onTap: () {
                        childTaps++;
                      },
                      child: const SizedBox(height: 100, child: Text('Tap Target')),
                    ),
                    for (var i = 0; i < 40; i++) Text('Item $i'),
                  ],
                ),
              );
            },
          ),
        ),
      );

      expect(controller.size, 0.5);

      // Drag up and release to trigger snap towards 0.5.
      final TestGesture drag = await tester.startGesture(tester.getCenter(find.text('Item 5')));
      await drag.moveBy(const Offset(0.0, -60.0));
      await tester.pump();
      await drag.moveBy(const Offset(0.0, -60.0));
      await tester.pump();
      await drag.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32)); // In flight

      final double midSnapSize = controller.size;
      expect(midSnapSize, greaterThan(0.5));
      expect(midSnapSize, lessThan(1.0));

      // Touch child while sheet is snapping.
      final TestGesture touch = await tester.startGesture(
        tester.getCenter(find.text('Tap Target')),
      );
      await tester.pump();

      // Sheet animation is halted while held.
      await tester.pump(const Duration(milliseconds: 50));
      expect(controller.size, midSnapSize);

      // Lifting touch does not fire child onTap because pointer events were ignored during snap.
      await touch.up();
      await tester.pump();
      expect(childTaps, 0);

      // Let sheet settle.
      await tester.pumpAndSettle();

      // Once settled, tapping child triggers onTap.
      await tester.tap(find.text('Tap Target'));
      await tester.pump();
      expect(childTaps, 1);
    },
  );

  testWidgets('flinging a non-snapping sheet downward transitions isScrollingNotifier to false', (
    WidgetTester tester,
  ) async {
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    late ScrollController innerController;

    await tester.pumpWidget(
      TestWidgetsApp(
        home: DraggableScrollableSheet(
          controller: controller,
          builder: (BuildContext context, ScrollController scrollController) {
            innerController = scrollController;
            return SingleChildScrollView(
              controller: scrollController,
              child: Column(children: <Widget>[for (var i = 0; i < 40; i++) Text('Item $i')]),
            );
          },
        ),
      ),
    );

    expect(controller.size, 0.5);
    expect(innerController.position.isScrollingNotifier.value, isFalse);

    // A short, fast drag: the drag itself leaves the sheet above minChildSize
    // (0.25), and the fling that follows carries it the rest of the way.
    await tester.fling(find.text('Item 1'), const Offset(0.0, 60.0), 2000.0);
    expect(controller.size, greaterThan(0.25));
    expect(innerController.position.isScrollingNotifier.value, isTrue);
    // Pump frames until the sheet reaches minChildSize.
    for (var i = 0; i < 30 && controller.size > 0.25; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.size, 0.25);
    // At minChildSize the leftover velocity goes to the scrollable, which
    // cannot scroll any further, so the position goes idle.
    await tester.pump(const Duration(milliseconds: 16));
    expect(innerController.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets(
    'sheet at 0.6 with list at maxScrollExtent, flinging up keeps pixels <= maxScrollExtent on every frame',
    (WidgetTester tester) async {
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      late ScrollController innerController;

      await tester.pumpWidget(
        TestWidgetsApp(
          home: DraggableScrollableSheet(
            controller: controller,
            builder: (BuildContext context, ScrollController scrollController) {
              innerController = scrollController;
              return ListView.builder(
                controller: scrollController,
                itemCount: 100,
                itemBuilder: (BuildContext context, int index) =>
                    SizedBox(height: 50.0, child: Text('Item $index')),
              );
            },
          ),
        ),
      );

      controller.jumpTo(0.6);
      await tester.pumpAndSettle();
      expect(controller.size, 0.6);

      innerController.jumpTo(innerController.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(innerController.position.pixels, innerController.position.maxScrollExtent);

      // Fling up on the list.
      await tester.fling(find.byType(ListView), const Offset(0.0, -200.0), 2000.0);

      // Verify pixels <= maxScrollExtent on every frame as the sheet expands.
      while (tester.binding.hasScheduledFrame) {
        expect(
          innerController.position.pixels,
          lessThanOrEqualTo(innerController.position.maxScrollExtent),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controller.size, 1.0);
      expect(
        innerController.position.pixels,
        lessThanOrEqualTo(innerController.position.maxScrollExtent),
      );
    },
  );

  testWidgets(
    'A snap from rest does not scroll the list when the sheet reaches its max size early',
    (WidgetTester tester) async {
      final controller = DraggableScrollableController();
      addTearDown(controller.dispose);
      late ScrollController innerController;
      // The same list instance on every build, so that a rebuild does not start
      // a new snap.
      const snapSizes = <double>[0.5];

      Widget buildSheet({required double maxChildSize}) {
        return TestWidgetsApp(
          home: DraggableScrollableSheet(
            controller: controller,
            maxChildSize: maxChildSize,
            snap: true,
            snapSizes: snapSizes,
            builder: (BuildContext context, ScrollController scrollController) {
              innerController = scrollController;
              return ListView.builder(
                controller: scrollController,
                itemExtent: 50.0,
                itemCount: 60,
                itemBuilder: (BuildContext context, int index) => Text('Item $index'),
              );
            },
          ),
        );
      }

      await tester.pumpWidget(buildSheet(maxChildSize: 1.0));

      // Drag from 0.5 up past the midpoint and release at rest: the sheet starts
      // snapping towards 1.0.
      await tester.drag(find.text('Item 1'), const Offset(0.0, -200.0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.size, greaterThan(0.5));
      expect(controller.size, lessThan(0.9));

      // The max size shrinks while the snap is running, so the sheet reaches its
      // max size on the next frame, before the snap animation is done. Pump
      // frame by frame: pumpAndSettle's 100ms steps would skip past that moment.
      await tester.pumpWidget(buildSheet(maxChildSize: 0.9));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(controller.size, 0.9);

      // The drag was released at rest, so nothing should have scrolled the list.
      expect(innerController.position.pixels, 0.0);
    },
  );

  testWidgets(
    'Switching the scrollable to another controller while the sheet snaps does not throw',
    (WidgetTester tester) async {
      final otherController = ScrollController();
      addTearDown(otherController.dispose);
      var useSheetController = true;
      late StateSetter setState;

      await tester.pumpWidget(
        TestWidgetsApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter stateSetter) {
              setState = stateSetter;
              return DraggableScrollableSheet(
                snap: true,
                snapSizes: const <double>[0.5, 1.0],
                snapAnimationDuration: const Duration(seconds: 1),
                builder: (BuildContext context, ScrollController scrollController) {
                  return SingleChildScrollView(
                    controller: useSheetController ? scrollController : otherController,
                    child: Column(children: <Widget>[for (var i = 0; i < 40; i++) Text('Item $i')]),
                  );
                },
              );
            },
          ),
        ),
      );

      // Drag up and release so that the sheet starts snapping back towards 0.5.
      final TestGesture drag = await tester.startGesture(tester.getCenter(find.text('Item 5')));
      await drag.moveBy(const Offset(0.0, -60.0));
      await tester.pump();
      await drag.moveBy(const Offset(0.0, -60.0));
      await tester.pump();
      await drag.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      // The scrollable stops using the sheet's controller mid-snap, so its new
      // ScrollPosition absorbs the activity that was moving the sheet.
      setState(() {
        useSheetController = false;
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.takeException(), isNull);
      expect(otherController.position.isScrollingNotifier.value, isFalse);

      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
