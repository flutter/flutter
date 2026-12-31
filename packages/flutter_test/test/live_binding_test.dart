// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

// This file is for testings that require a `LiveTestWidgetsFlutterBinding`
void main() {
  final binding = LiveTestWidgetsFlutterBinding();

  test('showTestPointerCrosshairs defaults to true', () {
    expect(binding.showTestPointerCrosshairs, isTrue);
  });

  testWidgets('showTestPointerCrosshairs hides crosshairs without blocking pointer events', (
    WidgetTester tester,
  ) async {
    addTearDown(() {
      binding.showTestPointerCrosshairs = true;
    });

    var tapCount = 0;
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Center(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              tapCount += 1;
            },
            child: const ColoredBox(
              key: ValueKey<String>('crosshair-target'),
              color: Color(0xFFFFFFFF),
              child: SizedBox(width: 100, height: 100),
            ),
          ),
        ),
      ),
    );

    final Offset position = tester.getCenter(
      find.byKey(const ValueKey<String>('crosshair-target')),
    );

    binding.showTestPointerCrosshairs = false;
    final TestGesture hiddenGesture = await tester.startGesture(position);
    await tester.pump();
    expect(await _colorAtLogicalPosition(binding, position), const Color(0xFFFFFFFF));

    await hiddenGesture.up();
    await tester.pump();
    expect(tapCount, 1);

    binding.showTestPointerCrosshairs = true;
    final TestGesture visibleGesture = await tester.startGesture(position);
    await tester.pump();
    expect(await _colorAtLogicalPosition(binding, position), isNot(const Color(0xFFFFFFFF)));

    binding.showTestPointerCrosshairs = false;
    await tester.pump();
    expect(await _colorAtLogicalPosition(binding, position), const Color(0xFFFFFFFF));

    await visibleGesture.up();
    await tester.pump();
    expect(tapCount, 2);
  });

  testWidgets('onlyPumps keeps the last painted crosshair until the next pump', (
    WidgetTester tester,
  ) async {
    final LiveTestWidgetsFlutterBindingFramePolicy previousPolicy = binding.framePolicy;
    addTearDown(() {
      binding.framePolicy = previousPolicy;
      binding.showTestPointerCrosshairs = true;
    });
    binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps;

    const background = Color(0xFFFFFFFF);
    await tester.pumpWidget(const ColoredBox(color: background));
    final Offset position = tester.getCenter(find.byType(ColoredBox));
    final TestGesture gesture = await tester.startGesture(position);
    await tester.pump();
    final Color crosshair = await _colorAtLogicalPosition(binding, position);
    expect(crosshair, isNot(background));

    binding.showTestPointerCrosshairs = false;
    expect(binding.framePolicy, LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps);
    expect(await _colorAtLogicalPosition(binding, position), crosshair);
    await tester.pump();
    expect(await _colorAtLogicalPosition(binding, position), background);
    await gesture.up();
  });

  testWidgets('held pointers reappear only after moving when crosshairs are re-enabled', (
    WidgetTester tester,
  ) async {
    addTearDown(() {
      binding.showTestPointerCrosshairs = true;
    });
    const background = Color(0xFFFFFFFF);
    await tester.pumpWidget(const ColoredBox(color: background));
    final Offset center = tester.getCenter(find.byType(ColoredBox));
    final Offset left = center - const Offset(100, 0);
    final Offset right = center + const Offset(100, 0);
    final TestGesture first = await tester.startGesture(left);
    final TestGesture second = await tester.startGesture(right);
    await tester.pump();
    expect(await _colorAtLogicalPosition(binding, left), isNot(background));
    expect(await _colorAtLogicalPosition(binding, right), isNot(background));

    // Toggle before the next paint. Neither the old records nor a move while
    // hidden should produce a crosshair when the view repaints.
    binding.showTestPointerCrosshairs = false;
    await first.moveTo(center);
    binding.showTestPointerCrosshairs = true;
    await tester.pump();
    expect(await _colorAtLogicalPosition(binding, left), background);
    expect(await _colorAtLogicalPosition(binding, center), background);
    expect(await _colorAtLogicalPosition(binding, right), background);

    await first.moveTo(left);
    await tester.pump();
    expect(await _colorAtLogicalPosition(binding, left), isNot(background));
    expect(await _colorAtLogicalPosition(binding, right), background);

    binding.showTestPointerCrosshairs = false;
    await first.up();
    await second.up();
    await tester.pump();
  });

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

Future<Color> _colorAtLogicalPosition(
  LiveTestWidgetsFlutterBinding binding,
  Offset position,
) async {
  final RenderView view = binding.renderView;
  final layer = view.debugLayer! as OffsetLayer;
  // The root layer includes the view's scale and translation. Capture just
  // the pixel at the transformed position, including any test viewport offset.
  final Offset pixel = MatrixUtils.transformPoint(view.configuration.toMatrix(), position);
  final bounds = Rect.fromCenter(center: pixel, width: 1, height: 1);
  final ui.Image image = (await binding.runAsync<ui.Image>(() => layer.toImage(bounds)))!;
  try {
    final ByteData data = (await image.toByteData())!;
    return Color.fromARGB(data.getUint8(3), data.getUint8(0), data.getUint8(1), data.getUint8(2));
  } finally {
    image.dispose();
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
