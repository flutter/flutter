// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Regression tests for https://github.com/flutter/flutter/issues/198289:
// a task declined by the scheduling strategy must not make the task queue spin
// on the event loop, and must still run once the strategy allows it.

import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

// Counts how often the scheduling strategy is consulted. If the task queue
// spins (re-evaluating a declined task in a tight loop), the count explodes;
// after [_kSpinLimit] evaluations the strategy gives in, so that a regression
// shows up as a failed expectation rather than as a test that never ends.
const int _kSpinLimit = 1000;

class _CountingStrategy {
  _CountingStrategy([this.decide = defaultSchedulingStrategy]);

  final SchedulingStrategy decide;
  int calls = 0;

  bool call({required int priority, required SchedulerBinding scheduler}) {
    calls += 1;
    if (calls > _kSpinLimit) {
      return true;
    }
    return decide(priority: priority, scheduler: scheduler);
  }
}

// Counts the post-frame callbacks, which cannot be removed once added.
class _TestBinding extends AutomatedTestWidgetsFlutterBinding {
  int postFrameCallbacks = 0;

  @override
  void addPostFrameCallback(FrameCallback callback, {String debugLabel = 'callback'}) {
    postFrameCallbacks += 1;
    super.addPostFrameCallback(callback, debugLabel: debugLabel);
  }
}

void main() {
  final binding = _TestBinding();
  late _CountingStrategy strategy;

  void useStrategy(WidgetTester tester, _CountingStrategy value) {
    strategy = value;
    tester.binding.schedulingStrategy = strategy.call;
    addTearDown(() => tester.binding.schedulingStrategy = defaultSchedulingStrategy);
  }

  testWidgets('A task declined while a frame is pending is retried after that frame', (
    WidgetTester tester,
  ) async {
    useStrategy(tester, _CountingStrategy());
    tester.binding.scheduleFrameCallback((Duration timeStamp) {});
    var ran = false;
    tester.binding.scheduleTask(() => ran = true, Priority.idle);

    await tester.pump(Duration.zero);
    // Declined once (a transient frame callback was pending), then the queue
    // waited for the frame instead of re-arming Timer.run in a loop.
    expect(strategy.calls, 1);
    expect(ran, isFalse);

    await tester.pump(Duration.zero);
    expect(ran, isTrue);
    expect(strategy.calls, 2);
  });

  testWidgets('An idle task is evaluated once per frame while an animation runs', (
    WidgetTester tester,
  ) async {
    useStrategy(tester, _CountingStrategy());
    final ticker = Ticker((Duration elapsed) {});
    addTearDown(ticker.dispose);
    ticker.start();
    var ran = false;
    tester.binding.scheduleTask(() => ran = true, Priority.idle);

    for (var i = 0; i < 10; i += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(ran, isFalse);
    expect(strategy.calls, 10);

    ticker.stop();
    await tester.pump(const Duration(milliseconds: 16));
    expect(ran, isTrue);
  });

  testWidgets('A task with a higher priority scheduled while the queue waits is not delayed', (
    WidgetTester tester,
  ) async {
    useStrategy(tester, _CountingStrategy());
    tester.binding.scheduleFrameCallback((Duration timeStamp) {});
    final order = <String>[];
    tester.binding.scheduleTask(() => order.add('idle'), Priority.idle);
    await tester.idle(); // Fires timers without producing a frame.
    expect(order, isEmpty);

    tester.binding.scheduleTask(() => order.add('animation'), Priority.animation);
    await tester.idle();
    expect(order, <String>['animation']);
    expect(strategy.calls, 3);

    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    expect(order, <String>['animation', 'idle']);
  });

  testWidgets('A strategy that declines while no frame is scheduled is polled with a delay', (
    WidgetTester tester,
  ) async {
    var allowed = false;
    useStrategy(
      tester,
      _CountingStrategy(({required int priority, required SchedulerBinding scheduler}) => allowed),
    );
    var ran = false;
    tester.binding.scheduleTask(() => ran = true, Priority.idle);

    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 100));
    // Consulted at 0, 16 and 48 ms (the delay doubles: 16, 32, 64 ms).
    expect(strategy.calls, 3);
    expect(ran, isFalse);

    // The task still runs once the strategy allows it, even though no frame
    // is ever scheduled.
    allowed = true;
    await tester.pump(const Duration(milliseconds: 100));
    expect(ran, isTrue);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  void pauseApp(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    expect(tester.binding.framesEnabled, isFalse);
  }

  // Schedules [task] in a zone that counts the timers with a non-zero duration
  // created by the task queue (the polling timers), since the default
  // strategy cannot be wrapped to count its calls without becoming a custom
  // strategy.
  //
  // If the task queue spins instead, the zone replaces the strategy after
  // [_kSpinLimit] turns of the event loop with one that runs the task, so that
  // a regression shows up as a failed expectation rather than as a test that
  // never ends.
  int Function() scheduleTaskCountingRetryTimers(WidgetTester tester, VoidCallback task) {
    var retryTimers = 0;
    var eventLoopCallbacks = 0;
    addTearDown(() => tester.binding.schedulingStrategy = defaultSchedulingStrategy);
    runZoned<void>(
      () => tester.binding.scheduleTask(task, Priority.idle),
      zoneSpecification: ZoneSpecification(
        createTimer:
            (Zone self, ZoneDelegate parent, Zone zone, Duration duration, void Function() f) {
              if (duration > Duration.zero) {
                retryTimers += 1;
              } else if (++eventLoopCallbacks > _kSpinLimit) {
                tester.binding.schedulingStrategy = ({
                  required int priority,
                  required SchedulerBinding scheduler,
                }) => true;
              }
              return parent.createTimer(zone, duration, f);
            },
      ),
    );
    return () => retryTimers;
  }

  testWidgets('The default strategy is not polled while frames are enabled but none is scheduled', (
    WidgetTester tester,
  ) async {
    // A frame callback registered without scheduling a frame, as
    // OverlayPortal.overlayChildLayoutBuilder does between frames.
    final int id = tester.binding.scheduleFrameCallback(
      (Duration timeStamp) {},
      scheduleNewFrame: false,
    );
    expect(tester.binding.framesEnabled, isTrue);
    expect(tester.binding.hasScheduledFrame, isFalse);
    var ran = false;
    final int Function() retryTimers = scheduleTaskCountingRetryTimers(tester, () => ran = true);

    await tester.pump(const Duration(seconds: 10));
    expect(ran, isFalse);
    expect(retryTimers(), 0);

    // Cancelling the last frame callback lets the task run without a frame.
    tester.binding.cancelFrameCallbackWithId(id);
    await tester.pump(Duration.zero);
    expect(ran, isTrue);
    expect(retryTimers(), 0);
  });

  testWidgets('A queue waiting for a frame registers a single post-frame callback', (
    WidgetTester tester,
  ) async {
    pauseApp(tester);
    // The frame callback stays registered: no frame comes to clear it.
    tester.binding.scheduleFrameCallback((Duration timeStamp) {});
    final int before = binding.postFrameCallbacks;
    var ran = 0;
    scheduleTaskCountingRetryTimers(tester, () => ran += 1);
    await tester.idle(); // Fires timers without producing a frame.
    for (var i = 1; i < 10; i += 1) {
      tester.binding.scheduleTask(() => ran += 1, Priority.idle);
      await tester.idle();
    }
    expect(ran, 0);
    expect(binding.postFrameCallbacks - before, 1);

    // That single callback still lets the tasks run after the next frame.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    expect(ran, 10);
  });

  testWidgets('A new strategy is consulted as soon as it replaces the one that declined a task', (
    WidgetTester tester,
  ) async {
    pauseApp(tester);
    // The frame callback stays registered: no frame comes to clear it.
    tester.binding.scheduleFrameCallback((Duration timeStamp) {});
    var ran = false;
    scheduleTaskCountingRetryTimers(tester, () => ran = true);
    await tester.pump(const Duration(seconds: 1));
    expect(ran, isFalse);

    useStrategy(
      tester,
      _CountingStrategy(({required int priority, required SchedulerBinding scheduler}) => true),
    );
    await tester.pump(Duration.zero);
    expect(ran, isTrue);
    expect(strategy.calls, 1);
  });

  testWidgets('While frames are disabled, the default strategy is not polled', (
    WidgetTester tester,
  ) async {
    pauseApp(tester);
    // The frame callback stays registered: no frame comes to clear it.
    tester.binding.scheduleFrameCallback((Duration timeStamp) {});
    var ran = false;
    final int Function() retryTimers = scheduleTaskCountingRetryTimers(tester, () => ran = true);

    await tester.pump(const Duration(seconds: 10));
    expect(ran, isFalse);
    expect(retryTimers(), 0);

    // Once frames are enabled again, the task runs after the next frame.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    expect(ran, isTrue);
    expect(retryTimers(), 0);
  });

  testWidgets('While frames are disabled, cancelling the last frame callback lets the task run', (
    WidgetTester tester,
  ) async {
    pauseApp(tester);
    final int id = tester.binding.scheduleFrameCallback((Duration timeStamp) {});
    var ran = false;
    final int Function() retryTimers = scheduleTaskCountingRetryTimers(tester, () => ran = true);
    await tester.pump(const Duration(seconds: 1));
    expect(ran, isFalse);

    tester.binding.cancelFrameCallbackWithId(id);
    await tester.pump(Duration.zero);
    expect(ran, isTrue);
    expect(retryTimers(), 0);
  });

  testWidgets('While frames are disabled, a forced frame lets the task run', (
    WidgetTester tester,
  ) async {
    pauseApp(tester);
    tester.binding.scheduleFrameCallback((Duration timeStamp) {});
    var ran = false;
    final int Function() retryTimers = scheduleTaskCountingRetryTimers(tester, () => ran = true);
    await tester.pump(const Duration(seconds: 1));
    expect(ran, isFalse);

    tester.binding.scheduleForcedFrame();
    await tester.pump(); // The forced frame clears the frame callback.
    await tester.pump(Duration.zero);
    expect(ran, isTrue);
    expect(retryTimers(), 0);
  });

  testWidgets('While frames are disabled, a custom strategy is polled with a capped backoff', (
    WidgetTester tester,
  ) async {
    var allowed = false;
    useStrategy(
      tester,
      _CountingStrategy(({required int priority, required SchedulerBinding scheduler}) => allowed),
    );
    pauseApp(tester);
    var ran = false;
    tester.binding.scheduleTask(() => ran = true, Priority.idle);

    await tester.pump(const Duration(seconds: 1));
    // Consulted at 0, 16, 48, 112, 240 and 496 ms.
    expect(strategy.calls, 6);

    final int before = strategy.calls;
    await tester.pump(const Duration(seconds: 10));
    // The delay is capped at one second: one consultation per second.
    expect(strategy.calls - before, 10);
    expect(ran, isFalse);

    // A new task resets the backoff: it is evaluated at once, then 16 ms later.
    final int beforeNewTask = strategy.calls;
    tester.binding.scheduleTask(() {}, Priority.idle);
    await tester.idle();
    expect(strategy.calls - beforeNewTask, 1);
    await tester.pump(const Duration(milliseconds: 16));
    expect(strategy.calls - beforeNewTask, 2);

    allowed = true;
    await tester.pump(const Duration(milliseconds: 32));
    expect(ran, isTrue);
  });

  testWidgets('A queue waiting for a frame keeps polling if frames are disabled before it comes', (
    WidgetTester tester,
  ) async {
    // A custom strategy that only runs tasks while the app is in the background.
    useStrategy(
      tester,
      _CountingStrategy(
        ({required int priority, required SchedulerBinding scheduler}) =>
            scheduler.lifecycleState == AppLifecycleState.paused,
      ),
    );
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    tester.binding.scheduleFrame();
    var ran = false;
    tester.binding.scheduleTask(() => ran = true, Priority.idle);
    await tester.idle(); // Declined; the queue waits for the scheduled frame.
    expect(strategy.calls, 1);

    // The scheduled frame never comes while the app is in the background.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.binding.delayed(const Duration(seconds: 1));
    expect(ran, isTrue);
    expect(strategy.calls, 2);
  });
}
