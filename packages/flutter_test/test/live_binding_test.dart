// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

// This file is for testings that require a `LiveTestWidgetsFlutterBinding`
void main() {
  final binding = LiveTestWidgetsFlutterBinding();
  testWidgets('Widgets are built within the current test zone (test 1 of 2)', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/113885
    Zone? buildZone;
    final Zone bodyZone = Zone.current;
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Builder(
          builder: (BuildContext context) {
            buildZone = Zone.current;
            return const Text('Test 1');
          },
        ),
      ),
    );
    expect(buildZone, equals(bodyZone));
  });

  testWidgets('Widgets are built within the current test zone (test 2 of 2)', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/113885
    Zone? buildZone;
    final Zone bodyZone = Zone.current;
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Builder(
          builder: (BuildContext context) {
            buildZone = Zone.current;
            return const Text('Test 2');
          },
        ),
      ),
    );
    expect(buildZone, equals(bodyZone));
  });

  testWidgets('Frame callbacks and pointer events run in current test zone (test 1 of 2)', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/113885
    Zone? frameCallbackZone;
    Zone? postFrameCallbackZone;
    Zone? gestureZone;
    final Zone bodyZone = Zone.current;

    tester.binding.scheduleFrameCallback((Duration timeStamp) {
      frameCallbackZone = Zone.current;
    });
    tester.binding.addPostFrameCallback((Duration timeStamp) {
      postFrameCallbackZone = Zone.current;
    });

    await tester.pumpWidget(
      TestWidgetsApp(
        home: GestureDetector(
          onTap: () {
            gestureZone = Zone.current;
          },
          child: const Text('Tap target 1'),
        ),
      ),
    );

    await tester.tap(find.text('Tap target 1'));
    await tester.pump();

    expect(frameCallbackZone, equals(bodyZone));
    expect(postFrameCallbackZone, equals(bodyZone));
    expect(gestureZone, equals(bodyZone));
  });

  testWidgets('Frame callbacks and pointer events run in current test zone (test 2 of 2)', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/113885
    Zone? frameCallbackZone;
    Zone? postFrameCallbackZone;
    Zone? gestureZone;
    final Zone bodyZone = Zone.current;

    tester.binding.scheduleFrameCallback((Duration timeStamp) {
      frameCallbackZone = Zone.current;
    });
    tester.binding.addPostFrameCallback((Duration timeStamp) {
      postFrameCallbackZone = Zone.current;
    });

    await tester.pumpWidget(
      TestWidgetsApp(
        home: GestureDetector(
          onTap: () {
            gestureZone = Zone.current;
          },
          child: const Text('Tap target 2'),
        ),
      ),
    );

    await tester.tap(find.text('Tap target 2'));
    await tester.pump();

    expect(frameCallbackZone, equals(bodyZone));
    expect(postFrameCallbackZone, equals(bodyZone));
    expect(gestureZone, equals(bodyZone));
  });

  testWidgets(
    'Teardown callbacks and frame callbacks in teardown run in current test zone (test 1 of 2)',
    (WidgetTester tester) async {
      // Regression test for https://github.com/flutter/flutter/issues/113885
      final Zone bodyZone = Zone.current;
      addTearDown(() async {
        Zone? teardownBuildZone;
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Builder(
              builder: (BuildContext context) {
                teardownBuildZone = Zone.current;
                return const Text('Teardown 1');
              },
            ),
          ),
        );
        expect(teardownBuildZone, equals(bodyZone));
      });
    },
  );

  testWidgets(
    'Teardown callbacks and frame callbacks in teardown run in current test zone (test 2 of 2)',
    (WidgetTester tester) async {
      // Regression test for https://github.com/flutter/flutter/issues/113885
      final Zone bodyZone = Zone.current;
      addTearDown(() async {
        Zone? teardownBuildZone;
        await tester.pumpWidget(
          TestWidgetsApp(
            home: Builder(
              builder: (BuildContext context) {
                teardownBuildZone = Zone.current;
                return const Text('Teardown 2');
              },
            ),
          ),
        );
        expect(teardownBuildZone, equals(bodyZone));
      });
    },
  );

  testWidgets('Input PointerAddedEvent', (WidgetTester tester) async {
    await tester.pumpWidget(const TestWidgetsApp(home: Text('Test')));
    await tester.pump();
    final TestGesture gesture = await tester.createGesture();
    // This mimics the start of a gesture as seen on a device, where inputs
    // starts with a PointerAddedEvent.
    await gesture.addPointer();
    // The expected result of the test is not to trigger any assert.
  });

  testWidgets('Input PointerHoverEvent', (WidgetTester tester) async {
    PointerHoverEvent? hoverEvent;
    await tester.pumpWidget(
      TestWidgetsApp(
        home: MouseRegion(
          child: const Text('Test'),
          onHover: (PointerHoverEvent event) {
            hoverEvent = event;
          },
        ),
      ),
    );
    await tester.pump();
    final TestGesture gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final Offset location = tester.getCenter(find.text('Test'));
    // for mouse input without a down event, moveTo generates a hover event
    await gesture.moveTo(location);
    expect(hoverEvent, isNotNull);
    expect(hoverEvent!.position, location);
  });

  testWidgets('hitTesting works when using setSurfaceSize', (WidgetTester tester) async {
    var invocations = 0;
    await tester.pumpWidget(
      TestWidgetsApp(
        home: GestureDetector(
          onTap: () {
            invocations++;
          },
          child: const Text('Test'),
        ),
      ),
    );

    await tester.tap(find.byType(Text));
    await tester.pump();
    expect(invocations, 1);

    await tester.binding.setSurfaceSize(const Size(200, 300));
    await tester.pump();
    await tester.tap(find.byType(Text));
    await tester.pump();
    expect(invocations, 2);

    await tester.binding.setSurfaceSize(null);
    await tester.pump();
    await tester.tap(find.byType(Text));
    await tester.pump();
    expect(invocations, 3);
  });

  testWidgets('setSurfaceSize works', (WidgetTester tester) async {
    addTearDown(binding.resetLayers);
    await tester.pumpWidget(const TestWidgetsApp(home: Center(child: Text('Test'))));

    final Size windowCenter = tester.view.physicalSize / tester.view.devicePixelRatio / 2;
    final double windowCenterX = windowCenter.width;
    final double windowCenterY = windowCenter.height;

    Offset widgetCenter = tester.getRect(find.byType(Text)).center;
    expect(widgetCenter.dx, windowCenterX);
    expect(widgetCenter.dy, windowCenterY);

    await tester.binding.setSurfaceSize(const Size(200, 300));
    await tester.pump();
    widgetCenter = tester.getRect(find.byType(Text)).center;
    expect(widgetCenter.dx, 100);
    expect(widgetCenter.dy, 150);

    await tester.binding.setSurfaceSize(null);
    await tester.pump();
    widgetCenter = tester.getRect(find.byType(Text)).center;
    expect(widgetCenter.dx, windowCenterX);
    expect(widgetCenter.dy, windowCenterY);
  });

  testWidgets("reassembleApplication doesn't get stuck", (WidgetTester tester) async {
    // Regression test for https://github.com/flutter/flutter/issues/79150

    await expectLater(tester.binding.reassembleApplication(), completes);
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets(
    'shouldPropagateDevicePointerEvents can override events from ${TestBindingEventSource.device}',
    (WidgetTester tester) async {
      binding.shouldPropagateDevicePointerEvents = true;

      await tester.pumpWidget(_ShowNumTaps());

      final Offset position = tester.getCenter(find.text('0'));

      // Simulates a real device tap.
      //
      // `handlePointerEventForSource defaults to sending events using
      // TestBindingEventSource.device. This will not be forwarded to the actual
      // gesture handlers, unless `shouldPropagateDevicePointerEvents` is true.
      binding.handlePointerEventForSource(PointerDownEvent(position: position));
      binding.handlePointerEventForSource(PointerUpEvent(position: position));

      await tester.pump();

      expect(find.text('1'), findsOneWidget);

      // Reset the value, otherwise the test will fail when it checks that this
      // has not been changed as an invariant.
      binding.shouldPropagateDevicePointerEvents = false;
    },
  );

  group('cancelPointer', () {
    late int tapCount;
    late int tapCancelCount;

    Widget buildTarget() {
      return TestWidgetsApp(
        home: GestureDetector(
          onTap: () => tapCount++,
          onTapCancel: () => tapCancelCount++,
          child: const Text('Target'),
        ),
      );
    }

    void pushRoute(WidgetTester tester) {
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            PageRouteBuilder<void>(
              pageBuilder: (_, _, _) => const Text('Next'),
              transitionDuration: Duration.zero,
              reverseTransitionDuration: Duration.zero,
            ),
          );
    }

    setUp(() {
      tapCount = 0;
      tapCancelCount = 0;
    });

    testWidgets('resets recognizers when a route is pushed while a test pointer is down', (
      WidgetTester tester,
    ) async {
      // Regression test for https://github.com/flutter/flutter/issues/191757
      await tester.pumpWidget(buildTarget());

      final TestGesture gesture = await tester.startGesture(tester.getCenter(find.text('Target')));
      // Navigator cancels the active pointers when a route is pushed.
      pushRoute(tester);
      await tester.pump();

      expect(find.text('Next'), findsOneWidget);
      expect(tapCancelCount, 1);
      expect(tapCount, 0);

      await gesture.up();
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pump();

      await tester.tap(find.text('Target'));
      expect(tapCount, 1);
      expect(tapCancelCount, 1);
    });

    testWidgets('long press keeps working after it pushed a route mid-gesture', (
      WidgetTester tester,
    ) async {
      // Regression test for https://github.com/flutter/flutter/issues/191757
      var longPressCount = 0;
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Builder(
            builder: (BuildContext context) {
              return GestureDetector(
                onLongPress: () {
                  longPressCount++;
                  Navigator.of(context).push(
                    PageRouteBuilder<void>(
                      pageBuilder: (_, _, _) => const Text('Next'),
                      transitionDuration: Duration.zero,
                      reverseTransitionDuration: Duration.zero,
                    ),
                  );
                },
                child: const Text('Target'),
              );
            },
          ),
        ),
      );

      for (var i = 1; i <= 2; i++) {
        final TestGesture gesture = await tester.startGesture(
          tester.getCenter(find.text('Target')),
        );
        // The long press deadline is a real timer under the live binding.
        await Future<void>.delayed(kLongPressTimeout + const Duration(milliseconds: 100));
        await tester.pump();

        expect(longPressCount, i);
        expect(find.text('Next'), findsOneWidget);

        await gesture.up();
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pump();
      }
    });

    testWidgets('routes the cancel of a test pointer to the framework', (
      WidgetTester tester,
    ) async {
      final dispatcher = _RecordingDispatcher();
      final HitTestDispatcher? previousDispatcher = binding.deviceEventDispatcher;
      addTearDown(() => binding.deviceEventDispatcher = previousDispatcher);
      binding.deviceEventDispatcher = dispatcher;
      await tester.pumpWidget(buildTarget());

      const pointer = 23;
      final Offset position = tester.getCenter(find.text('Target'));
      final TestGesture gesture = await tester.startGesture(position, pointer: pointer);

      // A device event for the ID of a test pointer reaches neither the
      // framework nor the device event dispatcher, since the device did not
      // put that pointer down.
      binding.handlePointerEvent(const PointerMoveEvent(pointer: pointer));
      expect(dispatcher.events, isEmpty);
      expect(tapCancelCount, 0);

      binding.cancelPointer(pointer);
      await tester.pump();

      expect(tapCancelCount, 1);
      expect(dispatcher.events, isEmpty);

      await gesture.up();
      await tester.tap(find.text('Target'));
      expect(tapCount, 1);
      expect(dispatcher.events, isEmpty);
    });

    testWidgets('keeps routing the cancel of a device pointer to the device', (
      WidgetTester tester,
    ) async {
      final dispatcher = _RecordingDispatcher();
      final HitTestDispatcher? previousDispatcher = binding.deviceEventDispatcher;
      addTearDown(() => binding.deviceEventDispatcher = previousDispatcher);
      binding.deviceEventDispatcher = dispatcher;
      await tester.pumpWidget(buildTarget());

      const pointer = 24;
      final Offset position = tester.getCenter(find.text('Target'));
      binding.handlePointerEventForSource(PointerDownEvent(pointer: pointer, position: position));
      expect(dispatcher.events.single, isA<PointerDownEvent>());

      binding.cancelPointer(pointer);
      await tester.pump();

      expect(dispatcher.events, hasLength(2));
      expect(dispatcher.events.last, isA<PointerCancelEvent>());
      expect(tapCancelCount, 0);

      // A test pointer that reuses the ID is not affected by the device pointer.
      final TestGesture gesture = await tester.startGesture(position, pointer: pointer);
      await gesture.up();
      expect(tapCount, 1);
      expect(dispatcher.events, hasLength(2));
    });

    testWidgets('keeps device pointers apart from test pointers with the same ID', (
      WidgetTester tester,
    ) async {
      // Regression test for https://github.com/flutter/flutter/issues/121269
      final dispatcher = _RecordingDispatcher();
      final HitTestDispatcher? previousDispatcher = binding.deviceEventDispatcher;
      addTearDown(() => binding.deviceEventDispatcher = previousDispatcher);
      binding.deviceEventDispatcher = dispatcher;
      await tester.pumpWidget(buildTarget());

      const pointer = 27;
      final Offset position = tester.getCenter(find.text('Target'));
      final TestGesture gesture = await tester.startGesture(position, pointer: pointer);

      // A device pointer that goes down and up with the same ID as the test
      // pointer is only dispatched to the device event dispatcher.
      binding.handlePointerEvent(PointerDownEvent(pointer: pointer, position: position));
      binding.handlePointerEvent(PointerUpEvent(pointer: pointer, position: position));
      expect(dispatcher.events, hasLength(2));
      expect(dispatcher.events.first, isA<PointerDownEvent>());
      expect(dispatcher.events.last, isA<PointerUpEvent>());
      expect(tapCount, 0);

      // The test pointer is not affected by the device pointer.
      await gesture.up();
      expect(tapCount, 1);
      expect(tapCancelCount, 0);
    });

    testWidgets('routes the cancel of a test pan/zoom pointer to the framework', (
      WidgetTester tester,
    ) async {
      final dispatcher = _RecordingDispatcher();
      final HitTestDispatcher? previousDispatcher = binding.deviceEventDispatcher;
      addTearDown(() => binding.deviceEventDispatcher = previousDispatcher);
      binding.deviceEventDispatcher = dispatcher;
      var cancelCount = 0;
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Listener(
            onPointerCancel: (PointerCancelEvent event) => cancelCount++,
            child: const Text('Target'),
          ),
        ),
      );

      const pointer = 25;
      final TestGesture gesture = await tester.createGesture(
        pointer: pointer,
        kind: PointerDeviceKind.trackpad,
      );
      await gesture.panZoomStart(tester.getCenter(find.text('Target')));

      binding.cancelPointer(pointer);
      await tester.pump();

      // The synthetic cancel reaches the widget instead of the device dispatcher.
      expect(cancelCount, 1);
      expect(dispatcher.events, isEmpty);
    });

    testWidgets('dropped device events do not stop tracking a test pointer', (
      WidgetTester tester,
    ) async {
      final HitTestDispatcher? previousDispatcher = binding.deviceEventDispatcher;
      addTearDown(() => binding.deviceEventDispatcher = previousDispatcher);
      binding.deviceEventDispatcher = null;
      await tester.pumpWidget(buildTarget());

      const pointer = 26;
      final Offset position = tester.getCenter(find.text('Target'));
      final TestGesture gesture = await tester.startGesture(position, pointer: pointer);

      // Without a device event dispatcher, this device event is dropped before
      // it reaches the framework.
      binding.handlePointerEvent(PointerUpEvent(pointer: pointer, position: position));

      binding.cancelPointer(pointer);
      await tester.pump();

      expect(tapCancelCount, 1);
      expect(tapCount, 0);

      await gesture.up();
      await tester.tap(find.text('Target'));
      expect(tapCount, 1);
    });

    testWidgets('routes resampled test pointer events to the framework', (
      WidgetTester tester,
    ) async {
      final dispatcher = _RecordingDispatcher();
      final HitTestDispatcher? previousDispatcher = binding.deviceEventDispatcher;
      final Duration previousOffset = binding.samplingOffset;
      addTearDown(() {
        binding.deviceEventDispatcher = previousDispatcher;
        binding.resamplingEnabled = false;
        binding.samplingOffset = previousOffset;
      });
      binding.deviceEventDispatcher = dispatcher;
      binding.resamplingEnabled = true;
      // A negative offset delays the resampled events until after the
      // withPointerEventSource scope of the test events has ended.
      binding.samplingOffset = const Duration(milliseconds: -200);
      await tester.pumpWidget(buildTarget());
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }

      final Offset position = tester.getCenter(find.text('Target'));
      final TestGesture gesture = await tester.createGesture(pointer: 28);
      await gesture.down(position, timeStamp: binding.currentSystemFrameTimeStamp);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
      await gesture.up(timeStamp: binding.currentSystemFrameTimeStamp);
      for (var i = 0; i < 60 && tapCount == 0 && dispatcher.events.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }

      expect(tapCount, 1);
      expect(dispatcher.events, isEmpty);
    });

    testWidgets('keeps a device pointer apart from a buffered test up during a route push', (
      WidgetTester tester,
    ) async {
      final dispatcher = _RecordingDispatcher();
      final HitTestDispatcher? previousDispatcher = binding.deviceEventDispatcher;
      final Duration previousOffset = binding.samplingOffset;
      addTearDown(() {
        binding.deviceEventDispatcher = previousDispatcher;
        binding.resamplingEnabled = false;
        binding.samplingOffset = previousOffset;
      });
      binding.deviceEventDispatcher = dispatcher;
      binding.resamplingEnabled = true;
      // A negative offset makes the resampler hold the test events for a while.
      binding.samplingOffset = const Duration(milliseconds: -200);
      await tester.pumpWidget(buildTarget());
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }

      const pointer = 33;
      final Offset position = tester.getCenter(find.text('Target'));
      final TestGesture gesture = await tester.createGesture(pointer: pointer);
      await gesture.down(position, timeStamp: binding.currentSystemFrameTimeStamp);
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      await gesture.up(timeStamp: binding.currentSystemFrameTimeStamp);

      // While the test up is still buffered, a device pointer with the same ID
      // goes down and stays down across a route push.
      binding.handlePointerEvent(PointerDownEvent(pointer: pointer, position: position));
      pushRoute(tester);
      await tester.pump();
      // The first cancel is still queued behind the buffered test up, so the
      // Navigator cancels the pointer again.
      pushRoute(tester);
      await tester.pump();
      binding.handlePointerEvent(PointerUpEvent(pointer: pointer, position: position));
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }

      expect(find.text('Next'), findsOneWidget);
      expect(dispatcher.events.map((PointerEvent e) => (e.runtimeType, e.pointer)), <(Type, int)>[
        (PointerDownEvent, pointer),
        (PointerUpEvent, pointer),
      ]);
    });

    testWidgets('keeps tracking a test pointer that reuses the ID of a buffered up', (
      WidgetTester tester,
    ) async {
      final Duration previousOffset = binding.samplingOffset;
      addTearDown(() {
        binding.resamplingEnabled = false;
        binding.samplingOffset = previousOffset;
      });
      binding.resamplingEnabled = true;
      // A negative offset makes the resampler hold the test events for a while.
      binding.samplingOffset = const Duration(milliseconds: -200);
      await tester.pumpWidget(buildTarget());
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }

      const pointer = 34;
      final Offset position = tester.getCenter(find.text('Target'));
      final TestGesture first = await tester.createGesture(pointer: pointer);
      await first.down(position, timeStamp: binding.currentSystemFrameTimeStamp);
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      final Duration timeStamp = binding.currentSystemFrameTimeStamp;
      await first.up(timeStamp: timeStamp);
      // The up is still buffered when a new gesture reuses the pointer ID.
      final TestGesture second = await tester.createGesture(pointer: pointer);
      await second.down(position, timeStamp: timeStamp);
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      expect(tapCount, 1);

      pushRoute(tester);
      await tester.pump();

      expect(tapCancelCount, 1);
    });

    testWidgets('reset clears tracked test pointers and device hit tests', (
      WidgetTester tester,
    ) async {
      final dispatcher = _RecordingDispatcher();
      final HitTestDispatcher? previousDispatcher = binding.deviceEventDispatcher;
      addTearDown(() => binding.deviceEventDispatcher = previousDispatcher);
      binding.deviceEventDispatcher = dispatcher;
      await tester.pumpWidget(buildTarget());

      final Offset position = tester.getCenter(find.text('Target'));
      await tester.startGesture(position, pointer: 29);
      binding.handlePointerEvent(PointerDownEvent(pointer: 30, position: position));
      // Calling reset directly clears the hit tests of GestureBinding without
      // calling postTest.
      binding.reset();

      binding.handlePointerEvent(PointerUpEvent(pointer: 30, position: position));
      binding.handlePointerEvent(PointerDownEvent(pointer: 29, position: position));
      binding.cancelPointer(29);
      await tester.pump();

      expect(dispatcher.events.map((PointerEvent e) => (e.runtimeType, e.pointer)), <(Type, int)>[
        (PointerDownEvent, 30),
        (PointerDownEvent, 29),
        (PointerCancelEvent, 29),
      ]);
    });

    testWidgets('duplicate and synchronous cancels do not cancel a device pointer', (
      WidgetTester tester,
    ) async {
      final dispatcher = _RecordingDispatcher();
      final HitTestDispatcher? previousDispatcher = binding.deviceEventDispatcher;
      addTearDown(() => binding.deviceEventDispatcher = previousDispatcher);
      binding.deviceEventDispatcher = dispatcher;
      await tester.pumpWidget(buildTarget());

      final Offset position = tester.getCenter(find.text('Target'));
      await tester.startGesture(position, pointer: 31);
      binding.handlePointerEvent(PointerDownEvent(pointer: 31, position: position));
      // Two synchronous cancels queue two cancel events before they are
      // handled.
      binding.cancelPointer(31);
      binding.cancelPointer(31);

      final TestGesture gesture = await tester.startGesture(position, pointer: 32);
      binding.handlePointerEvent(PointerDownEvent(pointer: 32, position: position));
      binding.cancelPointer(32);
      await gesture.cancel();
      await tester.pump();

      expect(dispatcher.events, hasLength(2));
      expect(dispatcher.events.every((PointerEvent e) => e is PointerDownEvent), isTrue);
    });
  });

  testWidgets('resetLayers resets configuration and replaces root layer', (
    WidgetTester tester,
  ) async {
    // Ensure cleanup. This statement is not part of the test.
    addTearDown(binding.resetLayers);

    final ViewConfiguration currentConfig = binding.renderView.configuration;
    await binding.setSurfaceSize(const Size(400, 400));
    binding.renderView.configuration = const ViewConfiguration(devicePixelRatio: 10.0);
    final Layer? currentRootLayer = binding.renderView.debugLayer;

    await binding.resetLayers(); // This statement is the testee.

    // Verify that all properties have been reset
    expect(
      binding.renderView.configuration.logicalConstraints,
      equals(currentConfig.logicalConstraints),
    );
    expect(
      binding.renderView.configuration.physicalConstraints,
      equals(currentConfig.physicalConstraints),
    );
    expect(
      binding.renderView.configuration.devicePixelRatio,
      equals(currentConfig.devicePixelRatio),
    );
    // Verify that root layer has been replaced
    expect(binding.renderView.debugLayer, isNot(same(currentRootLayer)));
  });
}

/// A [HitTestDispatcher] that records the events it receives.
class _RecordingDispatcher implements HitTestDispatcher {
  final List<PointerEvent> events = <PointerEvent>[];

  @override
  void dispatchEvent(PointerEvent event, HitTestResult result) {
    events.add(event);
  }
}

/// A widget that shows the number of times it has been tapped.
class _ShowNumTaps extends StatefulWidget {
  @override
  _ShowNumTapsState createState() => _ShowNumTapsState();
}

class _ShowNumTapsState extends State<_ShowNumTaps> {
  int _counter = 0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        setState(() {
          _counter++;
        });
      },
      child: Directionality(textDirection: TextDirection.ltr, child: Text(_counter.toString())),
    );
  }
}
