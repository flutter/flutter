// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

typedef HandleEventCallback = void Function(PointerEvent event);
typedef HandleHitTestInViewCallback = void Function(
  HitTestResult result,
  Offset position,
  int viewId,
);

class TestGestureFlutterBinding extends BindingBase
    with GestureBinding, SchedulerBinding, ServicesBinding, TestDefaultBinaryMessengerBinding {
  @override
  void initInstances() {
    super.initInstances();
    _instance = this;
  }

  /// The singleton instance of this object.
  ///
  /// Provides access to the features exposed by this class. The binding must
  /// be initialized before using this getter; this is typically done by calling
  /// [TestGestureFlutterBinding.ensureInitialized].
  static TestGestureFlutterBinding get instance => BindingBase.checkInstance(_instance);
  static TestGestureFlutterBinding? _instance;

  /// Returns an instance of the [TestGestureFlutterBinding], creating and
  /// initializing it if necessary.
  static TestGestureFlutterBinding ensureInitialized() {
    if (_instance == null) {
      TestGestureFlutterBinding();
    }
    return _instance!;
  }

  HandleEventCallback? onHandlePointerEvent;

  @override
  void handlePointerEvent(PointerEvent event) {
    onHandlePointerEvent?.call(event);
    super.handlePointerEvent(event);
  }

  HandleEventCallback? onHandleEvent;

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    super.handleEvent(event, entry);
    onHandleEvent?.call(event);
  }

  HandleHitTestInViewCallback? onHitTestInView;

  @override
  void hitTestInView(HitTestResult result, Offset position, int viewId) {
    if (onHitTestInView != null) {
      onHitTestInView!(result, position, viewId);
      return;
    }
    super.hitTestInView(result, position, viewId);
  }

  PointerRouter? testPointerRouter;

  @override
  PointerRouter get pointerRouter => testPointerRouter ?? super.pointerRouter;
}

class _ThrowingPointerRouter extends PointerRouter {
  @override
  void route(PointerEvent event) {
    throw StateError('pointer router error');
  }
}

class _ThrowingHitTestTarget implements HitTestTarget {
  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    throw StateError('target handleEvent error');
  }
}

class _RecordingHitTestTarget implements HitTestTarget {
  final List<PointerEvent> events = <PointerEvent>[];

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    events.add(event);
  }
}

class _DummyHitTestTarget implements HitTestTarget {
  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    // Nothing to do.
  }
}

class _DummyNativeHitTestTarget implements NativeHitTestTarget, HitTestTarget {
  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    // Nothing to do.
  }
}

class _FakeFlutterView extends Fake implements FlutterView {
  @override
  final int viewId = 0;
}

void main() {
  final TestGestureFlutterBinding binding = TestGestureFlutterBinding.ensureInitialized();

  binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform_views, (
    MethodCall methodCall,
  ) async {
    return null;
  });

  tearDown(() {
    binding.onHitTestInView = null;
    binding.testPointerRouter = null;
  });

  test('Platform view hit test should not accept gesture if no hit', () {
    // not found
    TestGestureFlutterBinding.instance.onHitTestInView = (
      HitTestResult result,
      Offset position,
      int viewId,
    ) {};

    final request = ui.HitTestRequest(view: _FakeFlutterView(), offset: const Offset(1, 1));
    final ui.HitTestResponse response =
        GestureBinding.instance.platformDispatcher.onHitTest?.call(request) ??
        ui.HitTestResponse.empty;
    expect(response.hasPlatformView, isFalse);
  });

  test('Platform view hit test should not accept gesture if no platform view', () {
    TestGestureFlutterBinding.instance.onHitTestInView =
        (HitTestResult result, Offset position, int viewId) {
          result.add(HitTestEntry(_DummyHitTestTarget()));
        };

    final request = ui.HitTestRequest(view: _FakeFlutterView(), offset: const Offset(1, 1));
    final ui.HitTestResponse response =
        GestureBinding.instance.platformDispatcher.onHitTest?.call(request) ??
        ui.HitTestResponse.empty;
    expect(response.hasPlatformView, isFalse);
  });

  test('Platform view hit test should accept gesture if a platform view is not the first hit in hitTest result path', () {
    TestGestureFlutterBinding.instance.onHitTestInView =
        (HitTestResult result, Offset position, int viewId) {
          result.add(HitTestEntry(_DummyHitTestTarget()));
          result.add(HitTestEntry(_DummyNativeHitTestTarget()));
        };

    final request = ui.HitTestRequest(view: _FakeFlutterView(), offset: const Offset(1, 1));

    final ui.HitTestResponse response =
        GestureBinding.instance.platformDispatcher.onHitTest?.call(request) ??
        ui.HitTestResponse.empty;

    expect(response.hasPlatformView, isTrue);
  });

  test('Platform view hit test should accept gesture if a platform view is the first hit in hitTest result path', () {
    TestGestureFlutterBinding.instance.onHitTestInView =
        (HitTestResult result, Offset position, int viewId) {
          result.add(HitTestEntry(_DummyNativeHitTestTarget()));
          result.add(HitTestEntry(_DummyHitTestTarget()));
        };

    final request = ui.HitTestRequest(view: _FakeFlutterView(), offset: const Offset(1, 1));

    final ui.HitTestResponse response =
        GestureBinding.instance.platformDispatcher.onHitTest?.call(request) ??
        ui.HitTestResponse.empty;

    expect(response.hasPlatformView, isTrue);
  });

  test('Pointer tap events', () {
    const packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(change: ui.PointerChange.down),
        ui.PointerData(change: ui.PointerChange.up),
      ],
    );

    final events = <PointerEvent>[];
    TestGestureFlutterBinding.instance.onHandleEvent = events.add;

    GestureBinding.instance.platformDispatcher.onPointerDataPacket?.call(packet);
    expect(events.length, 2);
    expect(events[0], isA<PointerDownEvent>());
    expect(events[1], isA<PointerUpEvent>());
  });

  test('Pointer move events', () {
    const packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(change: ui.PointerChange.down),
        ui.PointerData(change: ui.PointerChange.move),
        ui.PointerData(change: ui.PointerChange.up),
      ],
    );

    final events = <PointerEvent>[];
    binding.onHandleEvent = events.add;

    GestureBinding.instance.platformDispatcher.onPointerDataPacket?.call(packet);
    expect(events.length, 3);
    expect(events[0], isA<PointerDownEvent>());
    expect(events[1], isA<PointerMoveEvent>());
    expect(events[2], isA<PointerUpEvent>());
  });

  test('Pointer hover events', () {
    const packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(change: ui.PointerChange.add),
        ui.PointerData(change: ui.PointerChange.hover),
        ui.PointerData(change: ui.PointerChange.hover),
        ui.PointerData(change: ui.PointerChange.remove),
        ui.PointerData(change: ui.PointerChange.add),
        ui.PointerData(change: ui.PointerChange.hover),
      ],
    );

    final pointerRouterEvents = <PointerEvent>[];
    GestureBinding.instance.pointerRouter.addGlobalRoute(pointerRouterEvents.add);

    final events = <PointerEvent>[];
    binding.onHandleEvent = events.add;

    GestureBinding.instance.platformDispatcher.onPointerDataPacket?.call(packet);
    expect(events.length, 3);
    expect(events[0], isA<PointerHoverEvent>());
    expect(events[1], isA<PointerHoverEvent>());
    expect(events[2], isA<PointerHoverEvent>());
    expect(
      pointerRouterEvents.length,
      6,
      reason: 'pointerRouterEvents contains: $pointerRouterEvents',
    );
    expect(pointerRouterEvents[0], isA<PointerAddedEvent>());
    expect(pointerRouterEvents[1], isA<PointerHoverEvent>());
    expect(pointerRouterEvents[2], isA<PointerHoverEvent>());
    expect(pointerRouterEvents[3], isA<PointerRemovedEvent>());
    expect(pointerRouterEvents[4], isA<PointerAddedEvent>());
    expect(pointerRouterEvents[5], isA<PointerHoverEvent>());
  });

  test('Pointer cancel events', () {
    const packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(change: ui.PointerChange.down),
        ui.PointerData(),
      ],
    );

    final events = <PointerEvent>[];
    binding.onHandleEvent = events.add;

    GestureBinding.instance.platformDispatcher.onPointerDataPacket?.call(packet);
    expect(events.length, 2);
    expect(events[0], isA<PointerDownEvent>());
    expect(events[1], isA<PointerCancelEvent>());
  });

  test('Can cancel pointers', () {
    const packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(change: ui.PointerChange.down),
        ui.PointerData(change: ui.PointerChange.up),
      ],
    );

    final events = <PointerEvent>[];
    binding.onHandleEvent = (PointerEvent event) {
      events.add(event);
      if (event is PointerDownEvent) {
        binding.cancelPointer(event.pointer);
      }
    };

    GestureBinding.instance.platformDispatcher.onPointerDataPacket?.call(packet);
    expect(events.length, 2);
    expect(events[0], isA<PointerDownEvent>());
    expect(events[1], isA<PointerCancelEvent>());
  });

  const devicePixelRatio = 2.5;

  test('Can expand add and hover pointers', () {
    const packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(change: ui.PointerChange.add, device: 24),
        ui.PointerData(change: ui.PointerChange.hover, device: 24),
        ui.PointerData(change: ui.PointerChange.remove, device: 24),
        ui.PointerData(change: ui.PointerChange.add, device: 24),
        ui.PointerData(change: ui.PointerChange.hover, device: 24),
      ],
    );

    final List<PointerEvent> events = PointerEventConverter.expand(
      packet.data,
      (int viewId) => devicePixelRatio,
    ).toList();

    expect(events.length, 5);
    expect(events[0], isA<PointerAddedEvent>());
    expect(events[1], isA<PointerHoverEvent>());
    expect(events[2], isA<PointerRemovedEvent>());
    expect(events[3], isA<PointerAddedEvent>());
    expect(events[4], isA<PointerHoverEvent>());
  });

  test('Can handle malformed scrolling event.', () {
    var packet = const ui.PointerDataPacket(
      data: <ui.PointerData>[ui.PointerData(change: ui.PointerChange.add, device: 24)],
    );
    List<PointerEvent> events = PointerEventConverter.expand(
      packet.data,
      (int viewId) => devicePixelRatio,
    ).toList();

    expect(events.length, 1);
    expect(events[0], isA<PointerAddedEvent>());

    // Send packet contains malformed scroll events.
    packet = const ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(
          signalKind: ui.PointerSignalKind.scroll,
          device: 24,
          scrollDeltaX: double.infinity,
          scrollDeltaY: 10,
        ),
        ui.PointerData(
          signalKind: ui.PointerSignalKind.scroll,
          device: 24,
          scrollDeltaX: double.nan,
          scrollDeltaY: 10,
        ),
        ui.PointerData(
          signalKind: ui.PointerSignalKind.scroll,
          device: 24,
          scrollDeltaX: double.negativeInfinity,
          scrollDeltaY: 10,
        ),
        ui.PointerData(
          signalKind: ui.PointerSignalKind.scroll,
          device: 24,
          scrollDeltaY: double.infinity,
          scrollDeltaX: 10,
        ),
        ui.PointerData(
          signalKind: ui.PointerSignalKind.scroll,
          device: 24,
          scrollDeltaY: double.nan,
          scrollDeltaX: 10,
        ),
        ui.PointerData(
          signalKind: ui.PointerSignalKind.scroll,
          device: 24,
          scrollDeltaY: double.negativeInfinity,
          scrollDeltaX: 10,
        ),
      ],
    );
    events = PointerEventConverter.expand(packet.data, (int viewId) => devicePixelRatio).toList();
    expect(events.length, 0);

    // Send packet with a valid scroll event.
    packet = const ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(
          signalKind: ui.PointerSignalKind.scroll,
          device: 24,
          scrollDeltaX: 10,
          scrollDeltaY: 10,
        ),
      ],
    );
    // Make sure PointerEventConverter can expand when device pixel ratio is valid.
    events = PointerEventConverter.expand(packet.data, (int viewId) => devicePixelRatio).toList();
    expect(events.length, 1);
    expect(events[0], isA<PointerScrollEvent>());

    // Make sure PointerEventConverter returns none when device pixel ratio is invalid.
    events = PointerEventConverter.expand(packet.data, (int viewId) => 0).toList();
    expect(events.length, 0);
  });

  test('Can expand pointer scroll events', () {
    const packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(change: ui.PointerChange.add),
        ui.PointerData(change: ui.PointerChange.hover, signalKind: ui.PointerSignalKind.scroll),
      ],
    );

    final List<PointerEvent> events = PointerEventConverter.expand(
      packet.data,
      (int viewId) => devicePixelRatio,
    ).toList();

    expect(events.length, 2);
    expect(events[0], isA<PointerAddedEvent>());
    expect(events[1], isA<PointerScrollEvent>());
  });

  test('Should synthesize kPrimaryButton for touch when no button is set', () {
    final Offset location = const Offset(10.0, 10.0) * devicePixelRatio;
    final packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(
          change: ui.PointerChange.add,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.hover,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.down,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.move,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(change: ui.PointerChange.up, physicalX: location.dx, physicalY: location.dy),
      ],
    );

    final List<PointerEvent> events = PointerEventConverter.expand(
      packet.data,
      (int viewId) => devicePixelRatio,
    ).toList();

    expect(events.length, 5);
    expect(events[0], isA<PointerAddedEvent>());
    expect(events[0].buttons, equals(0));
    expect(events[1], isA<PointerHoverEvent>());
    expect(events[1].buttons, equals(0));
    expect(events[2], isA<PointerDownEvent>());
    expect(events[2].buttons, equals(kPrimaryButton));
    expect(events[3], isA<PointerMoveEvent>());
    expect(events[3].buttons, equals(kPrimaryButton));
    expect(events[4], isA<PointerUpEvent>());
    expect(events[4].buttons, equals(0));
  });

  test('Should not synthesize kPrimaryButton for touch when a button is set', () {
    final Offset location = const Offset(10.0, 10.0) * devicePixelRatio;
    final packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(
          change: ui.PointerChange.add,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.hover,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.down,
          buttons: kSecondaryButton,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.move,
          buttons: kSecondaryButton,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(change: ui.PointerChange.up, physicalX: location.dx, physicalY: location.dy),
      ],
    );

    final List<PointerEvent> events = PointerEventConverter.expand(
      packet.data,
      (int viewId) => devicePixelRatio,
    ).toList();

    expect(events.length, 5);
    expect(events[0], isA<PointerAddedEvent>());
    expect(events[0].buttons, equals(0));
    expect(events[1], isA<PointerHoverEvent>());
    expect(events[1].buttons, equals(0));
    expect(events[2], isA<PointerDownEvent>());
    expect(events[2].buttons, equals(kSecondaryButton));
    expect(events[3], isA<PointerMoveEvent>());
    expect(events[3].buttons, equals(kSecondaryButton));
    expect(events[4], isA<PointerUpEvent>());
    expect(events[4].buttons, equals(0));
  });

  test('Should synthesize kPrimaryButton for stylus when no button is set', () {
    final Offset location = const Offset(10.0, 10.0) * devicePixelRatio;
    for (final kind in <PointerDeviceKind>[
      PointerDeviceKind.stylus,
      PointerDeviceKind.invertedStylus,
    ]) {
      final packet = ui.PointerDataPacket(
        data: <ui.PointerData>[
          ui.PointerData(
            change: ui.PointerChange.add,
            kind: kind,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
          ui.PointerData(
            change: ui.PointerChange.hover,
            kind: kind,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
          ui.PointerData(
            change: ui.PointerChange.down,
            kind: kind,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
          ui.PointerData(
            change: ui.PointerChange.move,
            buttons: kSecondaryStylusButton,
            kind: kind,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
          ui.PointerData(
            change: ui.PointerChange.up,
            kind: kind,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
        ],
      );

      final List<PointerEvent> events = PointerEventConverter.expand(
        packet.data,
        (int viewId) => devicePixelRatio,
      ).toList();

      expect(events.length, 5);
      expect(events[0], isA<PointerAddedEvent>());
      expect(events[0].buttons, equals(0));
      expect(events[1], isA<PointerHoverEvent>());
      expect(events[1].buttons, equals(0));
      expect(events[2], isA<PointerDownEvent>());
      expect(events[2].buttons, equals(kPrimaryButton));
      expect(events[3], isA<PointerMoveEvent>());
      expect(events[3].buttons, equals(kSecondaryStylusButton));
      expect(events[4], isA<PointerUpEvent>());
      expect(events[4].buttons, equals(0));
    }
  });

  test('Should synthesize kPrimaryButton for unknown devices when no button is set', () {
    final Offset location = const Offset(10.0, 10.0) * devicePixelRatio;
    const PointerDeviceKind kind = PointerDeviceKind.unknown;
    final packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(
          change: ui.PointerChange.add,
          kind: kind,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.hover,
          kind: kind,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.down,
          kind: kind,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.move,
          buttons: kSecondaryButton,
          kind: kind,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
        ui.PointerData(
          change: ui.PointerChange.up,
          kind: kind,
          physicalX: location.dx,
          physicalY: location.dy,
        ),
      ],
    );

    final List<PointerEvent> events = PointerEventConverter.expand(
      packet.data,
      (int viewId) => devicePixelRatio,
    ).toList();

    expect(events.length, 5);
    expect(events[0], isA<PointerAddedEvent>());
    expect(events[0].buttons, equals(0));
    expect(events[1], isA<PointerHoverEvent>());
    expect(events[1].buttons, equals(0));
    expect(events[2], isA<PointerDownEvent>());
    expect(events[2].buttons, equals(kPrimaryButton));
    expect(events[3], isA<PointerMoveEvent>());
    expect(events[3].buttons, equals(kSecondaryButton));
    expect(events[4], isA<PointerUpEvent>());
    expect(events[4].buttons, equals(0));
  });

  test('Should not synthesize kPrimaryButton for mouse', () {
    final Offset location = const Offset(10.0, 10.0) * devicePixelRatio;
    for (final kind in <PointerDeviceKind>[PointerDeviceKind.mouse]) {
      final packet = ui.PointerDataPacket(
        data: <ui.PointerData>[
          ui.PointerData(
            change: ui.PointerChange.add,
            kind: kind,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
          ui.PointerData(
            change: ui.PointerChange.hover,
            kind: kind,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
          ui.PointerData(
            change: ui.PointerChange.down,
            kind: kind,
            buttons: kMiddleMouseButton,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
          ui.PointerData(
            change: ui.PointerChange.move,
            kind: kind,
            buttons: kMiddleMouseButton | kSecondaryMouseButton,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
          ui.PointerData(
            change: ui.PointerChange.up,
            kind: kind,
            physicalX: location.dx,
            physicalY: location.dy,
          ),
        ],
      );

      final List<PointerEvent> events = PointerEventConverter.expand(
        packet.data,
        (int viewId) => devicePixelRatio,
      ).toList();

      expect(events.length, 5);
      expect(events[0], isA<PointerAddedEvent>());
      expect(events[0].buttons, equals(0));
      expect(events[1], isA<PointerHoverEvent>());
      expect(events[1].buttons, equals(0));
      expect(events[2], isA<PointerDownEvent>());
      expect(events[2].buttons, equals(kMiddleMouseButton));
      expect(events[3], isA<PointerMoveEvent>());
      expect(events[3].buttons, equals(kMiddleMouseButton | kSecondaryMouseButton));
      expect(events[4], isA<PointerUpEvent>());
      expect(events[4].buttons, equals(0));
    }
  });

  test('Pointer pan/zoom events', () {
    const packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(change: ui.PointerChange.panZoomStart),
        ui.PointerData(change: ui.PointerChange.panZoomUpdate),
        ui.PointerData(change: ui.PointerChange.panZoomEnd),
      ],
    );

    final events = <PointerEvent>[];
    binding.onHandleEvent = events.add;

    binding.platformDispatcher.onPointerDataPacket?.call(packet);
    expect(events.length, 3);
    expect(events[0], isA<PointerPanZoomStartEvent>());
    expect(events[1], isA<PointerPanZoomUpdateEvent>());
    expect(events[2], isA<PointerPanZoomEndEvent>());
  });

  test('Error handling', () {
    const packet = ui.PointerDataPacket(
      data: <ui.PointerData>[
        ui.PointerData(change: ui.PointerChange.down),
        ui.PointerData(change: ui.PointerChange.up),
      ],
    );

    final events = <String>[];
    binding.onHandlePointerEvent = (PointerEvent event) {
      throw Exception('zipzapzooey $event');
    };
    FlutterError.onError = (FlutterErrorDetails details) {
      events.add(details.toString());
    };
    try {
      GestureBinding.instance.platformDispatcher.onPointerDataPacket?.call(packet);
      expect(events.length, 1);
      expect(
        events[0],
        contains('while handling a pointer data\npacket'),
      ); // The default stringifying behavior uses 65 character wrapWidth.
      expect(events[0], contains('zipzapzooey'));
      expect(events[0], contains('PointerDownEvent'));
      expect(
        events[0],
        isNot(contains('PointerUpEvent')),
      ); // Failure happens on the first message, remaining messages aren't processed.
    } finally {
      binding.onHandlePointerEvent = null;
      FlutterError.onError = FlutterError.presentError;
    }
  });

  test('PointerEventConverter processes view IDs', () {
    const startID = 987654;
    const data = <ui.PointerData>[
      ui.PointerData(
        viewId: startID + 0,
        change: ui.PointerChange.cancel, // ignore: avoid_redundant_argument_values
      ),
      ui.PointerData(viewId: startID + 1, change: ui.PointerChange.add),
      ui.PointerData(viewId: startID + 2, change: ui.PointerChange.remove),
      ui.PointerData(viewId: startID + 3, change: ui.PointerChange.hover),
      ui.PointerData(viewId: startID + 4, change: ui.PointerChange.down),
      ui.PointerData(viewId: startID + 5, change: ui.PointerChange.move),
      ui.PointerData(viewId: startID + 6, change: ui.PointerChange.up),
      ui.PointerData(viewId: startID + 7, change: ui.PointerChange.panZoomStart),
      ui.PointerData(viewId: startID + 8, change: ui.PointerChange.panZoomUpdate),
      ui.PointerData(viewId: startID + 9, change: ui.PointerChange.panZoomEnd),
    ];

    final viewIds = <int>[];
    double devicePixelRatioGetter(int viewId) {
      viewIds.add(viewId);
      return viewId / 10.0;
    }

    final List<PointerEvent> events = PointerEventConverter.expand(
      data,
      devicePixelRatioGetter,
    ).toList();

    final expectedViewIds = List<int>.generate(10, (int index) => startID + index);
    expect(viewIds, expectedViewIds);
    expect(events, hasLength(10));
    expect(events.map((PointerEvent event) => event.viewId), expectedViewIds);
  });

  test(
    'dispatchEvent reports FlutterErrorDetailsForPointerEventDispatcher for hit-tested events',
    () {
      final reported = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? oldOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() {
        FlutterError.onError = oldOnError;
      });

      final throwingTarget = _ThrowingHitTestTarget();
      final HitTestEntry throwingEntry = HitTestEntry(throwingTarget);
      final recordingTarget = _RecordingHitTestTarget();
      final hitTestResult = HitTestResult()
        ..add(throwingEntry)
        ..add(HitTestEntry(recordingTarget));
      const event = PointerMoveEvent(position: Offset(10, 20));

      binding.dispatchEvent(event, hitTestResult);

      expect(recordingTarget.events, hasLength(1));
      expect(recordingTarget.events.single.original, same(event));
      expect(reported, hasLength(1));
      final FlutterErrorDetails details = reported.single;
      expect(details, isA<FlutterErrorDetailsForPointerEventDispatcher>());
      final dispatchDetails = details as FlutterErrorDetailsForPointerEventDispatcher;
      expect(dispatchDetails.exception, isA<StateError>());
      expect(dispatchDetails.library, 'gesture library');
      expect(dispatchDetails.context?.toDescription(), 'while dispatching a pointer event');
      expect(dispatchDetails.event, same(event));
      expect(dispatchDetails.hitTestEntry, same(throwingEntry));

      final List<DiagnosticsNode> info = dispatchDetails.informationCollector!().toList();
      expect(info, hasLength(2));
      expect(info[0].name, 'Event');
      expect(info[0].value, same(event));
      expect(info[1].name, 'Target');
      expect(info[1].value, same(throwingTarget));
    },
  );

  test(
    'dispatchEvent reports FlutterErrorDetailsForPointerEventDispatcher for non-hit-tested events',
    () {
      final reported = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? oldOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() {
        FlutterError.onError = oldOnError;
      });

      binding.testPointerRouter = _ThrowingPointerRouter();
      const event = PointerAddedEvent(position: Offset(5, 6));

      binding.dispatchEvent(event, null);

      expect(reported, hasLength(1));
      final FlutterErrorDetails details = reported.single;
      expect(details, isA<FlutterErrorDetailsForPointerEventDispatcher>());
      final dispatchDetails = details as FlutterErrorDetailsForPointerEventDispatcher;
      expect(dispatchDetails.exception, isA<StateError>());
      expect(dispatchDetails.library, 'gesture library');
      expect(
        dispatchDetails.context?.toDescription(),
        'while dispatching a non-hit-tested pointer event',
      );
      expect(dispatchDetails.event, same(event));
      expect(dispatchDetails.hitTestEntry, isNull);

      final List<DiagnosticsNode> info = dispatchDetails.informationCollector!().toList();
      expect(info, hasLength(1));
      expect(info[0].name, 'Event');
      expect(info[0].value, same(event));
    },
  );
}
