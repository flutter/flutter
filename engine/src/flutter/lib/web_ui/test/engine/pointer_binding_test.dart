// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:meta/meta.dart';
import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import 'keyboard_converter_test.dart';

const int _kNoButtonChange = -1;

List<ui.PointerData> _allPointerData(List<ui.PointerDataPacket> packets) {
  return packets.expand((ui.PointerDataPacket packet) => packet.data).toList();
}

/// Whether this browser exposes the `Touch` and `TouchEvent` constructors that
/// [_createTouchEvent] needs.
///
/// Desktop Safari and Firefox only define them on devices with a touchscreen,
/// so the touch tests below cannot build their input there.
bool get _canConstructTouchEvents =>
    domWindow.hasProperty('Touch'.toJS).toDart && domWindow.hasProperty('TouchEvent'.toJS).toDart;

/// Builds a `touchend` or `touchcancel` reporting that the touches in [lifted]
/// left the surface, while those in [remaining] are still on it.
///
/// A touch identifier is the same value as its pointer event's `pointerId`, so
/// both lists hold device ids. The touch points carry no meaningful coordinates,
/// because the engine only reads their identifiers.
DomTouchEvent _createTouchEvent(
  String type,
  List<int> lifted, {
  List<int> remaining = const <int>[],
}) {
  JSAny touch(int device) => DomTouch(
    JSObject()
      ..setProperty('identifier'.toJS, device.toJS)
      ..setProperty('target'.toJS, rootElement as JSAny)
      ..setProperty('clientX'.toJS, 0.toJS)
      ..setProperty('clientY'.toJS, 0.toJS),
  );
  return DomTouchEvent(
    type,
    JSObject()
      ..setProperty('bubbles'.toJS, true.toJS)
      ..setProperty('cancelable'.toJS, true.toJS)
      ..setProperty('touches'.toJS, <JSAny>[for (final int d in remaining) touch(d)].toJS)
      ..setProperty('changedTouches'.toJS, <JSAny>[for (final int d in lifted) touch(d)].toJS),
  );
}

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

late EngineFlutterView view;
DomElement get rootElement => view.dom.rootElement;

void testMain() {
  final DomElement hostElement = createDomHTMLDivElement();

  setUpAll(() {
    domDocument.body!.append(hostElement);
    // Remove <body> margins to avoid messing up with all the test coordinates.
    domDocument.body!.style.margin = '0';
  });
  tearDownAll(() {
    hostElement.remove();
  });

  late List<ui.KeyData> keyDataList;
  late KeyboardConverter keyboardConverter;
  late PointerBinding instance;
  late double dpi;

  KeyboardConverter createKeyboardConverter(List<ui.KeyData> keyDataList) {
    return KeyboardConverter((ui.KeyData key) {
      keyDataList.add(key);
      return true;
    }, ui_web.OperatingSystem.linux);
  }

  setUp(() {
    keyDataList = <ui.KeyData>[];
    keyboardConverter = createKeyboardConverter(keyDataList);

    view = EngineFlutterView(EnginePlatformDispatcher.instance, hostElement);
    instance = view.pointerBinding;
    instance.debugOverrideKeyboardConverter(keyboardConverter);

    ui.PlatformDispatcher.instance.onPointerDataPacket = null;
    dpi = EngineFlutterDisplay.instance.devicePixelRatio;
    debugSetIframeEmbeddingForTests(false);
    debugSetFullPageAppForTests(null);
  });

  tearDown(() {
    keyboardConverter.dispose();
    view.dispose();
    PointerBinding.debugResetGlobalState();
  });

  test('ios workaround', () {
    debugEmulateIosSafari = true;
    addTearDown(() {
      debugEmulateIosSafari = false;
    });

    final mockSafariWorkaround = MockSafariPointerEventWorkaround();
    final instance = PointerBinding(view, safariWorkaround: mockSafariWorkaround);
    expect(mockSafariWorkaround.workAroundInvoked, isIosSafari);
    instance.dispose();
  }, skip: !isSafari);

  test('_PointerEventContext generates expected events', () {
    DomPointerEvent expectCorrectType(DomEvent e) {
      expect(e.isA<DomPointerEvent>(), isTrue);
      return e as DomPointerEvent;
    }

    List<DomPointerEvent> expectCorrectTypes(List<DomEvent> events) {
      return events.map(expectCorrectType).toList();
    }

    final context = _PointerEventContext();
    DomPointerEvent event;
    List<DomPointerEvent> events;

    event = expectCorrectType(context.primaryDown(clientX: 100, clientY: 101));
    expect(event.type, equals('pointerdown'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(0));
    expect(event.buttons, equals(1));
    expect(event.client.x, equals(100));
    expect(event.client.y, equals(101));

    event = expectCorrectType(context.mouseDown(clientX: 110, clientY: 111, button: 2, buttons: 2));
    expect(event.type, equals('pointerdown'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(2));
    expect(event.buttons, equals(2));
    expect(event.client.x, equals(110));
    expect(event.client.y, equals(111));

    events = expectCorrectTypes(
      context.multiTouchDown(const <_TouchDetails>[
        _TouchDetails(pointer: 100, clientX: 120, clientY: 121),
        _TouchDetails(pointer: 101, clientX: 122, clientY: 123),
      ]),
    );
    expect(events.length, equals(2));
    expect(events[0].type, equals('pointerdown'));
    expect(events[0].pointerId, equals(100));
    expect(events[0].button, equals(0));
    expect(events[0].buttons, equals(1));
    expect(events[0].client.x, equals(120));
    expect(events[0].client.y, equals(121));
    expect(events[1].type, equals('pointerdown'));
    expect(events[1].pointerId, equals(101));
    expect(events[1].button, equals(0));
    expect(events[1].buttons, equals(1));
    expect(events[1].client.x, equals(122));
    expect(events[1].client.y, equals(123));

    event = expectCorrectType(context.primaryMove(clientX: 200, clientY: 201));
    expect(event.type, equals('pointermove'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(-1));
    expect(event.buttons, equals(1));
    expect(event.client.x, equals(200));
    expect(event.client.y, equals(201));

    event = expectCorrectType(
      context.mouseMove(clientX: 210, clientY: 211, button: _kNoButtonChange, buttons: 6),
    );
    expect(event.type, equals('pointermove'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(-1));
    expect(event.buttons, equals(6));
    expect(event.client.x, equals(210));
    expect(event.client.y, equals(211));

    event = expectCorrectType(context.mouseMove(clientX: 212, clientY: 213, button: 2, buttons: 6));
    expect(event.type, equals('pointermove'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(2));
    expect(event.buttons, equals(6));
    expect(event.client.x, equals(212));
    expect(event.client.y, equals(213));

    event = expectCorrectType(context.mouseMove(clientX: 214, clientY: 215, button: 2, buttons: 1));
    expect(event.type, equals('pointermove'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(2));
    expect(event.buttons, equals(1));
    expect(event.client.x, equals(214));
    expect(event.client.y, equals(215));

    events = expectCorrectTypes(
      context.multiTouchMove(const <_TouchDetails>[
        _TouchDetails(pointer: 102, clientX: 220, clientY: 221),
        _TouchDetails(pointer: 103, clientX: 222, clientY: 223),
      ]),
    );
    expect(events.length, equals(2));
    expect(events[0].type, equals('pointermove'));
    expect(events[0].pointerId, equals(102));
    expect(events[0].button, equals(-1));
    expect(events[0].buttons, equals(1));
    expect(events[0].client.x, equals(220));
    expect(events[0].client.y, equals(221));
    expect(events[1].type, equals('pointermove'));
    expect(events[1].pointerId, equals(103));
    expect(events[1].button, equals(-1));
    expect(events[1].buttons, equals(1));
    expect(events[1].client.x, equals(222));
    expect(events[1].client.y, equals(223));

    event = expectCorrectType(context.mouseLeave(clientX: 1000, clientY: 2000, buttons: 6));
    expect(event.type, equals('pointerleave'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(0));
    expect(event.buttons, equals(6));
    expect(event.client.x, equals(1000));
    expect(event.client.y, equals(2000));

    event = expectCorrectType(context.primaryUp(clientX: 300, clientY: 301));
    expect(event.type, equals('pointerup'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(0));
    expect(event.buttons, equals(0));
    expect(event.client.x, equals(300));
    expect(event.client.y, equals(301));

    event = expectCorrectType(context.mouseUp(clientX: 310, clientY: 311, button: 2));
    expect(event.type, equals('pointerup'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(2));
    expect(event.buttons, equals(0));
    expect(event.client.x, equals(310));
    expect(event.client.y, equals(311));

    events = expectCorrectTypes(
      context.multiTouchUp(const <_TouchDetails>[
        _TouchDetails(pointer: 104, clientX: 320, clientY: 321),
        _TouchDetails(pointer: 105, clientX: 322, clientY: 323),
      ]),
    );
    expect(events.length, equals(2));
    expect(events[0].type, equals('pointerup'));
    expect(events[0].pointerId, equals(104));
    expect(events[0].button, equals(0));
    expect(events[0].buttons, equals(0));
    expect(events[0].client.x, equals(320));
    expect(events[0].client.y, equals(321));
    expect(events[1].type, equals('pointerup'));
    expect(events[1].pointerId, equals(105));
    expect(events[1].button, equals(0));
    expect(events[1].buttons, equals(0));
    expect(events[1].client.x, equals(322));
    expect(events[1].client.y, equals(323));

    event = expectCorrectType(context.hover(clientX: 400, clientY: 401));
    expect(event.type, equals('pointermove'));
    expect(event.pointerId, equals(1));
    expect(event.button, equals(-1));
    expect(event.buttons, equals(0));
    expect(event.client.x, equals(400));
    expect(event.client.y, equals(401));

    events = expectCorrectTypes(
      context.multiTouchCancel(const <_TouchDetails>[
        _TouchDetails(pointer: 106, clientX: 500, clientY: 501),
        _TouchDetails(pointer: 107, clientX: 502, clientY: 503),
      ]),
    );
    expect(events.length, equals(2));
    expect(events[0].type, equals('pointercancel'));
    expect(events[0].pointerId, equals(106));
    expect(events[0].button, equals(0));
    expect(events[0].buttons, equals(0));
    expect(events[0].client.x, equals(0));
    expect(events[0].client.y, equals(0));
    expect(events[1].type, equals('pointercancel'));
    expect(events[1].pointerId, equals(107));
    expect(events[1].button, equals(0));
    expect(events[1].buttons, equals(0));
    expect(events[1].client.x, equals(0));
    expect(events[1].client.y, equals(0));

    context.pressAllModifiers();
    event = expectCorrectType(context.primaryDown(clientX: 100, clientY: 101));
    expect(event.getModifierState('Alt'), true);
    expect(event.getModifierState('Control'), true);
    expect(event.getModifierState('Meta'), true);
    expect(event.getModifierState('Shift'), true);
    context.unpressAllModifiers();
    event = expectCorrectType(context.primaryDown(clientX: 100, clientY: 101));
    expect(event.getModifierState('Alt'), false);
    expect(event.getModifierState('Control'), false);
    expect(event.getModifierState('Meta'), false);
    expect(event.getModifierState('Shift'), false);
  });

  // The reason we listen for pointer events in the bubble phase instead of the
  // capture phase is to allow platform views and native text fields to receive
  // the event first. This way, they can potentially handle the event and stop
  // its propagation to prevent Flutter from receiving and handling it.
  test('event listeners are attached to the bubble phase', () {
    final _BasicEventContext context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    final DomElement child = createDomHTMLDivElement();
    rootElement.append(child);

    final DomEventListener stopPropagationListener = createDomEventListener((DomEvent event) {
      event.stopPropagation();
    });

    // The event reaches `PointerBinding` as expected.
    child.dispatchEvent(context.primaryDown());
    expect(packets, isNotEmpty);
    packets.clear();

    // The child stops propagation so the event doesn't reach `PointerBinding`.
    final DomEvent event = context.primaryDown();
    child.addEventListener(event.type, stopPropagationListener);
    child.dispatchEvent(event);
    expect(packets, isEmpty);
    packets.clear();

    child.remove();
  });

  test('allows default on touchstart events', () async {
    final DomEvent event = createDomEvent('Event', 'touchstart');

    rootElement.dispatchEvent(event);

    expect(
      event.defaultPrevented,
      isFalse,
      reason: 'touchstart events should NOT be prevented. That breaks semantic taps!',
    );
  });

  test('can receive pointer events on the app root', () {
    final _BasicEventContext context = _PointerEventContext();
    ui.PointerDataPacket? receivedPacket;
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      receivedPacket = packet;
    };

    rootElement.dispatchEvent(context.primaryDown());

    expect(receivedPacket, isNotNull);
    expect(receivedPacket!.data[0].buttons, equals(1));
  });

  test('does create an add event if got a pointerdown', () {
    final _BasicEventContext context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(context.primaryDown());

    expect(packets, hasLength(1));
    expect(packets.single.data, hasLength(2));

    expect(packets.single.data[0].change, equals(ui.PointerChange.add));
    expect(packets.single.data[1].change, equals(ui.PointerChange.down));
  });

  test('synthesize modifier keys left down event if left or right are not pressed', () {
    final _BasicEventContext context = _PointerEventContext();

    // Should synthesize a modifier left key down event when DOM event indicates
    // that the modifier key is pressed and known pressing state doesn't contain
    // the modifier left key nor the modifier right key.
    void shouldSynthesizeLeftDownIfNotPressed(String key) {
      final int physicalLeft = kWebToPhysicalKey['${key}Left']!;
      final int physicalRight = kWebToPhysicalKey['${key}Right']!;
      final int logicalLeft = kWebLogicalLocationMap[key]![kLocationLeft]!;

      expect(keyboardConverter.keyIsPressed(physicalLeft), false);
      expect(keyboardConverter.keyIsPressed(physicalRight), false);
      rootElement.dispatchEvent(context.primaryDown());
      expect(keyDataList.length, 1);
      expectKeyData(
        keyDataList.last,
        type: ui.KeyEventType.down,
        deviceType: ui.KeyEventDeviceType.keyboard,
        physical: physicalLeft,
        logical: logicalLeft,
        character: null,
        synthesized: true,
      );
      keyDataList.clear();
      keyboardConverter.clearPressedKeys();
    }

    context.altPressed = true;
    shouldSynthesizeLeftDownIfNotPressed('Alt');
    context.unpressAllModifiers();
    context.ctrlPressed = true;
    shouldSynthesizeLeftDownIfNotPressed('Control');
    context.unpressAllModifiers();
    context.metaPressed = true;
    shouldSynthesizeLeftDownIfNotPressed('Meta');
    context.unpressAllModifiers();
    context.shiftPressed = true;
    shouldSynthesizeLeftDownIfNotPressed('Shift');
    context.unpressAllModifiers();
  });

  test('should not synthesize modifier keys down event if left or right are pressed', () {
    final _BasicEventContext context = _PointerEventContext();

    // Should not synthesize a modifier down event when DOM event indicates
    // that the modifier key is pressed and known pressing state contains
    // the modifier left key.
    void shouldNotSynthesizeDownIfLeftPressed(String key, int modifiers) {
      final int physicalLeft = kWebToPhysicalKey['${key}Left']!;
      final int physicalRight = kWebToPhysicalKey['${key}Right']!;

      keyboardConverter.handleEvent(keyDownEvent('${key}Left', key, modifiers, kLocationLeft));
      expect(keyboardConverter.keyIsPressed(physicalLeft), true);
      expect(keyboardConverter.keyIsPressed(physicalRight), false);
      keyDataList.clear(); // Remove key data generated by handleEvent

      rootElement.dispatchEvent(context.primaryDown());
      expect(keyDataList.length, 0);
      keyboardConverter.clearPressedKeys();
    }

    // Should not synthesize a modifier down event when DOM event indicates
    // that the modifier key is pressed and known pressing state contains
    // the modifier right key.
    void shouldNotSynthesizeDownIfRightPressed(String key, int modifiers) {
      final int physicalLeft = kWebToPhysicalKey['${key}Left']!;
      final int physicalRight = kWebToPhysicalKey['${key}Right']!;

      keyboardConverter.handleEvent(keyDownEvent('${key}Right', key, modifiers, kLocationRight));
      expect(keyboardConverter.keyIsPressed(physicalLeft), false);
      expect(keyboardConverter.keyIsPressed(physicalRight), true);
      keyDataList.clear(); // Remove key data generated by handleEvent

      rootElement.dispatchEvent(context.primaryDown());
      expect(keyDataList.length, 0);
      keyboardConverter.clearPressedKeys();
    }

    context.altPressed = true;
    shouldNotSynthesizeDownIfLeftPressed('Alt', kAlt);
    shouldNotSynthesizeDownIfRightPressed('Alt', kAlt);
    context.unpressAllModifiers();
    context.ctrlPressed = true;
    shouldNotSynthesizeDownIfLeftPressed('Control', kCtrl);
    shouldNotSynthesizeDownIfRightPressed('Control', kCtrl);
    context.unpressAllModifiers();
    context.metaPressed = true;
    shouldNotSynthesizeDownIfLeftPressed('Meta', kMeta);
    shouldNotSynthesizeDownIfRightPressed('Meta', kMeta);
    context.unpressAllModifiers();
    context.shiftPressed = true;
    shouldNotSynthesizeDownIfLeftPressed('Shift', kShift);
    shouldNotSynthesizeDownIfRightPressed('Shift', kShift);
    context.unpressAllModifiers();
  });

  test('synthesize modifier keys up event if left or right are pressed', () {
    final _BasicEventContext context = _PointerEventContext();

    // Should synthesize a modifier left key up event when DOM event indicates
    // that the modifier key is not pressed and known pressing state contains
    // the modifier left key.
    void shouldSynthesizeLeftUpIfLeftPressed(String key, int modifiers) {
      final int physicalLeft = kWebToPhysicalKey['${key}Left']!;
      final int physicalRight = kWebToPhysicalKey['${key}Right']!;
      final int logicalLeft = kWebLogicalLocationMap[key]![kLocationLeft]!;

      keyboardConverter.handleEvent(keyDownEvent('${key}Left', key, modifiers, kLocationLeft));
      expect(keyboardConverter.keyIsPressed(physicalLeft), true);
      expect(keyboardConverter.keyIsPressed(physicalRight), false);
      keyDataList.clear(); // Remove key data generated by handleEvent

      rootElement.dispatchEvent(context.primaryDown());
      expect(keyDataList.length, 1);
      expectKeyData(
        keyDataList.last,
        type: ui.KeyEventType.up,
        deviceType: ui.KeyEventDeviceType.keyboard,
        physical: physicalLeft,
        logical: logicalLeft,
        character: null,
        synthesized: true,
      );
      expect(keyboardConverter.keyIsPressed(physicalLeft), false);
      keyboardConverter.clearPressedKeys();
    }

    // Should synthesize a modifier right key up event when DOM event indicates
    // that the modifier key is not pressed and known pressing state contains
    // the modifier right key.
    void shouldSynthesizeRightUpIfRightPressed(String key, int modifiers) {
      final int physicalLeft = kWebToPhysicalKey['${key}Left']!;
      final int physicalRight = kWebToPhysicalKey['${key}Right']!;
      final int logicalRight = kWebLogicalLocationMap[key]![kLocationRight]!;

      keyboardConverter.handleEvent(keyDownEvent('${key}Right', key, modifiers, kLocationRight));
      expect(keyboardConverter.keyIsPressed(physicalLeft), false);
      expect(keyboardConverter.keyIsPressed(physicalRight), true);
      keyDataList.clear(); // Remove key data generated by handleEvent

      rootElement.dispatchEvent(context.primaryDown());
      expect(keyDataList.length, 1);
      expectKeyData(
        keyDataList.last,
        type: ui.KeyEventType.up,
        deviceType: ui.KeyEventDeviceType.keyboard,
        physical: physicalRight,
        logical: logicalRight,
        character: null,
        synthesized: true,
      );
      expect(keyboardConverter.keyIsPressed(physicalRight), false);
      keyboardConverter.clearPressedKeys();
    }

    context.altPressed = false;
    shouldSynthesizeLeftUpIfLeftPressed('Alt', kAlt);
    shouldSynthesizeRightUpIfRightPressed('Alt', kAlt);
    context.ctrlPressed = false;
    shouldSynthesizeLeftUpIfLeftPressed('Control', kCtrl);
    shouldSynthesizeRightUpIfRightPressed('Control', kCtrl);
    context.metaPressed = false;
    shouldSynthesizeLeftUpIfLeftPressed('Meta', kMeta);
    shouldSynthesizeRightUpIfRightPressed('Meta', kMeta);
    context.shiftPressed = false;
    shouldSynthesizeLeftUpIfLeftPressed('Shift', kShift);
    shouldSynthesizeRightUpIfRightPressed('Shift', kShift);
  });

  test('should not synthesize modifier keys up event if left or right are not pressed', () {
    final _BasicEventContext context = _PointerEventContext();

    // Should not synthesize a modifier up event when DOM event indicates
    // that the modifier key is not pressed and known pressing state does
    // not contain the modifier left key nor the modifier right key.
    void shouldNotSynthesizeUpIfNotPressed(String key) {
      final int physicalLeft = kWebToPhysicalKey['${key}Left']!;
      final int physicalRight = kWebToPhysicalKey['${key}Right']!;

      expect(keyboardConverter.keyIsPressed(physicalLeft), false);
      expect(keyboardConverter.keyIsPressed(physicalRight), false);
      keyDataList.clear(); // Remove key data generated by handleEvent

      rootElement.dispatchEvent(context.primaryDown());
      expect(keyDataList.length, 0);
      keyboardConverter.clearPressedKeys();
    }

    context.altPressed = false;
    shouldNotSynthesizeUpIfNotPressed('Alt');
    context.ctrlPressed = false;
    shouldNotSynthesizeUpIfNotPressed('Control');
    context.metaPressed = false;
    shouldNotSynthesizeUpIfNotPressed('Meta');
    context.shiftPressed = false;
    shouldNotSynthesizeUpIfNotPressed('Shift');
  });

  test('should synthesize modifier keys up event for AltGraph', () {
    final _BasicEventContext context = _PointerEventContext();

    final int physicalAltRight = kWebToPhysicalKey['AltRight']!;
    final int logicalAltGraph = kWebLogicalLocationMap['AltGraph']![0]!;

    // Simulate pressing `AltGr` key.
    keyboardConverter.handleEvent(keyDownEvent('AltRight', 'AltGraph'));
    expect(keyboardConverter.keyIsPressed(physicalAltRight), true);
    keyDataList.clear(); // Remove key data generated by handleEvent.

    rootElement.dispatchEvent(context.primaryDown());
    expect(keyDataList.length, 1);
    expectKeyData(
      keyDataList.last,
      type: ui.KeyEventType.up,
      deviceType: ui.KeyEventDeviceType.keyboard,
      physical: physicalAltRight,
      logical: logicalAltGraph,
      character: null,
      synthesized: true,
    );
    expect(keyboardConverter.keyIsPressed(physicalAltRight), false);
    keyDataList.clear();
  });

  test(
    'correctly detects events on the semantics placeholder',
    () {
      final _ButtonedEventMixin context = _PointerEventContext();
      final packets = <ui.PointerDataPacket>[];
      ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
        packets.add(packet);
      };

      final DomElement semanticsPlaceholder = createDomElement('flt-semantics-placeholder');
      rootElement.append(semanticsPlaceholder);

      // Press on the semantics placeholder.
      semanticsPlaceholder.dispatchEvent(context.primaryDown(clientX: 10.0, clientY: 10.0));
      expect(packets, hasLength(1));
      expect(packets[0].data, hasLength(2));
      expect(packets[0].data[0].change, equals(ui.PointerChange.add));
      expect(packets[0].data[1].change, equals(ui.PointerChange.down));
      expect(packets[0].data[1].physicalX, equals(10.0 * dpi));
      expect(packets[0].data[1].physicalY, equals(10.0 * dpi));
      packets.clear();

      // Drag on the semantics placeholder.
      semanticsPlaceholder.dispatchEvent(context.primaryMove(clientX: 12.0, clientY: 10.0));
      expect(packets, hasLength(1));
      expect(packets[0].data, hasLength(1));
      expect(packets[0].data[0].change, equals(ui.PointerChange.move));
      expect(packets[0].data[0].physicalX, equals(12.0 * dpi));
      expect(packets[0].data[0].physicalY, equals(10.0 * dpi));
      packets.clear();

      // Keep dragging.
      semanticsPlaceholder.dispatchEvent(context.primaryMove(clientX: 15.0, clientY: 10.0));
      expect(packets[0].data, hasLength(1));
      expect(packets[0].data[0].change, equals(ui.PointerChange.move));
      expect(packets[0].data[0].physicalX, equals(15.0 * dpi));
      expect(packets[0].data[0].physicalY, equals(10.0 * dpi));
      packets.clear();

      // Release the pointer on the semantics placeholder.
      rootElement.dispatchEvent(context.primaryUp(clientX: 100.0, clientY: 200.0));
      expect(packets, hasLength(1));
      expect(packets[0].data, hasLength(2));
      expect(packets[0].data[0].change, equals(ui.PointerChange.move));
      expect(packets[0].data[0].physicalX, equals(100.0 * dpi));
      expect(packets[0].data[0].physicalY, equals(200.0 * dpi));
      expect(packets[0].data[1].change, equals(ui.PointerChange.up));
      expect(packets[0].data[1].physicalX, equals(100.0 * dpi));
      expect(packets[0].data[1].physicalY, equals(200.0 * dpi));
      packets.clear();

      semanticsPlaceholder.remove();
    },
    skip: isFirefox, // https://bugzilla.mozilla.org/show_bug.cgi?id=1804190
  );

  // BUTTONED ADAPTERS

  test('creates an add event if the first pointer activity is a hover', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(context.hover());

    expect(packets, hasLength(1));
    expect(packets.single.data, hasLength(2));

    expect(packets.single.data[0].change, equals(ui.PointerChange.add));
    expect(packets.single.data[0].synthesized, isTrue);
    expect(packets.single.data[1].change, equals(ui.PointerChange.hover));
  });

  test('sends a pointermove event instead of the second pointerdown in a row', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(context.primaryDown(clientX: 10.0, clientY: 10.0));
    expect(packets, hasLength(1));
    // An add will be synthesized.
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    packets.clear();

    rootElement.dispatchEvent(context.primaryDown(clientX: 20.0, clientY: 20.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].buttons, equals(1));
    packets.clear();
  });

  test('wheel event - preventDefault called', () {
    // Synthesize a 'wheel' event.
    final DomEvent event = _PointerEventContext().wheel(
      buttons: 0,
      clientX: 10,
      clientY: 10,
      deltaX: 10,
      deltaY: 0,
    );
    rootElement.dispatchEvent(event);
    // Check that the engine called `preventDefault` on the event.
    expect(event.defaultPrevented, isTrue);
  });

  test('wheel event - framework can stop preventDefault (allowPlatformDefault)', () {
    // The framework calls `data.respond(allowPlatformDefault: true)`
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packet.data
          .where((ui.PointerData datum) => datum.signalKind == ui.PointerSignalKind.scroll)
          .forEach((ui.PointerData datum) {
            datum.respond(allowPlatformDefault: true);
          });
    };

    // Synthesize a 'wheel' event.
    final DomEvent event = _PointerEventContext().wheel(
      buttons: 0,
      clientX: 10,
      clientY: 10,
      deltaX: 10,
      deltaY: 0,
    );
    rootElement.dispatchEvent(event);

    // Check that the engine did NOT call `preventDefault` on the event.
    expect(event.defaultPrevented, isFalse);
  });

  test('wheel event - once allowPlatformDefault is set to true, it cannot be rolled back', () {
    // The framework calls `data.respond(allowPlatformDefault: true)`
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packet.data
          .where((ui.PointerData datum) => datum.signalKind == ui.PointerSignalKind.scroll)
          .forEach((ui.PointerData datum) {
            datum.respond(allowPlatformDefault: false);
            datum.respond(allowPlatformDefault: true);
            datum.respond(allowPlatformDefault: false);
          });
    };

    // Synthesize a 'wheel' event.
    final DomEvent event = _PointerEventContext().wheel(
      buttons: 0,
      clientX: 10,
      clientY: 10,
      deltaX: 10,
      deltaY: 0,
    );
    rootElement.dispatchEvent(event);

    // Check that the engine did NOT call `preventDefault` on the event.
    expect(event.defaultPrevented, isFalse);
  });

  test('wheel event - switches semantics to pointer event mode', () async {
    EngineSemantics.instance.debugResetGestureMode();
    expect(EngineSemantics.instance.gestureMode, GestureMode.browserGestures);
    // Synthesize a 'wheel' event.
    final DomEvent event = _PointerEventContext().wheel(
      buttons: 0,
      clientX: 10,
      clientY: 10,
      deltaX: 10,
      deltaY: 0,
    );
    rootElement.dispatchEvent(event);
    expect(EngineSemantics.instance.gestureMode, GestureMode.pointerEvents);
  });

  test('wheel event in full-page iframe calls preventDefault when handled', () {
    addTearDown(() {
      debugResetIframeDetectionCache();
      debugResetFullPageAppCache();
      ui.PlatformDispatcher.instance.onPointerDataPacket = null;
    });
    debugSetIframeEmbeddingForTests(true);
    debugSetFullPageAppForTests(true);

    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      for (final ui.PointerData datum in packet.data) {
        if (datum.signalKind == ui.PointerSignalKind.scroll) {
          datum.respond(allowPlatformDefault: false);
        }
      }
    };

    final DomEvent event = _PointerEventContext().wheel(
      buttons: 0,
      clientX: 10,
      clientY: 10,
      deltaX: 5,
      deltaY: 15,
    );
    rootElement.dispatchEvent(event);

    expect(event.defaultPrevented, isTrue);
  });

  test('wheel event in full-page iframe allows browser scroll when platform default allowed', () {
    // When Flutter scrollables are at boundary (allowPlatformDefault: true),
    // we skip preventDefault() to let the browser handle scroll bubbling
    // to the parent window naturally.
    addTearDown(() {
      debugResetIframeDetectionCache();
      debugResetFullPageAppCache();
      ui.PlatformDispatcher.instance.onPointerDataPacket = null;
    });
    debugSetIframeEmbeddingForTests(true);
    debugSetFullPageAppForTests(true);

    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      for (final ui.PointerData datum in packet.data) {
        if (datum.signalKind == ui.PointerSignalKind.scroll) {
          datum.respond(allowPlatformDefault: true);
        }
      }
    };

    final DomEvent event = _PointerEventContext().wheel(
      buttons: 0,
      clientX: 20,
      clientY: 30,
      deltaX: 7,
      deltaY: 21,
    );
    rootElement.dispatchEvent(event);

    expect(event.defaultPrevented, isFalse);
  });

  test('wheel event in custom-element iframe uses original behavior when handled', () {
    // Custom element apps in iframes should NOT use the special iframe handling.
    // They should use original behavior: only preventDefault when handled.
    addTearDown(() {
      debugResetIframeDetectionCache();
      debugResetFullPageAppCache();
      ui.PlatformDispatcher.instance.onPointerDataPacket = null;
    });
    debugSetIframeEmbeddingForTests(true);
    debugSetFullPageAppForTests(false); // Custom element, not full-page

    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      for (final ui.PointerData datum in packet.data) {
        if (datum.signalKind == ui.PointerSignalKind.scroll) {
          datum.respond(allowPlatformDefault: false);
        }
      }
    };

    final DomEvent event = _PointerEventContext().wheel(
      buttons: 0,
      clientX: 10,
      clientY: 10,
      deltaX: 5,
      deltaY: 15,
    );
    rootElement.dispatchEvent(event);

    // Original behavior: preventDefault called because allowPlatformDefault=false
    expect(event.defaultPrevented, isTrue);
  });

  test(
    'wheel event in custom-element iframe allows browser scroll when platform default allowed',
    () {
      // Custom element apps in iframes should let browser handle natural scroll flow.
      // When allowPlatformDefault=true, the browser should scroll the iframe content.
      addTearDown(() {
        debugResetIframeDetectionCache();
        debugResetFullPageAppCache();
        ui.PlatformDispatcher.instance.onPointerDataPacket = null;
      });
      debugSetIframeEmbeddingForTests(true);
      debugSetFullPageAppForTests(false); // Custom element, not full-page

      ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
        for (final ui.PointerData datum in packet.data) {
          if (datum.signalKind == ui.PointerSignalKind.scroll) {
            datum.respond(allowPlatformDefault: true);
          }
        }
      };

      final DomEvent event = _PointerEventContext().wheel(
        buttons: 0,
        clientX: 20,
        clientY: 30,
        deltaX: 7,
        deltaY: 21,
      );
      rootElement.dispatchEvent(event);

      // Original behavior: don't preventDefault when allowPlatformDefault=true
      expect(event.defaultPrevented, isFalse);
    },
  );

  test('does synthesize add or hover or move for scroll', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(
      context.wheel(buttons: 0, clientX: 10, clientY: 10, deltaX: 10, deltaY: 10),
    );

    rootElement.dispatchEvent(
      context.wheel(buttons: 0, clientX: 20, clientY: 50, deltaX: 10, deltaY: 10),
    );

    rootElement.dispatchEvent(
      context.mouseDown(button: 0, buttons: 1, clientX: 20.0, clientY: 50.0),
    );

    rootElement.dispatchEvent(
      context.wheel(buttons: 1, clientX: 30, clientY: 60, deltaX: 10, deltaY: 10),
    );

    expect(packets, hasLength(4));

    // An add will be synthesized.
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].pointerIdentifier, equals(0));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0.0));
    expect(packets[0].data[0].physicalDeltaY, equals(0.0));

    expect(packets[0].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[1].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[0].data[1].pointerIdentifier, equals(0));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].physicalX, equals(10.0 * dpi));
    expect(packets[0].data[1].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[1].physicalDeltaX, equals(0.0));
    expect(packets[0].data[1].physicalDeltaY, equals(0.0));

    // A hover will be synthesized.
    expect(packets[1].data, hasLength(2));
    expect(packets[1].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[1].data[0].pointerIdentifier, equals(0));
    expect(packets[1].data[0].synthesized, isTrue);
    expect(packets[1].data[0].physicalX, equals(20.0 * dpi));
    expect(packets[1].data[0].physicalY, equals(50.0 * dpi));
    expect(packets[1].data[0].physicalDeltaX, equals(10.0 * dpi));
    expect(packets[1].data[0].physicalDeltaY, equals(40.0 * dpi));

    expect(packets[1].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[1].data[1].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[1].data[1].pointerIdentifier, equals(0));
    expect(packets[1].data[1].synthesized, isFalse);
    expect(packets[1].data[1].physicalX, equals(20.0 * dpi));
    expect(packets[1].data[1].physicalY, equals(50.0 * dpi));
    expect(packets[1].data[1].physicalDeltaX, equals(0.0));
    expect(packets[1].data[1].physicalDeltaY, equals(0.0));

    // No synthetic pointer data for down event.
    expect(packets[2].data, hasLength(1));
    expect(packets[2].data[0].change, equals(ui.PointerChange.down));
    expect(packets[2].data[0].signalKind, equals(ui.PointerSignalKind.none));
    expect(packets[2].data[0].pointerIdentifier, equals(1));
    expect(packets[2].data[0].synthesized, isFalse);
    expect(packets[2].data[0].physicalX, equals(20.0 * dpi));
    expect(packets[2].data[0].physicalY, equals(50.0 * dpi));
    expect(packets[2].data[0].physicalDeltaX, equals(0.0));
    expect(packets[2].data[0].physicalDeltaY, equals(0.0));

    // A move will be synthesized instead of hover because the button is currently down.
    expect(packets[3].data, hasLength(2));
    expect(packets[3].data[0].change, equals(ui.PointerChange.move));
    expect(packets[3].data[0].pointerIdentifier, equals(1));
    expect(packets[3].data[0].synthesized, isTrue);
    expect(packets[3].data[0].physicalX, equals(30.0 * dpi));
    expect(packets[3].data[0].physicalY, equals(60.0 * dpi));
    expect(packets[3].data[0].physicalDeltaX, equals(10.0 * dpi));
    expect(packets[3].data[0].physicalDeltaY, equals(10.0 * dpi));

    expect(packets[3].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[3].data[1].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[3].data[1].pointerIdentifier, equals(1));
    expect(packets[3].data[1].synthesized, isFalse);
    expect(packets[3].data[1].physicalX, equals(30.0 * dpi));
    expect(packets[3].data[1].physicalY, equals(60.0 * dpi));
    expect(packets[3].data[1].physicalDeltaX, equals(0.0));
    expect(packets[3].data[1].physicalDeltaY, equals(0.0));
  });

  test('converts scroll delta to physical pixels (macOs)', () {
    final _ButtonedEventMixin context = _PointerEventContext();

    const dpi = 2.5;
    ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.macOs;
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(dpi);

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(
      context.wheel(buttons: 0, clientX: 10, clientY: 10, deltaX: 10, deltaY: 10),
    );

    expect(packets, hasLength(1));

    // An add will be synthesized.
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    // Scroll deltas should be multiplied by `dpi`.
    expect(packets[0].data[0].scrollDeltaX, equals(10.0 * dpi));
    expect(packets[0].data[0].scrollDeltaY, equals(10.0 * dpi));

    expect(packets[0].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[1].signalKind, equals(ui.PointerSignalKind.scroll));
    // Scroll deltas should be multiplied by `dpi`.
    expect(packets[0].data[0].scrollDeltaX, equals(10.0 * dpi));
    expect(packets[0].data[0].scrollDeltaY, equals(10.0 * dpi));

    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1.0);
    ui_web.browser.debugBrowserEngineOverride = null;
  });

  test('does set pointer device kind based on delta precision and wheelDelta', () {
    if (isFirefox) {
      // Firefox does not support trackpad events, as they cannot be
      // disambiguated from smoothed mouse wheel events.
      return;
    }
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(
      context.wheel(
        buttons: 0,
        clientX: 10,
        clientY: 10,
        deltaX: 119,
        deltaY: 119,
        wheelDeltaX: -357,
        wheelDeltaY: -357,
        timeStamp: 0,
      ),
    );

    rootElement.dispatchEvent(
      context.wheel(
        buttons: 0,
        clientX: 10,
        clientY: 10,
        deltaX: 120,
        deltaY: 120,
        wheelDeltaX: -360,
        wheelDeltaY: -360,
        timeStamp: 10,
      ),
    );

    rootElement.dispatchEvent(
      context.wheel(
        buttons: 0,
        clientX: 10,
        clientY: 10,
        deltaX: 120,
        deltaY: 120,
        wheelDeltaX: -360,
        wheelDeltaY: -360,
        timeStamp: 20,
      ),
    );

    rootElement.dispatchEvent(
      context.wheel(
        buttons: 0,
        clientX: 10,
        clientY: 10,
        deltaX: 119,
        deltaY: 119,
        wheelDeltaX: -357,
        wheelDeltaY: -357,
        timeStamp: 1000,
      ),
    );

    rootElement.dispatchEvent(
      context.wheel(
        buttons: 0,
        clientX: 10,
        clientY: 10,
        deltaX: -120,
        deltaY: -120,
        wheelDeltaX: 360,
        wheelDeltaY: 360,
        timeStamp: 1010,
      ),
    );

    rootElement.dispatchEvent(
      context.wheel(
        buttons: 0,
        clientX: 10,
        clientY: 10,
        deltaX: 0,
        deltaY: -120,
        wheelDeltaX: 0,
        wheelDeltaY: 360,
        timeStamp: 2000,
      ),
    );

    rootElement.dispatchEvent(
      context.wheel(
        buttons: 0,
        clientX: 10,
        clientY: 10,
        deltaX: 0,
        deltaY: 40,
        wheelDeltaX: 0,
        wheelDeltaY: -360,
        timeStamp: 3000,
      ),
    );

    expect(packets, hasLength(7));

    // An add will be synthesized.
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].pointerIdentifier, equals(0));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0.0));
    expect(packets[0].data[0].physicalDeltaY, equals(0.0));
    // Because the delta is not in increments of 120 and has matching wheelDelta,
    // it will be a trackpad event.
    expect(packets[0].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[1].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[0].data[1].kind, equals(ui.PointerDeviceKind.trackpad));
    expect(packets[0].data[1].device, equals(-2));
    expect(packets[0].data[1].pointerIdentifier, equals(0));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].physicalX, equals(10.0 * dpi));
    expect(packets[0].data[1].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[1].physicalDeltaX, equals(0.0));
    expect(packets[0].data[1].physicalDeltaY, equals(0.0));
    expect(packets[0].data[1].scrollDeltaX, equals(119.0));
    expect(packets[0].data[1].scrollDeltaY, equals(119.0));

    // Because the delta is in increments of 120, but is similar to the
    // previous event, it will be a trackpad event.
    expect(packets[1].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[1].data[0].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[1].data[0].kind, equals(ui.PointerDeviceKind.trackpad));
    expect(packets[1].data[0].device, equals(-2));
    expect(packets[1].data[0].pointerIdentifier, equals(0));
    expect(packets[1].data[0].synthesized, isFalse);
    expect(packets[1].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[1].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[1].data[0].physicalDeltaX, equals(0.0));
    expect(packets[1].data[0].physicalDeltaY, equals(0.0));
    expect(packets[1].data[0].scrollDeltaX, equals(120.0));
    expect(packets[1].data[0].scrollDeltaY, equals(120.0));

    // Because the delta is in increments of 120, but is again similar to the
    // previous event, it will be a trackpad event.
    expect(packets[2].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[2].data[0].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[2].data[0].kind, equals(ui.PointerDeviceKind.trackpad));
    expect(packets[2].data[0].device, equals(-2));
    expect(packets[2].data[0].pointerIdentifier, equals(0));
    expect(packets[2].data[0].synthesized, isFalse);
    expect(packets[2].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[2].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[2].data[0].physicalDeltaX, equals(0.0));
    expect(packets[2].data[0].physicalDeltaY, equals(0.0));
    expect(packets[2].data[0].scrollDeltaX, equals(120.0));
    expect(packets[2].data[0].scrollDeltaY, equals(120.0));

    // Because the delta is not in increments of 120 and has matching wheelDelta,
    // it will be a trackpad event.
    expect(packets[3].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[3].data[0].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[3].data[0].kind, equals(ui.PointerDeviceKind.trackpad));
    expect(packets[3].data[0].device, equals(-2));
    expect(packets[3].data[0].pointerIdentifier, equals(0));
    expect(packets[3].data[0].synthesized, isFalse);
    expect(packets[3].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[3].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[3].data[0].physicalDeltaX, equals(0.0));
    expect(packets[3].data[0].physicalDeltaY, equals(0.0));
    expect(packets[3].data[0].scrollDeltaX, equals(119.0));
    expect(packets[3].data[0].scrollDeltaY, equals(119.0));

    // Because the delta is in increments of 120, and is not similar to the
    // previous event, but occurred soon after the previous event, it will be
    // a trackpad event.
    expect(packets[4].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[4].data[0].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[4].data[0].kind, equals(ui.PointerDeviceKind.trackpad));
    expect(packets[4].data[0].device, equals(-2));
    expect(packets[4].data[0].pointerIdentifier, equals(0));
    expect(packets[4].data[0].synthesized, isFalse);
    expect(packets[4].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[4].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[4].data[0].physicalDeltaX, equals(0.0));
    expect(packets[4].data[0].physicalDeltaY, equals(0.0));
    expect(packets[4].data[0].scrollDeltaX, equals(-120.0));
    expect(packets[4].data[0].scrollDeltaY, equals(-120.0));

    // An add will be synthesized.
    expect(packets[5].data, hasLength(2));
    expect(packets[5].data[0].change, equals(ui.PointerChange.add));
    expect(packets[5].data[0].signalKind, equals(ui.PointerSignalKind.none));
    expect(packets[5].data[0].kind, equals(ui.PointerDeviceKind.mouse));
    expect(packets[5].data[0].device, equals(-1));
    expect(packets[5].data[0].pointerIdentifier, equals(0));
    expect(packets[5].data[0].synthesized, isTrue);
    expect(packets[5].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[5].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[5].data[0].physicalDeltaX, equals(0.0));
    expect(packets[5].data[0].physicalDeltaY, equals(0.0));
    expect(packets[5].data[0].scrollDeltaX, equals(0.0));
    expect(packets[5].data[0].scrollDeltaY, equals(-120.0));
    // Because the delta is in increments of 120, and is not similar to
    // the previous event, and occurred long after the previous event, it will
    // be a mouse event.
    expect(packets[5].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[5].data[1].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[5].data[1].kind, equals(ui.PointerDeviceKind.mouse));
    expect(packets[5].data[1].device, equals(-1));
    expect(packets[5].data[1].pointerIdentifier, equals(0));
    expect(packets[5].data[1].synthesized, isFalse);
    expect(packets[5].data[1].physicalX, equals(10.0 * dpi));
    expect(packets[5].data[1].physicalY, equals(10.0 * dpi));
    expect(packets[5].data[1].physicalDeltaX, equals(0.0));
    expect(packets[5].data[1].physicalDeltaY, equals(0.0));
    expect(packets[5].data[1].scrollDeltaX, equals(0.0));
    expect(packets[5].data[1].scrollDeltaY, equals(-120.0));

    // Because the delta is not in increments of 120 and has non-matching
    // wheelDelta, it will be a mouse event.
    expect(packets[6].data, hasLength(1));
    expect(packets[6].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[6].data[0].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[6].data[0].kind, equals(ui.PointerDeviceKind.mouse));
    expect(packets[6].data[0].device, equals(-1));
    expect(packets[6].data[0].pointerIdentifier, equals(0));
    expect(packets[6].data[0].synthesized, isFalse);
    expect(packets[6].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[6].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[6].data[0].physicalDeltaX, equals(0.0));
    expect(packets[6].data[0].physicalDeltaY, equals(0.0));
    expect(packets[6].data[0].scrollDeltaX, equals(0.0));
    expect(packets[6].data[0].scrollDeltaY, equals(40.0));
  });

  test('does choose scroll vs scale based on ctrlKey', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.macOs;

    rootElement.dispatchEvent(
      context.wheel(buttons: 0, clientX: 10, clientY: 10, deltaX: 0, deltaY: 120),
    );

    rootElement.dispatchEvent(
      context.wheel(buttons: 0, clientX: 10, clientY: 10, deltaX: 0, deltaY: 100, ctrlKey: true),
    );

    keyboardConverter.handleEvent(keyDownEvent('ControlLeft', 'Control', kCtrl));

    rootElement.dispatchEvent(
      context.wheel(buttons: 0, clientX: 10, clientY: 10, deltaX: 0, deltaY: 240, ctrlKey: true),
    );

    keyboardConverter.handleEvent(keyUpEvent('ControlLeft', 'Control', kCtrl));

    expect(packets, hasLength(3));

    // An add will be synthesized.
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].pointerIdentifier, equals(0));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0.0));
    expect(packets[0].data[0].physicalDeltaY, equals(0.0));
    // Because ctrlKey is not pressed, it will be a scroll.
    expect(packets[0].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[1].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[0].data[1].kind, equals(ui.PointerDeviceKind.mouse));
    expect(packets[0].data[1].pointerIdentifier, equals(0));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].physicalX, equals(10.0 * dpi));
    expect(packets[0].data[1].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[1].physicalDeltaX, equals(0.0));
    expect(packets[0].data[1].physicalDeltaY, equals(0.0));
    expect(packets[0].data[1].scrollDeltaX, equals(0.0));
    expect(packets[0].data[1].scrollDeltaY, equals(120.0));

    // Because ctrlKey is pressed, it will be a scale.
    expect(packets[1].data, hasLength(1));
    expect(packets[1].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[1].data[0].signalKind, equals(ui.PointerSignalKind.scale));
    expect(packets[1].data[0].kind, equals(ui.PointerDeviceKind.mouse));
    expect(packets[1].data[0].pointerIdentifier, equals(0));
    expect(packets[1].data[0].synthesized, isFalse);
    expect(packets[1].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[1].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[1].data[0].physicalDeltaX, equals(0.0));
    expect(packets[1].data[0].physicalDeltaY, equals(0.0));
    expect(packets[1].data[0].scale, closeTo(0.60653065971, 1e-10)); // math.exp(-100/200)

    // [macOS only]: Because ctrlKey is true, but the key is pressed physically, it will be a scroll.
    expect(packets[2].data, hasLength(1));
    expect(packets[2].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[2].data[0].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[2].data[0].kind, equals(ui.PointerDeviceKind.mouse));
    expect(packets[2].data[0].pointerIdentifier, equals(0));
    expect(packets[2].data[0].synthesized, isFalse);
    expect(packets[2].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[2].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[2].data[0].physicalDeltaX, equals(0.0));
    expect(packets[2].data[0].physicalDeltaY, equals(0.0));
    expect(packets[2].data[0].scrollDeltaX, equals(0.0));
    expect(packets[2].data[0].scrollDeltaY, equals(240.0));

    ui_web.browser.debugOperatingSystemOverride = null;
  });

  test('leaves Control+wheel to the browser outside of macOS', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    for (final os in <ui_web.OperatingSystem>[
      ui_web.OperatingSystem.windows,
      ui_web.OperatingSystem.linux,
    ]) {
      ui_web.browser.debugOperatingSystemOverride = os;
      packets.clear();

      // A trackpad pinch: the browser sets ctrlKey, but no key is pressed.
      // The framework receives a scale and the browser must not zoom the page.
      DomEvent event = context.wheel(
        buttons: 0,
        clientX: 10,
        clientY: 10,
        deltaX: 0,
        deltaY: 100,
        ctrlKey: true,
      );
      rootElement.dispatchEvent(event);
      expect(packets, hasLength(1), reason: '$os');
      expect(packets[0].data.last.signalKind, equals(ui.PointerSignalKind.scale));
      expect(event.defaultPrevented, isTrue, reason: '$os');

      // The zoom shortcut: the Control key is physically held down. The event
      // is left entirely to the browser.
      keyboardConverter.handleEvent(keyDownEvent('ControlLeft', 'Control', kCtrl));
      event = context.wheel(
        buttons: 0,
        clientX: 10,
        clientY: 10,
        deltaX: 0,
        deltaY: 100,
        ctrlKey: true,
      );
      rootElement.dispatchEvent(event);
      expect(packets, hasLength(1), reason: '$os');
      expect(event.defaultPrevented, isFalse, reason: '$os');
      keyboardConverter.handleEvent(keyUpEvent('ControlLeft', 'Control', kCtrl));

      // Releasing the key brings back normal scrolling.
      event = context.wheel(buttons: 0, clientX: 10, clientY: 10, deltaX: 0, deltaY: 100);
      rootElement.dispatchEvent(event);
      expect(packets, hasLength(2), reason: '$os');
      expect(packets[1].data.last.signalKind, equals(ui.PointerSignalKind.scroll));
      expect(event.defaultPrevented, isTrue, reason: '$os');
    }

    ui_web.browser.debugOperatingSystemOverride = null;
  });

  test('does reverse flip of scroll axis when "shift" key is pressed (macOS)', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.macOs;

    // Without Shift: axes are not flipped.
    rootElement.dispatchEvent(
      context.wheel(buttons: 0, clientX: 10, clientY: 10, deltaX: 200, deltaY: 100),
    );

    // With Shift pressed: macOS flips the axis, so we flip it back to normalize.
    rootElement.dispatchEvent(
      context.wheel(buttons: 0, clientX: 10, clientY: 10, deltaX: 210, deltaY: 110, shiftKey: true),
    );

    // After Shift is released: axes are not flipped again.
    rootElement.dispatchEvent(
      context.wheel(buttons: 0, clientX: 10, clientY: 10, deltaX: 220, deltaY: 120),
    );

    expect(packets, hasLength(3));

    // An add will be synthesized.
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    // No Shift: scroll axes are not flipped.
    expect(packets[0].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[1].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[0].data[1].scrollDeltaX, equals(200.0));
    expect(packets[0].data[1].scrollDeltaY, equals(100.0));

    // Shift held: deltaX and deltaY are swapped.
    expect(packets[1].data, hasLength(1));
    expect(packets[1].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[1].data[0].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[1].data[0].scrollDeltaX, equals(110.0));
    // Actually "scrollDeltaY" is the important thing to test:
    // - User scrolls on the y axis while pressing "Shift".
    // - MacOS converts / flips it to "deltaX", when pressing "Shift".
    // - The Web engine reverts this flip to "scrollDeltaY".
    // - Flutter framework flips it again (for all platforms) depending on the modifier key (default: "Shift") to "deltaX" again.
    expect(packets[1].data[0].scrollDeltaY, equals(210.0));

    // Shift released: axes are not flipped.
    expect(packets[2].data, hasLength(1));
    expect(packets[2].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[2].data[0].signalKind, equals(ui.PointerSignalKind.scroll));
    expect(packets[2].data[0].scrollDeltaX, equals(220.0));
    expect(packets[2].data[0].scrollDeltaY, equals(120.0));

    ui_web.browser.debugOperatingSystemOverride = null;
  });

  test('does calculate delta and pointer identifier correctly', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(context.hover(clientX: 10.0, clientY: 10.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].pointerIdentifier, equals(0));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].physicalX, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0.0));
    expect(packets[0].data[0].physicalDeltaY, equals(0.0));

    expect(packets[0].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[1].pointerIdentifier, equals(0));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].physicalX, equals(10.0 * dpi));
    expect(packets[0].data[1].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[1].physicalDeltaX, equals(0.0));
    expect(packets[0].data[1].physicalDeltaY, equals(0.0));
    packets.clear();

    rootElement.dispatchEvent(context.hover(clientX: 20.0, clientY: 20.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[0].pointerIdentifier, equals(0));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(20.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalDeltaY, equals(10.0 * dpi));
    packets.clear();

    rootElement.dispatchEvent(context.primaryDown(clientX: 20.0, clientY: 20.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.down));
    expect(packets[0].data[0].pointerIdentifier, equals(1));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(20.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0.0));
    expect(packets[0].data[0].physicalDeltaY, equals(0.0));
    packets.clear();

    rootElement.dispatchEvent(context.primaryMove(clientX: 40.0, clientY: 30.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].pointerIdentifier, equals(1));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(40.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(30.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(20.0 * dpi));
    expect(packets[0].data[0].physicalDeltaY, equals(10.0 * dpi));
    packets.clear();

    rootElement.dispatchEvent(context.primaryUp(clientX: 40.0, clientY: 30.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].pointerIdentifier, equals(1));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(40.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(30.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0.0));
    expect(packets[0].data[0].physicalDeltaY, equals(0.0));
    packets.clear();

    rootElement.dispatchEvent(context.hover(clientX: 20.0, clientY: 10.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[0].pointerIdentifier, equals(1));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(-20.0 * dpi));
    expect(packets[0].data[0].physicalDeltaY, equals(-20.0 * dpi));
    packets.clear();

    rootElement.dispatchEvent(context.primaryDown(clientX: 20.0, clientY: 10.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.down));
    expect(packets[0].data[0].pointerIdentifier, equals(2));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(10.0 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0.0));
    expect(packets[0].data[0].physicalDeltaY, equals(0.0));
    packets.clear();
  });

  test('correctly converts buttons of down, move, leave, and up events', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Add and hover

    rootElement.dispatchEvent(context.hover(clientX: 10, clientY: 11));

    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].physicalX, equals(10 * dpi));
    expect(packets[0].data[0].physicalY, equals(11 * dpi));

    expect(packets[0].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].physicalX, equals(10 * dpi));
    expect(packets[0].data[1].physicalY, equals(11 * dpi));
    expect(packets[0].data[1].buttons, equals(0));
    packets.clear();

    rootElement.dispatchEvent(
      context.mouseDown(button: 0, buttons: 1, clientX: 10.0, clientY: 11.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.down));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(10 * dpi));
    expect(packets[0].data[0].physicalY, equals(11 * dpi));
    expect(packets[0].data[0].buttons, equals(1));
    packets.clear();

    rootElement.dispatchEvent(
      context.mouseMove(button: _kNoButtonChange, buttons: 1, clientX: 20.0, clientY: 21.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20 * dpi));
    expect(packets[0].data[0].physicalY, equals(21 * dpi));
    expect(packets[0].data[0].buttons, equals(1));
    packets.clear();

    rootElement.dispatchEvent(context.mouseUp(button: 0, clientX: 20.0, clientY: 21.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20 * dpi));
    expect(packets[0].data[0].physicalY, equals(21 * dpi));
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();

    // Drag with secondary button
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 2, clientX: 20.0, clientY: 21.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.down));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20 * dpi));
    expect(packets[0].data[0].physicalY, equals(21 * dpi));
    expect(packets[0].data[0].buttons, equals(2));
    packets.clear();

    rootElement.dispatchEvent(
      context.mouseMove(button: _kNoButtonChange, buttons: 2, clientX: 30.0, clientY: 31.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(30 * dpi));
    expect(packets[0].data[0].physicalY, equals(31 * dpi));
    expect(packets[0].data[0].buttons, equals(2));
    packets.clear();

    rootElement.dispatchEvent(context.mouseUp(button: 2, clientX: 30.0, clientY: 31.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(30 * dpi));
    expect(packets[0].data[0].physicalY, equals(31 * dpi));
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();

    // Drag with middle button
    rootElement.dispatchEvent(
      context.mouseDown(button: 1, buttons: 4, clientX: 30.0, clientY: 31.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.down));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(30 * dpi));
    expect(packets[0].data[0].physicalY, equals(31 * dpi));
    expect(packets[0].data[0].buttons, equals(4));
    packets.clear();

    rootElement.dispatchEvent(
      context.mouseMove(button: _kNoButtonChange, buttons: 4, clientX: 40.0, clientY: 41.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(40 * dpi));
    expect(packets[0].data[0].physicalY, equals(41 * dpi));
    expect(packets[0].data[0].buttons, equals(4));
    packets.clear();

    rootElement.dispatchEvent(context.mouseUp(button: 1, clientX: 40.0, clientY: 41.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(40 * dpi));
    expect(packets[0].data[0].physicalY, equals(41 * dpi));
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();

    // Leave

    rootElement.dispatchEvent(context.mouseLeave(buttons: 1, clientX: 1000.0, clientY: 2000.0));
    expect(packets, isEmpty);
    packets.clear();

    rootElement.dispatchEvent(context.mouseLeave(buttons: 0, clientX: 1000.0, clientY: 2000.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(1000 * dpi));
    expect(packets[0].data[0].physicalY, equals(2000 * dpi));
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();
  });

  test('correctly handles button changes during a down sequence', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press LMB.
    rootElement.dispatchEvent(context.mouseDown(button: 0, buttons: 1));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);

    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(1));
    packets.clear();

    // Press MMB.
    rootElement.dispatchEvent(context.mouseMove(button: 1, buttons: 5));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(5));
    packets.clear();

    // Release LMB.
    rootElement.dispatchEvent(context.mouseMove(button: 0, buttons: 4));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(4));
    packets.clear();

    // Release MMB.
    rootElement.dispatchEvent(context.mouseUp(button: 1));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();
  });

  test('synthesizes a pointerup event when pointermove comes before the up', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen when the user pops up the context menu by right
    // clicking, then dismisses it with a left click.

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(context.mouseDown(button: 2, buttons: 2, clientX: 10, clientY: 11));

    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].physicalX, equals(10 * dpi));
    expect(packets[0].data[0].physicalY, equals(11 * dpi));

    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].physicalX, equals(10 * dpi));
    expect(packets[0].data[1].physicalY, equals(11 * dpi));
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();

    rootElement.dispatchEvent(
      context.mouseMove(button: _kNoButtonChange, buttons: 2, clientX: 20.0, clientY: 21.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20 * dpi));
    expect(packets[0].data[0].physicalY, equals(21 * dpi));
    expect(packets[0].data[0].buttons, equals(2));
    packets.clear();

    rootElement.dispatchEvent(
      context.mouseMove(button: _kNoButtonChange, buttons: 2, clientX: 20.0, clientY: 21.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20 * dpi));
    expect(packets[0].data[0].physicalY, equals(21 * dpi));
    expect(packets[0].data[0].buttons, equals(2));
    packets.clear();

    rootElement.dispatchEvent(context.mouseUp(button: 2, clientX: 20.0, clientY: 21.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].physicalX, equals(20 * dpi));
    expect(packets[0].data[0].physicalY, equals(21 * dpi));
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();
  });

  test('correctly handles uncontinuous button changes during a down sequence', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen with the following gesture sequence:
    //
    //  - Pops up the context menu by right clicking, but holds RMB;
    //  - Clicks LMB;
    //  - Releases RMB.

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press RMB and hold, popping up the context menu.
    rootElement.dispatchEvent(context.mouseDown(button: 2, buttons: 2));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);

    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();

    // Press LMB. The event will have "button: -1" here, despite the change
    // in "buttons", probably because the "press" gesture was absorbed by
    // dismissing the context menu.
    rootElement.dispatchEvent(context.mouseMove(button: _kNoButtonChange, buttons: 3));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(3));
    packets.clear();

    // Release LMB.
    rootElement.dispatchEvent(context.mouseMove(button: 0, buttons: 2));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(2));
    packets.clear();

    // Release RMB.
    rootElement.dispatchEvent(context.mouseUp(button: 2));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();
  });

  test('correctly handles missing right mouse button up when followed by move', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen with the following gesture sequence:
    //
    //  - Pops up the context menu by right clicking;
    //  - Clicks LMB to close context menu.
    //  - Moves mouse.

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press RMB popping up the context menu, then release by LMB down and up.
    // Browser won't send up event in that case.
    rootElement.dispatchEvent(context.mouseDown(button: 2, buttons: 2));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);

    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();

    // User now hovers.
    rootElement.dispatchEvent(context.mouseMove(button: _kNoButtonChange, buttons: 0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(0));
    packets.clear();
  });

  test('handles RMB click when the browser sends it as a move', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // When the user clicks the RMB and moves the mouse quickly (before the
    // context menu shows up), the browser sends a move event before down.
    // The move event will have "button:-1, buttons:2".

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press RMB and hold, popping up the context menu.
    rootElement.dispatchEvent(
      context.mouseMove(button: -1, buttons: 2, clientX: 10.0, clientY: 10.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);

    expect(packets[0].data[1].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(0));
    packets.clear();
  });

  test('correctly handles hover after RMB click', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen with the following gesture sequence:
    //
    //  - Pops up the context menu by right clicking, but holds RMB;
    //  - Move the pointer to hover.

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press RMB and hold, popping up the context menu.
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 2, clientX: 10.0, clientY: 10.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);

    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();

    // Move the mouse. The event will have "buttons: 0" because RMB was
    // released but the browser didn't send a pointerup/mouseup event.
    // The hover is also triggered at a different position.
    rootElement.dispatchEvent(context.hover(clientX: 20.0, clientY: 20.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(3));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].buttons, equals(2));
    expect(packets[0].data[1].change, equals(ui.PointerChange.up));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(0));
    expect(packets[0].data[2].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[2].synthesized, isFalse);
    expect(packets[0].data[2].buttons, equals(0));
    packets.clear();
  });

  test('correctly handles LMB click after RMB click', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen with the following gesture sequence:
    //
    //  - Pops up the context menu by right clicking, but holds RMB;
    //  - Clicks LMB in a different location;
    //  - Release LMB.
    //
    // The LMB click occurs in a different location because when RMB is
    // clicked, and the contextmenu is shown, the browser stops sending
    // `pointermove`/`mousemove` events. Then when the LMB click comes in, it
    // could be in a different location without any `*move` events in between.

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press RMB and hold, popping up the context menu.
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 2, clientX: 10.0, clientY: 10.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);

    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();

    // Press LMB.
    rootElement.dispatchEvent(
      context.mouseDown(button: 0, buttons: 3, clientX: 20.0, clientY: 20.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(3));
    packets.clear();

    // Release LMB.
    rootElement.dispatchEvent(context.primaryUp(clientX: 20.0, clientY: 20.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();
  });

  test('correctly handles two consecutive RMB clicks with no up in between', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen with the following gesture sequence:
    //
    //  - Pops up the context menu by right clicking, but holds RMB;
    //  - Clicks RMB again in a different location;

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press RMB and hold, popping up the context menu.
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 2, clientX: 10.0, clientY: 10.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();

    // Press RMB again. In Chrome, when RMB is clicked again while the
    // context menu is still active, it sends a pointerdown/mousedown event
    // with "buttons:0". We convert this to pointer up, pointer down.
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 0, clientX: 20.0, clientY: 20.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(3));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].buttons, equals(2));
    expect(packets[0].data[0].physicalX, equals(20.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(20.0 * dpi));
    expect(packets[0].data[1].change, equals(ui.PointerChange.up));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(0));
    expect(packets[0].data[2].change, equals(ui.PointerChange.down));
    expect(packets[0].data[2].synthesized, isFalse);
    expect(packets[0].data[2].buttons, equals(2));
    packets.clear();

    // Release RMB.
    rootElement.dispatchEvent(context.mouseUp(button: 2, clientX: 20.0, clientY: 20.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();
  });

  test('correctly handles two consecutive RMB clicks with up in between', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen with the following gesture sequence:
    //
    //  - Pops up the context menu by right clicking, but doesn't hold RMB;
    //  - Clicks RMB again in a different location;
    //
    // This seems to be happening sometimes when using RMB on the Mac trackpad.

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press RMB, popping up the context menu.
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 2, clientX: 10.0, clientY: 10.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();

    // RMB up.
    rootElement.dispatchEvent(context.mouseUp(button: 2, clientX: 10.0, clientY: 10.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();

    // Press RMB again. In Chrome, when RMB is clicked again while the
    // context menu is still active, it sends a pointerdown/mousedown event
    // with "buttons:0".
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 0, clientX: 20.0, clientY: 20.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();

    // Release RMB.
    rootElement.dispatchEvent(context.mouseUp(button: 2, clientX: 20.0, clientY: 20.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();
  });

  test('correctly handles two consecutive RMB clicks in two different locations', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen with the following gesture sequence:
    //
    //  - Pops up the context menu by right clicking;
    //  - The browser sends RMB up event;
    //  - Click RMB again in a different location;
    //
    // This scenario happens occasionally. I'm still not sure why, but in some
    // cases, the browser actually sends an `up` event for the RMB click even
    // when the context menu is shown.

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press RMB and hold, popping up the context menu.
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 2, clientX: 10.0, clientY: 10.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();

    // Release RMB.
    rootElement.dispatchEvent(context.mouseUp(button: 2, clientX: 10.0, clientY: 10.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();

    // Press RMB again, in a different location.
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 2, clientX: 20.0, clientY: 20.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(2));
    packets.clear();
  });

  test('handles overlapping left/right down and up events', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen with the following gesture sequence:
    //
    //     LMB:   down-------------------up
    //     RMB:              down------------------up
    // Flutter:   down-------move-------move-------up

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press and hold LMB.
    rootElement.dispatchEvent(
      context.mouseDown(button: 0, buttons: 1, clientX: 5.0, clientY: 100.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(1));
    expect(packets[0].data[1].physicalX, equals(5.0 * dpi));
    expect(packets[0].data[1].physicalY, equals(100.0 * dpi));
    packets.clear();

    // Press and hold RMB. The pointer is already down, so we only send a move
    // to update the position of the pointer.
    rootElement.dispatchEvent(
      context.mouseDown(button: 2, buttons: 3, clientX: 20.0, clientY: 100.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].buttons, equals(3));
    expect(packets[0].data[0].physicalX, equals(20.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(100.0 * dpi));
    packets.clear();

    // Release LMB. The pointer is still down (RMB), so we only send a move to
    // update the position of the pointer.
    rootElement.dispatchEvent(
      context.mouseUp(button: 0, buttons: 2, clientX: 30.0, clientY: 100.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].buttons, equals(2));
    expect(packets[0].data[0].physicalX, equals(30.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(100.0 * dpi));
    packets.clear();

    // Release RMB. There's no more buttons down, so we send an up event.
    rootElement.dispatchEvent(
      context.mouseUp(button: 2, buttons: 0, clientX: 30.0, clientY: 100.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();
  });

  test('correctly detects up event outside of flutterViewElement', () {
    final _ButtonedEventMixin context = _PointerEventContext();
    // This can happen when the up event occurs while the mouse is outside the
    // browser window.

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Press and drag around.
    rootElement.dispatchEvent(context.primaryDown(clientX: 10.0, clientY: 10.0));
    rootElement.dispatchEvent(context.primaryMove(clientX: 12.0, clientY: 10.0));
    rootElement.dispatchEvent(context.primaryMove(clientX: 15.0, clientY: 10.0));
    rootElement.dispatchEvent(context.primaryMove(clientX: 20.0, clientY: 10.0));
    packets.clear();

    // Move outside the flutterViewElement.
    rootElement.dispatchEvent(context.primaryMove(clientX: 900.0, clientY: 1900.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].physicalX, equals(900.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(1900.0 * dpi));
    packets.clear();

    // Release outside the flutterViewElement.
    rootElement.dispatchEvent(context.primaryUp(clientX: 1000.0, clientY: 2000.0));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.move));
    expect(packets[0].data[0].physicalX, equals(1000.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(2000.0 * dpi));
    expect(packets[0].data[1].change, equals(ui.PointerChange.up));
    expect(packets[0].data[1].physicalX, equals(1000.0 * dpi));
    expect(packets[0].data[1].physicalY, equals(2000.0 * dpi));
    packets.clear();
  });

  // STYLUS

  test('handles stylus touches', () {
    // Repeated stylus touches use different pointerIds.

    final context = _PointerEventContext();

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(
      context.stylusTouchDown(pointerId: 100, buttons: 1, clientX: 5.0, clientY: 100.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(1));
    expect(packets[0].data[1].physicalX, equals(5.0 * dpi));
    expect(packets[0].data[1].physicalY, equals(100.0 * dpi));
    packets.clear();

    rootElement.dispatchEvent(
      context.stylusTouchUp(pointerId: 100, buttons: 0, clientX: 5.0, clientY: 100.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[0].physicalX, equals(5.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(100.0 * dpi));
    packets.clear();

    rootElement.dispatchEvent(
      context.stylusTouchDown(pointerId: 101, buttons: 1, clientX: 5.0, clientY: 150.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[0].physicalX, equals(5.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(150.0 * dpi));
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].synthesized, isFalse);
    expect(packets[0].data[1].buttons, equals(1));
    expect(packets[0].data[1].physicalX, equals(5.0 * dpi));
    expect(packets[0].data[1].physicalY, equals(150.0 * dpi));
    packets.clear();

    rootElement.dispatchEvent(
      context.stylusTouchUp(pointerId: 101, buttons: 0, clientX: 5.0, clientY: 150.0),
    );
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].synthesized, isFalse);
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[0].physicalX, equals(5.0 * dpi));
    expect(packets[0].data[0].physicalY, equals(150.0 * dpi));
    packets.clear();
  });

  // MULTIPOINTER ADAPTERS

  test('treats each pointer separately', () {
    final _MultiPointerEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    List<ui.PointerData> data;
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Two pointers down
    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
          _TouchDetails(pointer: 3, clientX: 200, clientY: 201),
        ])
        .forEach(rootElement.dispatchEvent);
    expect(packets.length, 2);
    expect(packets[0].data.length, 2);
    expect(packets[1].data.length, 2);

    data = _allPointerData(packets);
    expect(data, hasLength(4));
    expect(data[0].change, equals(ui.PointerChange.add));
    expect(data[0].synthesized, isTrue);
    expect(data[0].device, equals(2));
    expect(data[0].physicalX, equals(100 * dpi));
    expect(data[0].physicalY, equals(101 * dpi));

    expect(data[1].change, equals(ui.PointerChange.down));
    expect(data[1].device, equals(2));
    expect(data[1].buttons, equals(1));
    expect(data[1].physicalX, equals(100 * dpi));
    expect(data[1].physicalY, equals(101 * dpi));
    expect(data[1].physicalDeltaX, equals(0));
    expect(data[1].physicalDeltaY, equals(0));

    expect(data[2].change, equals(ui.PointerChange.add));
    expect(data[2].synthesized, isTrue);
    expect(data[2].device, equals(3));
    expect(data[2].physicalX, equals(200 * dpi));
    expect(data[2].physicalY, equals(201 * dpi));

    expect(data[3].change, equals(ui.PointerChange.down));
    expect(data[3].device, equals(3));
    expect(data[3].buttons, equals(1));
    expect(data[3].physicalX, equals(200 * dpi));
    expect(data[3].physicalY, equals(201 * dpi));
    expect(data[3].physicalDeltaX, equals(0));
    expect(data[3].physicalDeltaY, equals(0));
    packets.clear();

    // Two pointers move
    context
        .multiTouchMove(const <_TouchDetails>[
          _TouchDetails(pointer: 3, clientX: 300, clientY: 302),
          _TouchDetails(pointer: 2, clientX: 400, clientY: 402),
        ])
        .forEach(rootElement.dispatchEvent);
    expect(packets.length, 2);
    expect(packets[0].data.length, 1);
    expect(packets[1].data.length, 1);

    data = _allPointerData(packets);
    expect(data, hasLength(2));
    expect(data[0].change, equals(ui.PointerChange.move));
    expect(data[0].device, equals(3));
    expect(data[0].buttons, equals(1));
    expect(data[0].physicalX, equals(300 * dpi));
    expect(data[0].physicalY, equals(302 * dpi));
    expect(data[0].physicalDeltaX, equals(100 * dpi));
    expect(data[0].physicalDeltaY, equals(101 * dpi));

    expect(data[1].change, equals(ui.PointerChange.move));
    expect(data[1].device, equals(2));
    expect(data[1].buttons, equals(1));
    expect(data[1].physicalX, equals(400 * dpi));
    expect(data[1].physicalY, equals(402 * dpi));
    expect(data[1].physicalDeltaX, equals(300 * dpi));
    expect(data[1].physicalDeltaY, equals(301 * dpi));
    packets.clear();

    // One pointer up
    context
        .multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 3, clientX: 300, clientY: 302)])
        .forEach(rootElement.dispatchEvent);
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].device, equals(3));
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[0].physicalX, equals(300 * dpi));
    expect(packets[0].data[0].physicalY, equals(302 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0));
    expect(packets[0].data[0].physicalDeltaY, equals(0));

    expect(packets[0].data[1].change, equals(ui.PointerChange.remove));
    expect(packets[0].data[1].device, equals(3));
    expect(packets[0].data[1].buttons, equals(0));
    expect(packets[0].data[1].physicalX, equals(300 * dpi));
    expect(packets[0].data[1].physicalY, equals(302 * dpi));
    expect(packets[0].data[1].physicalDeltaX, equals(0));
    expect(packets[0].data[1].physicalDeltaY, equals(0));
    packets.clear();

    // Another pointer up
    context
        .multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 2, clientX: 400, clientY: 402)])
        .forEach(rootElement.dispatchEvent);
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].device, equals(2));
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[0].physicalX, equals(400 * dpi));
    expect(packets[0].data[0].physicalY, equals(402 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0));
    expect(packets[0].data[0].physicalDeltaY, equals(0));

    expect(packets[0].data[1].change, equals(ui.PointerChange.remove));
    expect(packets[0].data[1].device, equals(2));
    expect(packets[0].data[1].buttons, equals(0));
    expect(packets[0].data[1].physicalX, equals(400 * dpi));
    expect(packets[0].data[1].physicalY, equals(402 * dpi));
    expect(packets[0].data[1].physicalDeltaX, equals(0));
    expect(packets[0].data[1].physicalDeltaY, equals(0));
    packets.clear();

    // Again two pointers down (reuse pointer ID)
    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 3, clientX: 500, clientY: 501),
          _TouchDetails(pointer: 2, clientX: 600, clientY: 601),
        ])
        .forEach(rootElement.dispatchEvent);
    expect(packets.length, 2);
    expect(packets[0].data.length, 2);
    expect(packets[1].data.length, 2);

    data = _allPointerData(packets);
    expect(data, hasLength(4));
    expect(data[0].change, equals(ui.PointerChange.add));
    expect(data[0].synthesized, isTrue);
    expect(data[0].device, equals(3));
    expect(data[0].physicalX, equals(500 * dpi));
    expect(data[0].physicalY, equals(501 * dpi));

    expect(data[1].change, equals(ui.PointerChange.down));
    expect(data[1].device, equals(3));
    expect(data[1].buttons, equals(1));
    expect(data[1].physicalX, equals(500 * dpi));
    expect(data[1].physicalY, equals(501 * dpi));
    expect(data[1].physicalDeltaX, equals(0));
    expect(data[1].physicalDeltaY, equals(0));

    expect(data[2].change, equals(ui.PointerChange.add));
    expect(data[2].synthesized, isTrue);
    expect(data[2].device, equals(2));
    expect(data[2].physicalX, equals(600 * dpi));
    expect(data[2].physicalY, equals(601 * dpi));

    expect(data[3].change, equals(ui.PointerChange.down));
    expect(data[3].device, equals(2));
    expect(data[3].buttons, equals(1));
    expect(data[3].physicalX, equals(600 * dpi));
    expect(data[3].physicalY, equals(601 * dpi));
    expect(data[3].physicalDeltaX, equals(0));
    expect(data[3].physicalDeltaY, equals(0));
    packets.clear();
  });

  test('ignores pointerId on coalesced events', () {
    final _MultiPointerEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    List<ui.PointerData> data;
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 52, clientX: 100, clientY: 101),
        ])
        .forEach(rootElement.dispatchEvent);
    expect(packets.length, 1);

    data = packets.single.data;
    expect(data, hasLength(2));
    expect(data[0].change, equals(ui.PointerChange.add));
    expect(data[0].synthesized, isTrue);
    expect(data[0].device, equals(52));
    expect(data[0].physicalX, equals(100 * dpi));
    expect(data[0].physicalY, equals(101 * dpi));

    expect(data[1].change, equals(ui.PointerChange.down));
    expect(data[1].device, equals(52));
    expect(data[1].buttons, equals(1));
    expect(data[1].physicalX, equals(100 * dpi));
    expect(data[1].physicalY, equals(101 * dpi));
    expect(data[1].physicalDeltaX, equals(0));
    expect(data[1].physicalDeltaY, equals(0));
    packets.clear();

    // Pointer move with coalesced events
    context
        .multiTouchMove(const <_TouchDetails>[
          _TouchDetails(
            pointer: 52,
            coalescedEvents: <_CoalescedTouchDetails>[
              _CoalescedTouchDetails(pointer: 0, clientX: 301, clientY: 302),
              _CoalescedTouchDetails(pointer: 0, clientX: 401, clientY: 402),
            ],
          ),
        ])
        .forEach(rootElement.dispatchEvent);
    expect(packets.length, 1);

    data = packets.single.data;
    expect(data, hasLength(2));
    expect(data[0].change, equals(ui.PointerChange.move));
    expect(data[0].device, equals(52));
    expect(data[0].buttons, equals(1));
    expect(data[0].physicalX, equals(301 * dpi));
    expect(data[0].physicalY, equals(302 * dpi));
    expect(data[0].physicalDeltaX, equals(201 * dpi));
    expect(data[0].physicalDeltaY, equals(201 * dpi));

    expect(data[1].change, equals(ui.PointerChange.move));
    expect(data[1].device, equals(52));
    expect(data[1].buttons, equals(1));
    expect(data[1].physicalX, equals(401 * dpi));
    expect(data[1].physicalY, equals(402 * dpi));
    expect(data[1].physicalDeltaX, equals(100 * dpi));
    expect(data[1].physicalDeltaY, equals(100 * dpi));
    packets.clear();

    // Pointer up
    context
        .multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 52, clientX: 401, clientY: 402)])
        .forEach(rootElement.dispatchEvent);
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.up));
    expect(packets[0].data[0].device, equals(52));
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[0].physicalX, equals(401 * dpi));
    expect(packets[0].data[0].physicalY, equals(402 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0));
    expect(packets[0].data[0].physicalDeltaY, equals(0));

    expect(packets[0].data[1].change, equals(ui.PointerChange.remove));
    expect(packets[0].data[1].device, equals(52));
    expect(packets[0].data[1].buttons, equals(0));
    expect(packets[0].data[1].physicalX, equals(401 * dpi));
    expect(packets[0].data[1].physicalY, equals(402 * dpi));
    expect(packets[0].data[1].physicalDeltaX, equals(0));
    expect(packets[0].data[1].physicalDeltaY, equals(0));
    packets.clear();
  });

  test('correctly parses cancel event', () {
    final _MultiPointerEventMixin context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Two pointers down
    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
          _TouchDetails(pointer: 3, clientX: 200, clientY: 201),
        ])
        .forEach(rootElement.dispatchEvent);
    packets.clear(); // Down event is tested in other tests.

    // One pointer cancel
    context
        .multiTouchCancel(const <_TouchDetails>[
          _TouchDetails(pointer: 3, clientX: 300, clientY: 302),
        ])
        .forEach(rootElement.dispatchEvent);
    expect(packets.length, 1);
    expect(packets[0].data.length, 2);
    expect(packets[0].data[0].change, equals(ui.PointerChange.cancel));
    expect(packets[0].data[0].device, equals(3));
    expect(packets[0].data[0].buttons, equals(0));
    expect(packets[0].data[0].physicalX, equals(200 * dpi));
    expect(packets[0].data[0].physicalY, equals(201 * dpi));
    expect(packets[0].data[0].physicalDeltaX, equals(0));
    expect(packets[0].data[0].physicalDeltaY, equals(0));

    expect(packets[0].data[1].change, equals(ui.PointerChange.remove));
    expect(packets[0].data[1].device, equals(3));
    expect(packets[0].data[1].buttons, equals(0));
    expect(packets[0].data[1].physicalX, equals(200 * dpi));
    expect(packets[0].data[1].physicalY, equals(201 * dpi));
    expect(packets[0].data[1].physicalDeltaX, equals(0));
    expect(packets[0].data[1].physicalDeltaY, equals(0));
    packets.clear();
  });

  // WebKit stops dispatching pointer events for a touch once it promotes that
  // touch to a native gesture, such as dragging the caret in a text field. It
  // sends neither `pointerup` nor `pointercancel`, which used to leave the
  // pointer down forever and wedge any gesture recognizer tracking it.
  // Regression test for https://github.com/flutter/flutter/issues/188781
  test('cancels a touch the browser abandons without pointerup', () {
    final context = _PointerEventContext();
    // This workaround is gated to iOS WebKit.
    debugEmulateIosSafari = true;
    addTearDown(() {
      debugEmulateIosSafari = false;
    });
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
        ])
        .forEach(rootElement.dispatchEvent);
    packets.clear();

    // The finger lifts, but the browser only reports `touchend`. No `pointerup`
    // and no `pointercancel` ever arrive.
    //
    // `touches` is not empty here: it can run ahead of the event stream, and
    // already lists touch 3, whose `pointerdown` has not been dispatched yet.
    // Touch 2 is absent from it though, which is what marks it as abandoned.
    rootElement.dispatchEvent(_createTouchEvent('touchend', <int>[2], remaining: <int>[3]));

    // A cancelled touch is also removed, so exactly two events are emitted.
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.cancel));
    expect(packets[0].data[0].device, equals(2));
    expect(packets[0].data[0].buttons, equals(0));
    // The cancel is reported at the pointer's last known location.
    expect(packets[0].data[0].physicalX, equals(100 * dpi));
    expect(packets[0].data[0].physicalY, equals(101 * dpi));
    expect(packets[0].data[1].change, equals(ui.PointerChange.remove));
    expect(packets[0].data[1].device, equals(2));
  }, skip: !_canConstructTouchEvents);

  test('does not cancel a touch that was released normally', () {
    final context = _PointerEventContext();
    // This workaround is gated to iOS WebKit.
    debugEmulateIosSafari = true;
    addTearDown(() {
      debugEmulateIosSafari = false;
    });
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
        ])
        .forEach(rootElement.dispatchEvent);
    context
        .multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 2, clientX: 100, clientY: 101)])
        .forEach(rootElement.dispatchEvent);
    packets.clear();

    // `pointerup` precedes `touchend` in a healthy sequence, so by now the
    // pointer is already released and the trailing `touchend` must be a no-op.
    rootElement.dispatchEvent(_createTouchEvent('touchend', <int>[2]));

    expect(packets, isEmpty);
  }, skip: !_canConstructTouchEvents);

  // WebKit sometimes drops the `touchend` for an abandoned touch entirely, so
  // no event ever announces it. It is still caught because `touches` stops
  // listing it, so reconciling against a later touch finds it missing.
  test('cancels an abandoned touch whose touchend never arrives', () {
    final context = _PointerEventContext();
    // This workaround is gated to iOS WebKit.
    debugEmulateIosSafari = true;
    addTearDown(() {
      debugEmulateIosSafari = false;
    });
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Pointer 2 is abandoned: no pointerup, and no touchend naming it either.
    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
        ])
        .forEach(rootElement.dispatchEvent);

    // A later, unrelated touch completes normally.
    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 3, clientX: 200, clientY: 201),
        ])
        .forEach(rootElement.dispatchEvent);
    context
        .multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 3, clientX: 200, clientY: 201)])
        .forEach(rootElement.dispatchEvent);
    packets.clear();

    // This is pointer 3's touchend, and `touches` is now empty. Pointer 2 is
    // absent from it, so it is stale and must be cancelled.
    rootElement.dispatchEvent(_createTouchEvent('touchend', <int>[3]));

    expect(packets, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.cancel));
    expect(packets[0].data[0].device, equals(2));
  }, skip: !_canConstructTouchEvents);

  // The abandoned touch is neither named by this event nor the last finger on
  // the surface, so it is only detectable by being absent from `touches`.
  test('cancels an abandoned touch while other fingers are still down', () {
    final context = _PointerEventContext();
    // This workaround is gated to iOS WebKit.
    debugEmulateIosSafari = true;
    addTearDown(() {
      debugEmulateIosSafari = false;
    });
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    // Touch 2 is abandoned: no pointerup, and no touchend naming it either.
    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
        ])
        .forEach(rootElement.dispatchEvent);

    // Two more fingers go down, and one of them lifts normally.
    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 3, clientX: 200, clientY: 201),
          _TouchDetails(pointer: 4, clientX: 300, clientY: 301),
        ])
        .forEach(rootElement.dispatchEvent);
    context
        .multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 3, clientX: 200, clientY: 201)])
        .forEach(rootElement.dispatchEvent);
    packets.clear();

    // Pointer 4 is still on the surface, so this is not the last finger up.
    // Pointer 2 must still be cancelled, and pointer 4 must be left alone.
    rootElement.dispatchEvent(_createTouchEvent('touchend', <int>[3], remaining: <int>[4]));

    // A cancelled touch is also removed, so two events are emitted, both for
    // pointer 2. Nothing at all is emitted for pointer 4.
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.cancel));
    expect(packets[0].data[0].device, equals(2));
    expect(packets[0].data[1].change, equals(ui.PointerChange.remove));
    expect(packets[0].data[1].device, equals(2));
    expect(
      packets[0].data.every((ui.PointerData data) => data.device != 4),
      isTrue,
      reason: 'pointer 4 is still down and must not be cancelled',
    );
  }, skip: !_canConstructTouchEvents);

  // An aborted touch is normally cleaned up by the `pointercancel` that
  // accompanies `touchcancel`. This covers the case where the browser drops that
  // `pointercancel`, which is the same class of defect as the missing
  // `pointerup` this whole safety net exists for.
  test('cancels an abandoned touch on touchcancel', () {
    final context = _PointerEventContext();
    // This workaround is gated to iOS WebKit.
    debugEmulateIosSafari = true;
    addTearDown(() {
      debugEmulateIosSafari = false;
    });
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
        ])
        .forEach(rootElement.dispatchEvent);
    packets.clear();

    // The touch is aborted, and no `pointercancel` arrives to release it.
    rootElement.dispatchEvent(_createTouchEvent('touchcancel', <int>[2]));

    expect(packets, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.cancel));
    expect(packets[0].data[0].device, equals(2));
  }, skip: !_canConstructTouchEvents);

  // The reconciliation is gated to iOS WebKit, because it relies on WebKit
  // behavior other engines do not guarantee (notably that `Touch.identifier`
  // equals `pointerId`). Off iOS it must never cancel a live pointer.
  test('does not cancel abandoned touches on non-iOS browsers', () {
    // Deliberately does NOT emulate iOS.
    final context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
        ])
        .forEach(rootElement.dispatchEvent);
    packets.clear();

    // The same abandonment that would be cancelled on iOS.
    rootElement.dispatchEvent(_createTouchEvent('touchend', <int>[2]));

    expect(packets, isEmpty);
  }, skip: !_canConstructTouchEvents);

  // A semantics-enabled text field is itself a tappable element, so the touch
  // WebKit abandons is usually the very one being debounced: its `down` is still
  // queued when the repair runs. Sending the cancel straight through would hand
  // the framework a cancel for a pointer it has not seen go down, and the `down`
  // would arrive afterwards with nothing left to close it out. That is the same
  // stuck state this workaround exists to repair, so the queue has to be flushed
  // ahead of the cancel.
  test('flushes the debounce queue before delivering the cancel', () {
    debugEmulateIosSafari = true;
    EngineSemantics.instance.semanticsEnabled = true;
    addTearDown(() {
      debugEmulateIosSafari = false;
      EngineSemantics.instance.semanticsEnabled = false;
    });

    final context = _PointerEventContext();
    final events = <(ui.PointerChange, int)>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      for (final ui.PointerData datum in packet.data) {
        events.add((datum.change, datum.device));
      }
    };

    // The touch lands on a tappable element, so it starts click debouncing and
    // its `down` sits in the queue instead of going to the framework.
    final DomElement tappable = createDomElement('flutter-tappable')
      ..setAttribute('flt-tappable', '');
    rootElement.append(tappable);
    addTearDown(() {
      tappable.remove();
    });
    tappable.dispatchEvent(
      context.multiTouchDown(const <_TouchDetails>[
        _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
      ]).single,
    );
    expect(PointerBinding.clickDebouncer.isDebouncing, isTrue);
    expect(events, isEmpty, reason: 'the debounced down must still be queued');

    // WebKit abandons that same touch: no pointerup or pointercancel arrives,
    // and the finger is gone from the surface by the time touchend fires.
    rootElement.dispatchEvent(_createTouchEvent('touchend', <int>[2]));

    expect(events, <(ui.PointerChange, int)>[
      (ui.PointerChange.add, 2),
      (ui.PointerChange.down, 2),
      (ui.PointerChange.cancel, 2),
      (ui.PointerChange.remove, 2),
    ], reason: 'the queued down must be flushed ahead of the cancel that closes it out');
  }, skip: !_canConstructTouchEvents);

  // The abandoned pointer's `down` must already have reached the framework
  // before its synthesized `cancel`, otherwise the framework sees cancel first.
  test('sends the abandoned pointer down before its cancel', () {
    debugEmulateIosSafari = true;
    addTearDown(() {
      debugEmulateIosSafari = false;
    });

    final context = _PointerEventContext();
    final events = <(ui.PointerChange, int)>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      for (final ui.PointerData d in packet.data) {
        events.add((d.change, d.device));
      }
    };

    // Not cleared: we want the whole ordered stream, down then cancel.
    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 100, clientY: 101),
        ])
        .forEach(rootElement.dispatchEvent);
    rootElement.dispatchEvent(_createTouchEvent('touchend', <int>[2]));

    final int downIndex = events.indexOf((ui.PointerChange.down, 2));
    final int cancelIndex = events.indexOf((ui.PointerChange.cancel, 2));
    expect(downIndex, greaterThanOrEqualTo(0));
    expect(cancelIndex, greaterThanOrEqualTo(0));
    expect(downIndex, lessThan(cancelIndex));
  }, skip: !_canConstructTouchEvents);

  test('does not synthesize pointer up if from different device', () {
    final context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 1, clientX: 100, clientY: 101),
        ])
        .forEach(rootElement.dispatchEvent);
    expect(packets, hasLength(1));
    // An add will be synthesized.
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].device, equals(1));
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].device, equals(1));
    packets.clear();

    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 200, clientY: 202),
        ])
        .forEach(rootElement.dispatchEvent);
    // An add will be synthesized.
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(2));
    expect(packets[0].data[0].change, equals(ui.PointerChange.add));
    expect(packets[0].data[0].synthesized, isTrue);
    expect(packets[0].data[0].device, equals(2));
    expect(packets[0].data[1].change, equals(ui.PointerChange.down));
    expect(packets[0].data[1].device, equals(2));
    packets.clear();
  });

  test('ignores pointer up or pointer cancel events for unknown device', () {
    final context = _PointerEventContext();
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    context
        .multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 23, clientX: 200, clientY: 202)])
        .forEach(rootElement.dispatchEvent);
    expect(packets, hasLength(0));

    context
        .multiTouchCancel(const <_TouchDetails>[
          _TouchDetails(pointer: 24, clientX: 200, clientY: 202),
        ])
        .forEach(rootElement.dispatchEvent);
    expect(packets, hasLength(0));
  });

  test('handles random pointer id on up events', () {
    final context = _PointerEventContext();
    // This happens with pens that are simulated with mouse events
    // (e.g. Wacom). It sends events with the pointer type "mouse", and
    // assigns a random pointer ID to each event.
    //
    // For more info, see: https://github.com/flutter/flutter/issues/75559

    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      packets.add(packet);
    };

    rootElement.dispatchEvent(
      context.mouseDown(pointerId: 12, button: 0, buttons: 1, clientX: 10.0, clientY: 10.0),
    );

    expect(packets, hasLength(1));
    expect(packets.single.data, hasLength(2));

    expect(packets.single.data[0].change, equals(ui.PointerChange.add));
    expect(packets.single.data[0].synthesized, isTrue);
    expect(packets.single.data[1].change, equals(ui.PointerChange.down));
    packets.clear();

    expect(() {
      rootElement.dispatchEvent(
        context.mouseUp(pointerId: 41, button: 0, buttons: 0, clientX: 10.0, clientY: 10.0),
      );
    }, returnsNormally);

    expect(packets, hasLength(1));
    expect(packets.single.data, hasLength(1));

    expect(packets.single.data[0].change, equals(ui.PointerChange.up));
  });

  // POINTER CAPTURE
  //
  // A drag that starts on Flutter content must keep receiving `pointermove`
  // when the pointer crosses an `<iframe>` platform view, which is a separate
  // document. Capturing the pointer to the view root on presses on Flutter
  // content achieves that.
  // See: https://github.com/flutter/flutter/issues/141307

  /// Replaces `setPointerCapture` on the view root with a stub that records
  /// the pointer ids it is called with, and returns that record.
  List<int> stubSetPointerCapture() {
    final captured = <int>[];
    final root = rootElement as JSObject;
    root['setPointerCapture'] = (JSNumber pointerId) {
      captured.add(pointerId.toDartInt);
    }.toJS;
    addTearDown(() {
      root.delete('setPointerCapture'.toJS);
    });
    return captured;
  }

  /// Returns a list that collects the packets sent to the framework.
  List<ui.PointerDataPacket> recordPackets() {
    final packets = <ui.PointerDataPacket>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = packets.add;
    return packets;
  }

  /// The changes reported in [packets], in order.
  List<ui.PointerChange> pointerChanges(List<ui.PointerDataPacket> packets) =>
      _allPointerData(packets).map((ui.PointerData d) => d.change).toList();

  /// The devices reported in [packets].
  Set<int> pointerDevices(List<ui.PointerDataPacket> packets) =>
      _allPointerData(packets).map((ui.PointerData d) => d.device).toSet();

  /// Builds a composed, cancelable pointer event of [type], such as the
  /// `lostpointercapture` the browser fires when [pointerId] stops being
  /// captured.
  DomEvent pointerEvent(
    String type, {
    required int pointerId,
    String pointerType = 'mouse',
    required int buttons,
    double clientX = 10,
    double clientY = 10,
  }) {
    return createDomPointerEvent(type, <String, Object?>{
      'bubbles': true,
      'cancelable': true,
      'composed': true,
      'pointerId': pointerId,
      'pointerType': pointerType,
      'button': 0,
      'buttons': buttons,
      'clientX': clientX,
      'clientY': clientY,
    });
  }

  /// Presses and releases the primary mouse button on [target] with
  /// [pointerId], and returns the number of `down` changes reported for it.
  int pressAndRelease(_PointerEventContext context, DomElement target, int pointerId) {
    final List<ui.PointerDataPacket> packets = recordPackets();
    target.dispatchEvent(pointerEvent('pointerdown', pointerId: pointerId, buttons: 1));
    rootElement.dispatchEvent(
      context.mouseUp(pointerId: pointerId, button: 0, buttons: 0, clientX: 10, clientY: 10),
    );
    return pointerChanges(packets).where((ui.PointerChange c) => c == ui.PointerChange.down).length;
  }

  test('captures the pointer to the view root on presses on Flutter content only', () {
    final context = _PointerEventContext();
    final List<int> captured = stubSetPointerCapture();

    final DomElement sceneProxy = createDomHTMLDivElement();
    view.dom.sceneHost.append(sceneProxy);
    addTearDown(() => sceneProxy.remove());

    final DomElement slot = createPlatformViewSlot(1);
    view.dom.sceneHost.append(slot);
    addTearDown(() => slot.remove());

    final DomElement platformViewWrapper = createDomElement('flt-platform-view')
      ..setAttribute('slot', getPlatformViewSlotName(1));
    final DomElement platformViewContent = createDomHTMLDivElement();
    platformViewWrapper.append(platformViewContent);
    view.dom.platformViewsHost.append(platformViewWrapper);
    addTearDown(() => platformViewWrapper.remove());

    // Presses on the view root, the glass pane, and elements inside the glass
    // pane's shadow root (which the browser retargets to `platformViewsHost`)
    // hit Flutter content.
    expect(pressAndRelease(context, rootElement, 1), 1);
    expect(captured, <int>[1]);
    expect(pressAndRelease(context, view.dom.platformViewsHost, 2), 1);
    expect(captured, <int>[1, 2]);
    expect(pressAndRelease(context, sceneProxy, 3), 1);
    expect(captured, <int>[1, 2, 3]);

    // Platform view content lives in the light DOM of the glass pane (slotted
    // into the shadow root). A press on the platform view wrapper or its inner
    // DOM element is not retargeted to `platformViewsHost`—its `event.target`
    // is the platform view element itself—so it is not captured.
    expect(pressAndRelease(context, platformViewWrapper, 4), 1);
    expect(pressAndRelease(context, platformViewContent, 5), 1);
    expect(captured, <int>[1, 2, 3]);
  });

  test('does not capture presses on the text editing and semantics hosts', () {
    final context = _PointerEventContext();
    final List<int> captured = stubSetPointerCapture();

    final DomElement textInput = createDomHTMLInputElement();
    view.dom.textEditingHost.append(textInput);
    addTearDown(() => textInput.remove());

    final DomElement semanticsNode = createDomElement('flt-semantics');
    view.dom.semanticsHost.append(semanticsNode);
    addTearDown(() => semanticsNode.remove());

    // Capturing would retarget the pointer events of the text field to the view
    // root and break caret placement and selection in it.
    expect(pressAndRelease(context, view.dom.textEditingHost, 1), 1);
    expect(pressAndRelease(context, textInput, 2), 1);
    // Accessibility trade-off: presses on semantics nodes are not captured, so
    // a drag starting on one can still stall over an `<iframe>`. Capturing
    // them would retarget the resulting `click` to the view root, and the
    // semantics node would never see the click that activates it.
    expect(pressAndRelease(context, view.dom.semanticsHost, 3), 1);
    expect(pressAndRelease(context, semanticsNode, 4), 1);

    expect(captured, isEmpty);
  });

  test('presses on Flutter content still work when pointer capture throws', () {
    final context = _PointerEventContext();
    // A synthetic touch has no active browser pointer, so the real
    // `setPointerCapture` throws a `NotFoundError` for it. (The mouse pointer
    // is always active, so it can't be used to exercise this.)
    expect(() => rootElement.setPointerCapture(2), throwsA(anything));

    final List<ui.PointerDataPacket> packets = recordPackets();

    final DomEvent down = pointerEvent(
      'pointerdown',
      pointerId: 2,
      pointerType: 'touch',
      buttons: 1,
    );
    rootElement.dispatchEvent(down);
    // The rest of the press handling still runs after the failed capture.
    expect(down.defaultPrevented, isTrue);
    context
        .multiTouchMove(const <_TouchDetails>[_TouchDetails(pointer: 2, clientX: 20, clientY: 10)])
        .forEach(rootElement.dispatchEvent);
    context
        .multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 2, clientX: 20, clientY: 10)])
        .forEach(rootElement.dispatchEvent);

    expect(pointerChanges(packets), <ui.PointerChange>[
      ui.PointerChange.add,
      ui.PointerChange.down,
      ui.PointerChange.move,
      ui.PointerChange.up,
      ui.PointerChange.remove,
    ]);
    expect(pointerDevices(packets), <int>{2});
    final List<ui.PointerData> data = _allPointerData(packets);
    expect(data[1].physicalX, equals(10 * dpi));
    expect(data[2].physicalX, equals(20 * dpi));
    expect(data[3].physicalX, equals(20 * dpi));
  });

  test('dispatches cancel when pointer capture is lost while buttons are down', () {
    final context = _PointerEventContext();
    final List<ui.PointerDataPacket> packets = recordPackets();

    rootElement.dispatchEvent(context.primaryDown(clientX: 10, clientY: 10));
    rootElement.dispatchEvent(context.primaryMove(clientX: 20, clientY: 10));
    packets.clear();

    // The browser takes the capture away while the button is still pressed,
    // e.g. because the page called `releasePointerCapture`. No `pointerup`
    // follows, so the press is cancelled.
    rootElement.dispatchEvent(
      pointerEvent('lostpointercapture', pointerId: 1, buttons: 1, clientX: 0, clientY: 0),
    );

    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.cancel));
    expect(packets[0].data[0].kind, equals(ui.PointerDeviceKind.mouse));
    expect(packets[0].data[0].buttons, equals(0));
    // The cancel is reported at the pointer's last known position, not at
    // the position carried by the `lostpointercapture` event.
    expect(packets[0].data[0].physicalX, equals(20 * dpi));
    expect(packets[0].data[0].physicalY, equals(10 * dpi));
    packets.clear();

    // The pressed buttons were reset, so a later move with the button still
    // reported as pressed is a hover, not a drag of the cancelled press.
    rootElement.dispatchEvent(context.primaryMove(clientX: 40, clientY: 10));
    expect(packets, hasLength(1));
    expect(packets[0].data, hasLength(1));
    expect(packets[0].data[0].change, equals(ui.PointerChange.hover));
    expect(packets[0].data[0].buttons, equals(0));
    packets.clear();

    // The release of the cancelled press is ignored.
    rootElement.dispatchEvent(context.primaryUp(clientX: 40, clientY: 10));
    expect(packets, isEmpty);
  });

  test('ignores lostpointercapture if pointerup already completed', () {
    final context = _PointerEventContext();
    final List<ui.PointerDataPacket> packets = recordPackets();

    rootElement.dispatchEvent(context.primaryDown(clientX: 10, clientY: 10));
    rootElement.dispatchEvent(context.primaryUp(clientX: 10, clientY: 10));
    expect(pointerChanges(packets), <ui.PointerChange>[
      ui.PointerChange.add,
      ui.PointerChange.down,
      ui.PointerChange.up,
    ]);
    packets.clear();

    // The browser releases the capture right after `pointerup`.
    rootElement.dispatchEvent(pointerEvent('lostpointercapture', pointerId: 1, buttons: 0));
    // Nor is there a press to cancel for a pointer the engine has never seen.
    rootElement.dispatchEvent(
      pointerEvent('lostpointercapture', pointerId: 9, pointerType: 'pen', buttons: 1),
    );

    expect(packets, isEmpty);
  });

  test('cancels a press of several buttons only once when pointer capture is lost', () {
    final context = _PointerEventContext();
    final List<ui.PointerDataPacket> packets = recordPackets();

    // A second button pressed while another is held comes as a `pointermove`.
    rootElement.dispatchEvent(context.mouseDown(button: 0, buttons: 1, clientX: 10, clientY: 10));
    rootElement.dispatchEvent(context.mouseMove(button: 2, buttons: 3, clientX: 10, clientY: 10));
    expect(_allPointerData(packets).last.buttons, equals(3));
    packets.clear();

    rootElement.dispatchEvent(pointerEvent('lostpointercapture', pointerId: 1, buttons: 3));
    expect(pointerChanges(packets), <ui.PointerChange>[ui.PointerChange.cancel]);
    expect(_allPointerData(packets).single.buttons, equals(0));
    packets.clear();

    // A repeated loss of capture and the release of the buttons are ignored.
    rootElement.dispatchEvent(pointerEvent('lostpointercapture', pointerId: 1, buttons: 3));
    rootElement.dispatchEvent(context.mouseUp(button: 2, buttons: 1, clientX: 10, clientY: 10));
    rootElement.dispatchEvent(context.mouseUp(button: 0, buttons: 0, clientX: 10, clientY: 10));
    expect(packets, isEmpty);
  });

  test('cancels and forgets only the touch whose pointer capture is lost', () {
    final context = _PointerEventContext();
    // Lets the iOS safety net for abandoned touches run on `touchend`.
    debugEmulateIosSafari = true;
    addTearDown(() {
      debugEmulateIosSafari = false;
    });
    final List<ui.PointerDataPacket> packets = recordPackets();

    context
        .multiTouchDown(const <_TouchDetails>[
          _TouchDetails(pointer: 2, clientX: 10, clientY: 10),
          _TouchDetails(pointer: 3, clientX: 50, clientY: 50),
        ])
        .forEach(rootElement.dispatchEvent);
    packets.clear();

    rootElement.dispatchEvent(
      pointerEvent('lostpointercapture', pointerId: 2, pointerType: 'touch', buttons: 1),
    );
    expect(pointerChanges(packets), <ui.PointerChange>[
      ui.PointerChange.cancel,
      ui.PointerChange.remove,
    ]);
    expect(pointerDevices(packets), <int>{2});
    packets.clear();

    // Touch 3 is still down until WebKit abandons it. Touch 2 is forgotten, so
    // it is neither cancelled again nor released.
    rootElement.dispatchEvent(_createTouchEvent('touchend', <int>[2, 3]));
    expect(pointerChanges(packets), <ui.PointerChange>[
      ui.PointerChange.cancel,
      ui.PointerChange.remove,
    ]);
    expect(pointerDevices(packets), <int>{3});
    packets.clear();
    context
        .multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 2, clientX: 10, clientY: 10)])
        .forEach(rootElement.dispatchEvent);
    expect(packets, isEmpty);
  }, skip: !_canConstructTouchEvents);

  test('does not cancel a press when platform view content loses pointer capture', () {
    final context = _PointerEventContext();
    final DomElement platformViewContent = createDomHTMLDivElement();
    view.dom.platformViewsHost.append(platformViewContent);
    addTearDown(() => platformViewContent.remove());
    final List<ui.PointerDataPacket> packets = recordPackets();

    platformViewContent.dispatchEvent(context.primaryDown(clientX: 10, clientY: 10));
    packets.clear();

    // The platform view moves the capture of its own pointer between its own
    // elements. That says nothing about the press, which is still held.
    platformViewContent.dispatchEvent(pointerEvent('lostpointercapture', pointerId: 1, buttons: 1));
    expect(packets, isEmpty);

    rootElement.dispatchEvent(context.primaryUp(clientX: 10, clientY: 10));
    expect(pointerChanges(packets), <ui.PointerChange>[ui.PointerChange.up]);
  });

  test('throws if browser does not support pointer events', () {
    expect(
      () => PointerBinding(view, detector: MockPointerSupportDetector(false)),
      throwsUnsupportedError,
    );
  });

  group('Listener', () {
    late DomElement eventTarget;
    late DomEvent expected;
    late bool handled;

    setUp(() {
      eventTarget = createDomElement('div');
      expected = createDomEvent('Event', 'custom-event');
      handled = false;
    });

    test('listeners can be registered', () {
      Listener.register(
        event: 'custom-event',
        target: eventTarget,
        handler: (DomEvent event) {
          expect(event, expected);
          handled = true;
        },
      );

      // Trigger the event...
      eventTarget.dispatchEvent(expected);
      expect(handled, isTrue);
    });

    test('listeners can be unregistered', () {
      final listener = Listener.register(
        event: 'custom-event',
        target: eventTarget,
        handler: (DomEvent event) {
          handled = true;
        },
      );
      listener.unregister();

      eventTarget.dispatchEvent(expected);
      expect(handled, isFalse);
    });

    test('listeners are registered only once', () {
      var timesHandled = 0;
      Listener.register(
        event: 'custom-event',
        target: eventTarget,
        handler: (event) {
          timesHandled++;
        },
      );
      eventTarget.dispatchEvent(expected);
      expect(timesHandled, 1, reason: 'The handler ran multiple times for a single event.');
    });
  });

  group('ClickDebouncer', () {
    _testClickDebouncer(getBinding: () => instance);
  });

  group('iOS Safari touch gesture focus tracking (issue #197795)', () {
    late EngineFlutterView iosView;
    late DomElement iosHost;
    final context = _PointerEventContext();

    DomPointerEvent touchEvent(
      String type, {
      required int pointerId,
      required bool isPrimary,
      int buttons = 1,
    }) {
      return createDomPointerEvent(type, <String, Object>{
        'bubbles': true,
        'pointerId': pointerId,
        'button': 0,
        'buttons': type == 'pointerup' ? 0 : buttons,
        'clientX': 0,
        'clientY': 0,
        'pointerType': 'touch',
        'isPrimary': isPrimary,
      });
    }

    setUp(() {
      debugEmulateIosSafari = true;
      textEditing.debugDocumentHasFocusOverride = false;
      iosHost = createDomHTMLDivElement();
      domDocument.body!.append(iosHost);
      iosView = EngineFlutterView(EnginePlatformDispatcher.instance, iosHost);
      EnginePlatformDispatcher.instance.viewManager.registerView(iosView);
    });

    tearDown(() {
      EnginePlatformDispatcher.instance.viewManager.unregisterView(iosView.viewId);
      iosView.dispose();
      iosHost.remove();
      domDocument.dispatchEvent(createDomPointerEvent('pointerdown'));
      PointerBinding.debugResetGlobalState();
      textEditing.debugDocumentHasFocusOverride = null;
      debugEmulateIosSafari = false;
      EngineSemantics.instance.semanticsEnabled = false;
    });

    test('records document.hasFocus() at pointerup before framework callback', () {
      var sawUnfocusedRelease = false;
      ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
        if (packet.data.any((ui.PointerData d) => d.change == ui.PointerChange.up)) {
          sawUnfocusedRelease = textEditing.debugIosTouchGestureViewId == iosView.viewId;
          // Flip focus during framework handling; the release sample must keep it tracked.
          textEditing.debugDocumentHasFocusOverride = true;
        }
      };

      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 7, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, isNull);

      iosView.dom.rootElement.dispatchEvent(touchEvent('pointerup', pointerId: 7, isPrimary: true));
      expect(sawUnfocusedRelease, isTrue);
      expect(textEditing.debugIosTouchGestureViewId, iosView.viewId);

      // A focused release clears the candidate immediately before framework handling.
      var sawClearedGesture = false;
      ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
        if (packet.data.any((ui.PointerData d) => d.change == ui.PointerChange.up)) {
          sawClearedGesture = textEditing.debugIosTouchGestureViewId == null;
          textEditing.debugDocumentHasFocusOverride = false;
        }
      };
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 8, isPrimary: true),
      );
      iosView.dom.rootElement.dispatchEvent(touchEvent('pointerup', pointerId: 8, isPrimary: true));
      expect(sawClearedGesture, isTrue);
      expect(textEditing.debugIosTouchGestureViewId, isNull);
    });

    test('ignores mouse, pen, platform views, multi-touch, and semantics mode', () {
      iosView.dom.rootElement.dispatchEvent(context.mouseDown(clientX: 1, clientY: 1));
      iosView.dom.rootElement.dispatchEvent(context.mouseUp(clientX: 1, clientY: 1));
      expect(textEditing.debugIosTouchGestureViewId, isNull);

      iosView.dom.rootElement.dispatchEvent(context.stylusTouchDown(clientX: 1, clientY: 1));
      iosView.dom.rootElement.dispatchEvent(context.stylusTouchUp(clientX: 1, clientY: 1));
      expect(textEditing.debugIosTouchGestureViewId, isNull);

      final DomElement platformView = createDomElement('flt-platform-view');
      iosView.dom.platformViewsHost.append(platformView);
      platformView.dispatchEvent(touchEvent('pointerdown', pointerId: 9, isPrimary: true));
      platformView.dispatchEvent(touchEvent('pointerup', pointerId: 9, isPrimary: true));
      expect(textEditing.debugIosTouchGestureViewId, isNull);
      platformView.remove();

      // Multi-touch cancels single-tap tracking.
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 10, isPrimary: true),
      );
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 11, isPrimary: false),
      );
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 11, isPrimary: false),
      );
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 10, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, isNull);

      // Semantics mode disables tracking.
      EngineSemantics.instance.semanticsEnabled = true;
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 12, isPrimary: true),
      );
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 12, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, isNull);

      // Enabling semantics mid-tap still lets a subsequent pointerdown clear
      // the in-flight candidate instead of stranding it.
      EngineSemantics.instance.semanticsEnabled = false;
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 13, isPrimary: true),
      );
      EngineSemantics.instance.semanticsEnabled = true;
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 14, isPrimary: false),
      );
      EngineSemantics.instance.semanticsEnabled = false;
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 14, isPrimary: false),
      );
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 13, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, isNull);
    });

    test(
      'cancels on pointercancel, lostpointercapture, and view dispose, and ignores untrusted click',
      () {
        iosView.dom.rootElement.dispatchEvent(
          touchEvent('pointerdown', pointerId: 15, isPrimary: true),
        );
        iosView.dom.rootElement.dispatchEvent(
          touchEvent('pointercancel', pointerId: 15, isPrimary: true, buttons: 0),
        );
        iosView.dom.rootElement.dispatchEvent(
          touchEvent('pointerup', pointerId: 15, isPrimary: true),
        );
        expect(textEditing.debugIosTouchGestureViewId, isNull);

        iosView.dom.rootElement.dispatchEvent(
          touchEvent('pointerdown', pointerId: 17, isPrimary: true),
        );
        iosView.dom.rootElement.dispatchEvent(
          touchEvent('lostpointercapture', pointerId: 17, isPrimary: true),
        );
        iosView.dom.rootElement.dispatchEvent(
          touchEvent('pointerup', pointerId: 17, isPrimary: true),
        );
        expect(textEditing.debugIosTouchGestureViewId, isNull);

        iosView.dom.rootElement.dispatchEvent(
          touchEvent('pointerdown', pointerId: 16, isPrimary: true),
        );
        iosView.dom.rootElement.dispatchEvent(
          touchEvent('pointerup', pointerId: 16, isPrimary: true),
        );
        expect(textEditing.debugIosTouchGestureViewId, iosView.viewId);

        // DOM-dispatched click has isTrusted == false and must be ignored.
        iosView.dom.rootElement.dispatchEvent(createDomEvent('MouseEvent', 'click'));
        expect(textEditing.debugIosTouchGestureViewId, iosView.viewId);

        iosView.dispose();
        expect(textEditing.debugIosTouchGestureViewId, isNull);
      },
    );

    test('cancels candidate on abandoned touch reconciliation', () {
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 18, isPrimary: true),
      );
      iosView.dom.rootElement.dispatchEvent(_createTouchEvent('touchend', <int>[18]));
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 18, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, isNull);
    }, skip: !_canConstructTouchEvents);

    test('cancels pending unfocused gesture on external pointerdown', () {
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 18, isPrimary: true),
      );
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 18, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, iosView.viewId);

      final DomElement outside = createDomHTMLDivElement();
      domDocument.body!.append(outside);
      addTearDown(() => outside.remove());
      outside.dispatchEvent(touchEvent('pointerdown', pointerId: 19, isPrimary: true));
      expect(textEditing.debugIosTouchGestureViewId, isNull);
    });

    test('isolates multi-view pointerup and rejects cross-view secondary touch', () {
      final DomElement otherHost = createDomHTMLDivElement();
      domDocument.body!.append(otherHost);
      final otherView = EngineFlutterView(EnginePlatformDispatcher.instance, otherHost);
      EnginePlatformDispatcher.instance.viewManager.registerView(otherView);
      addTearDown(() {
        EnginePlatformDispatcher.instance.viewManager.unregisterView(otherView.viewId);
        otherView.dispose();
        otherHost.remove();
      });

      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 20, isPrimary: true),
      );
      // Dispatching pointerup on the second view must not release the first.
      otherView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 20, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, isNull);

      // A secondary touch in the second view while finger 20 is down in the
      // first view disqualifies single-touch handling across both views.
      otherView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 21, isPrimary: false),
      );
      otherView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 21, isPrimary: false),
      );
      expect(textEditing.debugIosTouchGestureViewId, isNull);
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 20, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, isNull);

      // A lost terminal event on an earlier view must not poison a subsequent
      // primary touch in another view.
      iosView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 22, isPrimary: true),
      );
      otherView.dom.rootElement.dispatchEvent(
        touchEvent('pointerdown', pointerId: 23, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, isNull);
      otherView.dom.rootElement.dispatchEvent(
        touchEvent('pointerup', pointerId: 23, isPrimary: true),
      );
      expect(textEditing.debugIosTouchGestureViewId, otherView.viewId);
    });
  });
}

typedef CapturedSemanticsEvent = ({ui.SemanticsAction type, int nodeId});

void _testClickDebouncer({required PointerBinding Function() getBinding}) {
  final testTime = DateTime(2018, 12, 17);
  late List<ui.PointerChange> pointerPackets;
  late List<CapturedSemanticsEvent> semanticsActions;
  late _PointerEventContext context;
  late PointerBinding binding;

  Future<void> nextEventLoop() {
    return Future.delayed(Duration.zero);
  }

  // Mouse clicks are forwarded to the framework as pointer events rather than
  // as `SemanticsAction.tap`, so tests that exercise the semantics action use
  // touch, like an assistive technology would.
  DomEvent touchDown() =>
      context.multiTouchDown(const <_TouchDetails>[_TouchDetails(pointer: 1)])[0];
  DomEvent touchUp() => context.multiTouchUp(const <_TouchDetails>[_TouchDetails(pointer: 1)])[0];

  void testWithSemantics(
    String description,
    Future<void> Function() body, {
    Object? skip,
    @doNotSubmit bool solo = false,
  }) {
    test(
      description,
      () async {
        EngineSemantics.instance
          ..debugOverrideTimestampFunction(() => testTime)
          ..semanticsEnabled = true;
        await body();
        EngineSemantics.instance.semanticsEnabled = false;
      },
      skip: skip,
      solo: solo, // ignore: invalid_use_of_do_not_submit_member
    );
  }

  setUp(() {
    context = _PointerEventContext();
    pointerPackets = <ui.PointerChange>[];
    semanticsActions = <CapturedSemanticsEvent>[];
    ui.PlatformDispatcher.instance.onPointerDataPacket = (ui.PointerDataPacket packet) {
      for (final ui.PointerData data in packet.data) {
        pointerPackets.add(data.change);
      }
    };
    EnginePlatformDispatcher.instance.onSemanticsActionEvent = (ui.SemanticsActionEvent event) {
      semanticsActions.add((type: event.type, nodeId: event.nodeId));
    };
    binding = getBinding();
  });

  test('Forwards to framework when semantics is off', () {
    expect(EnginePlatformDispatcher.instance.semanticsEnabled, false);
    expect(PointerBinding.clickDebouncer.isDebouncing, false);
    binding.rootElement.dispatchEvent(context.primaryDown());
    expect(pointerPackets, <ui.PointerChange>[ui.PointerChange.add, ui.PointerChange.down]);
    expect(PointerBinding.clickDebouncer.isDebouncing, false);
    expect(semanticsActions, isEmpty);
  });

  testWithSemantics('Forwards to framework when not debouncing', () async {
    expect(EnginePlatformDispatcher.instance.semanticsEnabled, true);
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    // This test DOM element is missing the `flt-tappable` attribute on purpose
    // so that the debouncer does not debounce events and simply lets
    // everything through.
    final DomElement testElement = createDomElement('flt-semantics');
    view.dom.semanticsHost.appendChild(testElement);

    testElement.dispatchEvent(context.primaryDown());
    await nextEventLoop();
    testElement.dispatchEvent(context.primaryUp());
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    expect(pointerPackets, <ui.PointerChange>[
      ui.PointerChange.add,
      ui.PointerChange.down,
      ui.PointerChange.up,
    ]);
    expect(semanticsActions, isEmpty);
  });

  testWithSemantics('Does not start debouncing if reset before scheduled execution', () async {
    expect(EnginePlatformDispatcher.instance.semanticsEnabled, isTrue);
    expect(PointerBinding.clickDebouncer.isDebouncing, isFalse);
    expect(PointerBinding.clickDebouncer.debugState, isNull);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);

    // 1. Trigger _maybeStartDebouncing, which sets _isDebouncing = true and schedules _doStartDebouncing.
    testElement.dispatchEvent(context.primaryDown());

    // At this point, debouncing has been scheduled but hasn't started yet.
    expect(PointerBinding.clickDebouncer.isDebouncing, isTrue);
    expect(PointerBinding.clickDebouncer.debugState, isNotNull);
    expect(PointerBinding.clickDebouncer.debugState!.started, isFalse);

    // 2. Simulate a scenario where reset() is called before _doStartDebouncing gets a chance to run.
    // This could happen due to a hot restart or other lifecycle events.
    PointerBinding.clickDebouncer.reset();

    // After reset(), _isDebouncing should be false and _state should still be null.
    expect(PointerBinding.clickDebouncer.isDebouncing, isFalse);
    expect(PointerBinding.clickDebouncer.debugState, isNull);

    // 3. Allow the scheduled _doStartDebouncing to run. With the fix, it should now check
    // `!isDebouncing` and return early.
    await nextEventLoop();

    // Verify that _doStartDebouncing did not proceed to set _state or create a Timer.
    expect(PointerBinding.clickDebouncer.isDebouncing, isFalse);
    expect(PointerBinding.clickDebouncer.debugState, isNull);

    // Ensure no events were sent to the framework as debouncing was effectively cancelled.
    expect(pointerPackets, isEmpty);
    expect(semanticsActions, isEmpty);
  });

  testWithSemantics('Starts debouncing after event loop', () async {
    expect(EnginePlatformDispatcher.instance.semanticsEnabled, isTrue);
    expect(PointerBinding.clickDebouncer.isDebouncing, isFalse);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);

    testElement.dispatchEvent(touchDown());
    // ClickDebouncer does not start debouncing right away.
    expect(PointerBinding.clickDebouncer.isDebouncing, isTrue);
    expect(PointerBinding.clickDebouncer.debugState, isNotNull);
    expect(PointerBinding.clickDebouncer.debugState!.started, isFalse);
    // Instead, it waits until the end of the event loop.
    await nextEventLoop();
    expect(PointerBinding.clickDebouncer.isDebouncing, isTrue);
    expect(PointerBinding.clickDebouncer.debugState, isNotNull);
    expect(PointerBinding.clickDebouncer.debugState!.started, isTrue);

    final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
      'clientX': testElement.getBoundingClientRect().x,
      'clientY': testElement.getBoundingClientRect().y,
    });

    PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, true);
    expect(pointerPackets, isEmpty);
    expect(semanticsActions, <CapturedSemanticsEvent>[(type: ui.SemanticsAction.tap, nodeId: 42)]);
  });

  testWithSemantics('Does not throw when multiple events in the same event loop', () async {
    expect(EnginePlatformDispatcher.instance.semanticsEnabled, isTrue);
    expect(PointerBinding.clickDebouncer.isDebouncing, isFalse);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);

    // A `pointerdown` kicks off the debouncing process.
    testElement.dispatchEvent(touchDown());
    expect(PointerBinding.clickDebouncer.isDebouncing, isTrue);
    expect(PointerBinding.clickDebouncer.debugState, isNotNull);
    expect(PointerBinding.clickDebouncer.debugState!.queue, hasLength(1));

    // A `pointerup` in the same event loop should not throw.
    expect(() => testElement.dispatchEvent(touchUp()), returnsNormally);
    expect(PointerBinding.clickDebouncer.isDebouncing, isTrue);
    expect(PointerBinding.clickDebouncer.debugState, isNotNull);
    expect(PointerBinding.clickDebouncer.debugState!.queue, hasLength(2));

    // A `click` in the same event loop should cancel debouncing.
    final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
      'clientX': testElement.getBoundingClientRect().x,
      'clientY': testElement.getBoundingClientRect().y,
    });
    expect(
      () => PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, true),
      returnsNormally,
    );
    expect(PointerBinding.clickDebouncer.isDebouncing, isFalse);
    expect(PointerBinding.clickDebouncer.debugState, isNull);

    // The click was sent as a semantics tap.
    expect(pointerPackets, isEmpty);
    expect(semanticsActions, <CapturedSemanticsEvent>[(type: ui.SemanticsAction.tap, nodeId: 42)]);

    // After the event loop, there should be nothing.
    await nextEventLoop();
    expect(PointerBinding.clickDebouncer.isDebouncing, isFalse);
    expect(PointerBinding.clickDebouncer.debugState, isNull);
  });

  testWithSemantics('Accumulates pointer events starting from pointerdown', () async {
    expect(EnginePlatformDispatcher.instance.semanticsEnabled, true);
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);

    testElement.dispatchEvent(context.primaryDown());
    expect(
      reason: 'Should start debouncing at first pointerdown',
      PointerBinding.clickDebouncer.isDebouncing,
      true,
    );

    await nextEventLoop();
    testElement.dispatchEvent(context.primaryUp());
    expect(
      reason: 'Should still be debouncing after pointerup',
      PointerBinding.clickDebouncer.isDebouncing,
      true,
    );

    expect(
      reason: 'Events are withheld from the framework while debouncing',
      pointerPackets,
      <ui.PointerChange>[],
    );
    expect(PointerBinding.clickDebouncer.debugState!.target, testElement);
    expect(PointerBinding.clickDebouncer.debugState!.timer.isActive, isTrue);
    expect(
      PointerBinding.clickDebouncer.debugState!.queue.map<String>((QueuedEvent e) => e.event.type),
      <String>['pointerdown', 'pointerup'],
    );

    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(
      reason: 'Should stop debouncing after timer expires.',
      PointerBinding.clickDebouncer.isDebouncing,
      false,
    );
    expect(
      reason: 'Queued up events should be flushed to the framework.',
      pointerPackets,
      <ui.PointerChange>[ui.PointerChange.add, ui.PointerChange.down, ui.PointerChange.up],
    );
    expect(semanticsActions, isEmpty);
  });

  testWithSemantics('Flushes events to framework when target changes', () async {
    expect(EnginePlatformDispatcher.instance.semanticsEnabled, true);
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);

    testElement.dispatchEvent(context.primaryDown());
    expect(
      reason: 'Should start debouncing at first pointerdown',
      PointerBinding.clickDebouncer.isDebouncing,
      true,
    );

    await nextEventLoop();
    final DomElement newTarget = createDomElement('flt-semantics');
    newTarget.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(newTarget);
    newTarget.dispatchEvent(context.primaryUp());

    expect(
      reason: 'Should stop debouncing when target changes.',
      PointerBinding.clickDebouncer.isDebouncing,
      false,
    );
    expect(
      reason: 'The state should be cleaned up after stopping debouncing.',
      PointerBinding.clickDebouncer.debugState,
      isNull,
    );
    expect(
      reason: 'Queued up events should be flushed to the framework.',
      pointerPackets,
      <ui.PointerChange>[ui.PointerChange.add, ui.PointerChange.down, ui.PointerChange.up],
    );
    expect(semanticsActions, isEmpty);
  });

  testWithSemantics('Forwards click to framework when not debouncing but listening', () async {
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);

    final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
      'clientX': testElement.getBoundingClientRect().x,
      'clientY': testElement.getBoundingClientRect().y,
    });

    PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, true);
    expect(PointerBinding.clickDebouncer.isDebouncing, false);
    expect(pointerPackets, isEmpty);
    expect(semanticsActions, <CapturedSemanticsEvent>[(type: ui.SemanticsAction.tap, nodeId: 42)]);
  });

  testWithSemantics('Forwards click to framework when debouncing and listening', () async {
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);
    testElement.dispatchEvent(touchDown());
    expect(PointerBinding.clickDebouncer.isDebouncing, true);

    await nextEventLoop();
    final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
      'clientX': testElement.getBoundingClientRect().x,
      'clientY': testElement.getBoundingClientRect().y,
    });

    PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, true);
    expect(pointerPackets, isEmpty);
    expect(semanticsActions, <CapturedSemanticsEvent>[(type: ui.SemanticsAction.tap, nodeId: 42)]);
  });

  // Regression test for https://github.com/flutter/flutter/issues/188859
  //
  // A `SemanticsAction.tap` carries no position and no device kind, so the
  // framework has to synthesize the tap at the center of the semantics node.
  // Mouse clicks come with pointer events that describe the interaction
  // precisely, so those are flushed to the framework instead.
  testWithSemantics('Flushes pointer events instead of tap action for mouse clicks', () async {
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);
    testElement.dispatchEvent(context.primaryDown());
    expect(PointerBinding.clickDebouncer.isDebouncing, true);

    await nextEventLoop();
    testElement.dispatchEvent(context.primaryUp());
    expect(
      reason: 'Events are withheld from the framework while debouncing',
      pointerPackets,
      isEmpty,
    );

    final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
      'clientX': testElement.getBoundingClientRect().x,
      'clientY': testElement.getBoundingClientRect().y,
    });
    PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, true);

    expect(PointerBinding.clickDebouncer.isDebouncing, false);
    expect(pointerPackets, <ui.PointerChange>[
      ui.PointerChange.add,
      ui.PointerChange.down,
      ui.PointerChange.up,
    ]);
    expect(semanticsActions, isEmpty);
  });

  // Chrome turns screen reader activation into mouse pointer events and a click
  // at the center of the element, all dispatched in a single task. Those must
  // keep producing `SemanticsAction.tap`, otherwise nodes that only handle the
  // semantics action, such as `Semantics(onTap: ...)`, stop responding.
  testWithSemantics('Forwards tap action for mouse clicks within a single task', () async {
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);
    testElement.dispatchEvent(context.primaryDown());
    testElement.dispatchEvent(context.primaryUp());
    expect(PointerBinding.clickDebouncer.isDebouncing, true);

    final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
      'clientX': testElement.getBoundingClientRect().x,
      'clientY': testElement.getBoundingClientRect().y,
    });
    PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, true);

    expect(PointerBinding.clickDebouncer.isDebouncing, false);
    expect(pointerPackets, isEmpty);
    expect(semanticsActions, <CapturedSemanticsEvent>[(type: ui.SemanticsAction.tap, nodeId: 42)]);
  });

  testWithSemantics('Dedupes click if debouncing but not listening', () async {
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);
    testElement.dispatchEvent(context.primaryDown());
    expect(PointerBinding.clickDebouncer.isDebouncing, true);

    await nextEventLoop();
    final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
      'clientX': testElement.getBoundingClientRect().x,
      'clientY': testElement.getBoundingClientRect().y,
    });

    PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, false);
    expect(
      reason:
          'When tappable declares that it is not listening to click events '
          'the debouncer flushes the pointer events to the framework and '
          'lets it sort it out.',
      pointerPackets,
      <ui.PointerChange>[ui.PointerChange.add, ui.PointerChange.down],
    );
    expect(semanticsActions, isEmpty);
  });

  testWithSemantics('Dedupes click if pointer down/up flushed recently', () async {
    expect(EnginePlatformDispatcher.instance.semanticsEnabled, true);
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);

    testElement.dispatchEvent(context.primaryDown());

    // Simulate the user holding the pointer down for some time before releasing,
    // such that the pointerup event happens close to timer expiration. This
    // will create the situation that the click event arrives just after the
    // pointerup is flushed. Forwarding the click to the framework would look
    // like a double-click, so the click event is deduped.
    await Future<void>.delayed(const Duration(milliseconds: 190));

    testElement.dispatchEvent(context.primaryUp());
    expect(PointerBinding.clickDebouncer.isDebouncing, true);
    expect(reason: 'Timer has not expired yet', pointerPackets, isEmpty);

    // Wait for the timer to expire to make sure pointer events are flushed.
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(
      reason:
          'Queued up events should be flushed to the framework because the '
          'time expired before the click event arrived.',
      pointerPackets,
      <ui.PointerChange>[ui.PointerChange.add, ui.PointerChange.down, ui.PointerChange.up],
    );

    final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
      'clientX': testElement.getBoundingClientRect().x,
      'clientY': testElement.getBoundingClientRect().y,
    });
    PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, true);

    expect(reason: 'Because the DOM click event was deduped.', semanticsActions, isEmpty);
    // TODO(yjbanov): https://github.com/flutter/flutter/issues/142991.
  }, skip: ui_web.browser.operatingSystem == ui_web.OperatingSystem.windows);

  // Regression test for https://github.com/flutter/flutter/issues/147050
  //
  // This test emulates a long-press. Start with a "pointerdown" followed by no
  // activity long enough that the debounce timer expires and the state of the
  // ClickDebouncer is reset back to idle. Then a "pointerup" arrives seemingly
  // standalone. Since no gesture is being debounced, the debouncer simply
  // forwards it to the framework. However, "pointerup" will be immediately
  // followed by a "click". Since we sent the "pointerdown" and "pointerup" to
  // the framework already, the framework registered a tap. Forwarding the
  // "click" would lead to a double-tap. This was the bug.
  testWithSemantics('Dedupes click if pointer up happened recently without debouncing', () async {
    expect(EnginePlatformDispatcher.instance.semanticsEnabled, true);
    expect(PointerBinding.clickDebouncer.isDebouncing, false);

    final DomElement testElement = createDomElement('flt-semantics');
    testElement.setAttribute('flt-tappable', '');
    view.dom.semanticsHost.appendChild(testElement);

    // Begin a long-press with a "pointerdown".
    testElement.dispatchEvent(context.primaryDown());

    // Expire the timer causing the debouncer to reset itself.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(
      reason: '"pointerdown" should be flushed when the timer expires.',
      pointerPackets,
      <ui.PointerChange>[ui.PointerChange.add, ui.PointerChange.down],
    );
    pointerPackets.clear();

    // Send a "pointerup" while the debouncer is not debouncing anything.
    testElement.dispatchEvent(context.primaryUp());

    // A standalone "pointerup" should not start debouncing anything.
    expect(PointerBinding.clickDebouncer.isDebouncing, isFalse);
    expect(
      reason: 'The "pointerup" should be forwarded to the framework immediately',
      pointerPackets,
      <ui.PointerChange>[ui.PointerChange.up],
    );

    // Use a delay that's short enough for the click to be deduped.
    await Future<void>.delayed(const Duration(milliseconds: 10));

    final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
      'clientX': testElement.getBoundingClientRect().x,
      'clientY': testElement.getBoundingClientRect().y,
    });
    PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, true);

    expect(reason: 'Because the DOM click event was deduped.', semanticsActions, isEmpty);
    // TODO(yjbanov): https://github.com/flutter/flutter/issues/142991.
  }, skip: ui_web.browser.operatingSystem == ui_web.OperatingSystem.windows);

  testWithSemantics(
    'Forwards click if enough time passed after the last flushed pointerup',
    () async {
      expect(EnginePlatformDispatcher.instance.semanticsEnabled, true);
      expect(PointerBinding.clickDebouncer.isDebouncing, false);

      final DomElement testElement = createDomElement('flt-semantics');
      testElement.setAttribute('flt-tappable', '');
      view.dom.semanticsHost.appendChild(testElement);

      testElement.dispatchEvent(context.primaryDown());

      // Simulate the user holding the pointer down for some time before releasing,
      // such that the pointerup event happens close to timer expiration. This
      // makes it possible for the click to arrive early. However, this test in
      // particular will delay the click to check that the delay is checked
      // correctly. The inverse situation was already tested in the previous test.
      await Future<void>.delayed(const Duration(milliseconds: 190));

      testElement.dispatchEvent(context.primaryUp());
      expect(PointerBinding.clickDebouncer.isDebouncing, true);
      expect(reason: 'Timer has not expired yet', pointerPackets, isEmpty);

      // Wait for the timer to expire to make sure pointer events are flushed.
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(
        reason:
            'Queued up events should be flushed to the framework because the '
            'time expired before the click event arrived.',
        pointerPackets,
        <ui.PointerChange>[ui.PointerChange.add, ui.PointerChange.down, ui.PointerChange.up],
      );

      final DomEvent click = createDomMouseEvent('click', <Object?, Object?>{
        'clientX': testElement.getBoundingClientRect().x,
        'clientY': testElement.getBoundingClientRect().y,
      });
      PointerBinding.clickDebouncer.onClick(click, view.viewId, 42, true);

      expect(
        reason:
            'The DOM click should still be sent to the framework because it '
            'happened far enough from the last pointerup that it is unlikely '
            'to be a duplicate.',
        semanticsActions,
        <CapturedSemanticsEvent>[(type: ui.SemanticsAction.tap, nodeId: 42)],
      );
    },
  );
}

class MockSafariPointerEventWorkaround implements SafariPointerEventWorkaround {
  bool workAroundInvoked = false;

  @override
  void workAroundMissingPointerEvents() {
    workAroundInvoked = true;
  }

  @override
  void dispose() {}
}

abstract class _BasicEventContext {
  String get name;

  // Accepted modifier keys are 'Alt', 'Control', 'Meta' and 'Shift'.
  // https://www.w3.org/TR/uievents-key/#keys-modifier defines more modifiers,
  // but only the four main modifiers could be set from MouseEvent, PointerEvent
  // and TouchEvent constructors.
  bool altPressed = false;
  bool ctrlPressed = false;
  bool metaPressed = false;
  bool shiftPressed = false;

  // Generate an event that is:
  //
  //  * For mouse, a left click
  //  * For touch, a touch down
  DomEvent primaryDown({double clientX, double clientY});

  // Generate an event that is:
  //
  //  * For mouse, a drag with LMB down
  //  * For touch, a touch drag
  DomEvent primaryMove({double clientX, double clientY});

  // Generate an event that is:
  //
  //  * For mouse, release LMB
  //  * For touch, a touch up
  DomEvent primaryUp({double clientX, double clientY});

  void pressAllModifiers() {
    altPressed = true;
    ctrlPressed = true;
    metaPressed = true;
    shiftPressed = true;
  }

  void unpressAllModifiers() {
    altPressed = false;
    ctrlPressed = false;
    metaPressed = false;
    shiftPressed = false;
  }
}

mixin _ButtonedEventMixin on _BasicEventContext {
  // Generate an event that is a mouse down with the specific buttons.
  DomEvent mouseDown({double? clientX, double? clientY, int? button, int? buttons});

  // Generate an event that is a mouse drag with the specific buttons, or button
  // changes during the drag.
  //
  // If there is no button change, assign `button` with _kNoButtonChange.
  DomEvent mouseMove({double? clientX, double? clientY, required int button, required int buttons});

  // Generate an event that moves the mouse outside of the tracked area.
  DomEvent mouseLeave({double? clientX, double? clientY, required int buttons});

  // Generate an event that releases all mouse buttons.
  DomEvent mouseUp({double? clientX, double? clientY, int? button, int? buttons});

  DomEvent hover({double? clientX, double? clientY}) {
    return mouseMove(buttons: 0, button: _kNoButtonChange, clientX: clientX, clientY: clientY);
  }

  @override
  DomEvent primaryDown({double? clientX, double? clientY}) {
    return mouseDown(buttons: 1, button: 0, clientX: clientX, clientY: clientY);
  }

  @override
  DomEvent primaryMove({double? clientX, double? clientY}) {
    return mouseMove(buttons: 1, button: _kNoButtonChange, clientX: clientX, clientY: clientY);
  }

  @override
  DomEvent primaryUp({double? clientX, double? clientY}) {
    return mouseUp(button: 0, clientX: clientX, clientY: clientY);
  }

  /// Creates a synthetic DOM `WheelEvent` for testing. It inherits from DOM
  /// `MouseEvent` and `Event` classes.
  /// See MDN: https://developer.mozilla.org/en-US/docs/Web/API/WheelEvent
  ///
  /// [buttons] is a bitmask of pressed mouse buttons (0 = none, 1 = primary,
  /// 2 = secondary). See MDN: https://developer.mozilla.org/en-US/docs/Web/API/MouseEvent/buttons
  ///
  /// [clientX] and [clientY] are the pointer position in CSS pixels relative
  /// to the viewport. See MDN: https://developer.mozilla.org/en-US/docs/Web/API/MouseEvent/clientX
  ///
  /// [deltaX] and [deltaY] are the horizontal and vertical scroll distances in
  /// pixels (positive = right/down). See MDN: https://developer.mozilla.org/en-US/docs/Web/API/WheelEvent/deltaX
  ///
  /// [wheelDeltaX] and [wheelDeltaY] are the legacy equivalents of [deltaX]
  /// and [deltaY] with opposite sign, only available in Chromium-based browsers
  /// (absent in Firefox).
  ///
  /// [timeStamp] overrides the browser-assigned event time in milliseconds.
  /// It must be set via a property descriptor because it cannot be passed
  /// through the constructor. See MDN: https://developer.mozilla.org/en-US/docs/Web/API/Event/timeStamp
  ///
  /// [ctrlKey] signals a pinch-to-zoom gesture. The browser sets this even when
  /// "Ctrl" is not physically held. Flutter uses it to emit
  /// [ui.PointerSignalKind.scale] instead of [ui.PointerSignalKind.scroll],
  /// unless the physical "Ctrl" key is also down.
  /// See MDN: https://developer.mozilla.org/en-US/docs/Web/API/MouseEvent/ctrlKey
  ///
  /// [shiftKey] emulates a left or right "Shift" key press.
  /// See MDN: https://developer.mozilla.org/en-US/docs/Web/API/MouseEvent/shiftKey
  DomEvent wheel({
    required int? buttons,
    required double? clientX,
    required double? clientY,
    required double? deltaX,
    required double? deltaY,
    double? wheelDeltaX,
    double? wheelDeltaY,
    int? timeStamp,
    bool ctrlKey = false,
    bool shiftKey = false,
  }) {
    final DomEvent event = createDomWheelEvent('wheel', <String, Object>{
      'buttons': ?buttons,
      'clientX': ?clientX,
      'clientY': ?clientY,
      'deltaX': ?deltaX,
      'deltaY': ?deltaY,
      'wheelDeltaX': ?wheelDeltaX,
      'wheelDeltaY': ?wheelDeltaY,
      'ctrlKey': ctrlKey,
      'shiftKey': shiftKey,
      'cancelable': true,
      'bubbles': true,
      'composed': true,
    });
    // timeStamp can't be set in the constructor, need to override the getter.
    if (timeStamp != null) {
      objectConstructor.defineProperty(
        event,
        'timeStamp',
        DomPropertyDataDescriptor(value: timeStamp, configurable: true),
      );
    }
    return event;
  }
}

class _TouchDetails {
  const _TouchDetails({this.pointer, this.clientX, this.clientY, this.coalescedEvents});

  final int? pointer;
  final double? clientX;
  final double? clientY;

  final List<_CoalescedTouchDetails>? coalescedEvents;
}

class _CoalescedTouchDetails {
  const _CoalescedTouchDetails({this.pointer, this.clientX, this.clientY});

  final int? pointer;
  final double? clientX;
  final double? clientY;
}

mixin _MultiPointerEventMixin on _BasicEventContext {
  List<DomEvent> multiTouchDown(List<_TouchDetails> touches);
  List<DomEvent> multiTouchMove(List<_TouchDetails> touches);
  List<DomEvent> multiTouchUp(List<_TouchDetails> touches);
  List<DomEvent> multiTouchCancel(List<_TouchDetails> touches);

  @override
  DomEvent primaryDown({double? clientX, double? clientY}) {
    return multiTouchDown(<_TouchDetails>[
      _TouchDetails(pointer: 1, clientX: clientX, clientY: clientY),
    ])[0];
  }

  @override
  DomEvent primaryMove({double? clientX, double? clientY}) {
    return multiTouchMove(<_TouchDetails>[
      _TouchDetails(pointer: 1, clientX: clientX, clientY: clientY),
    ])[0];
  }

  @override
  DomEvent primaryUp({double? clientX, double? clientY}) {
    return multiTouchUp(<_TouchDetails>[
      _TouchDetails(pointer: 1, clientX: clientX, clientY: clientY),
    ])[0];
  }
}

// A test context for `_PointerAdapter`, including its name, and how to generate
// events.
//
// For the difference between MouseEvent and PointerEvent, see _MouseAdapter.
class _PointerEventContext extends _BasicEventContext
    with _ButtonedEventMixin
    implements _MultiPointerEventMixin {
  @override
  String get name => 'PointerAdapter';

  @override
  List<DomEvent> multiTouchDown(List<_TouchDetails> touches) {
    assert(
      touches.every((_TouchDetails details) => details.coalescedEvents == null),
      'Coalesced events are not allowed for pointerdown events.',
    );
    return touches
        .map(
          (_TouchDetails details) => _downWithFullDetails(
            pointer: details.pointer,
            buttons: 1,
            button: 0,
            clientX: details.clientX,
            clientY: details.clientY,
            pointerType: 'touch',
          ),
        )
        .toList();
  }

  @override
  DomEvent mouseDown({
    double? clientX,
    double? clientY,
    int? button,
    int? buttons,
    int? pointerId = 1,
  }) {
    return _downWithFullDetails(
      pointer: pointerId,
      buttons: buttons,
      button: button,
      clientX: clientX,
      clientY: clientY,
      pointerType: 'mouse',
    );
  }

  DomEvent _downWithFullDetails({
    double? clientX,
    double? clientY,
    int? button,
    int? buttons,
    int? pointer,
    String? pointerType,
  }) {
    return createDomPointerEvent('pointerdown', <String, dynamic>{
      'bubbles': true,
      'pointerId': pointer,
      'button': button,
      'buttons': buttons,
      'clientX': clientX,
      'clientY': clientY,
      'pointerType': pointerType,
      'altKey': altPressed,
      'ctrlKey': ctrlPressed,
      'metaKey': metaPressed,
      'shiftKey': shiftPressed,
    });
  }

  @override
  List<DomEvent> multiTouchMove(List<_TouchDetails> touches) {
    return touches
        .map(
          (_TouchDetails details) => _moveWithFullDetails(
            pointer: details.pointer,
            buttons: 1,
            button: _kNoButtonChange,
            clientX: details.clientX,
            clientY: details.clientY,
            pointerType: 'touch',
            coalescedEvents: details.coalescedEvents,
          ),
        )
        .toList();
  }

  @override
  DomEvent mouseMove({
    double? clientX,
    double? clientY,
    required int button,
    required int buttons,
    int pointerId = 1,
  }) {
    return _moveWithFullDetails(
      pointer: pointerId,
      buttons: buttons,
      button: button,
      clientX: clientX,
      clientY: clientY,
      pointerType: 'mouse',
    );
  }

  DomEvent _moveWithFullDetails({
    double? clientX,
    double? clientY,
    int? button,
    int? buttons,
    int? pointer,
    String? pointerType,
    List<_CoalescedTouchDetails>? coalescedEvents,
  }) {
    final DomPointerEvent event = createDomPointerEvent('pointermove', <String, dynamic>{
      'bubbles': true,
      'pointerId': pointer,
      'button': button,
      'buttons': buttons,
      'clientX': clientX,
      'clientY': clientY,
      'pointerType': pointerType,
    });

    if (coalescedEvents != null) {
      // There's no JS API for setting coalesced events, so we need to
      // monkey-patch the `getCoalescedEvents` method to return what we want.
      final JSAny coalescedEventJs = coalescedEvents
          .map(
            (_CoalescedTouchDetails details) => _moveWithFullDetails(
              pointer: details.pointer,
              button: button,
              buttons: buttons,
              clientX: details.clientX,
              clientY: details.clientY,
              pointerType: 'touch',
            ),
          )
          .toJSAnyDeep;

      event['getCoalescedEvents'] = (() => coalescedEventJs).toJS;
    }

    return event;
  }

  @override
  DomEvent mouseLeave({double? clientX, double? clientY, required int buttons, int pointerId = 1}) {
    return _leaveWithFullDetails(
      pointer: pointerId,
      buttons: buttons,
      button: 0,
      clientX: clientX,
      clientY: clientY,
      pointerType: 'mouse',
    );
  }

  DomEvent _leaveWithFullDetails({
    double? clientX,
    double? clientY,
    int? button,
    int? buttons,
    int? pointer,
    String? pointerType,
  }) {
    return createDomPointerEvent('pointerleave', <String, dynamic>{
      'bubbles': true,
      'pointerId': pointer,
      'button': button,
      'buttons': buttons,
      'clientX': clientX,
      'clientY': clientY,
      'pointerType': pointerType,
    });
  }

  @override
  List<DomEvent> multiTouchUp(List<_TouchDetails> touches) {
    assert(
      touches.every((_TouchDetails details) => details.coalescedEvents == null),
      'Coalesced events are not allowed for pointerup events.',
    );
    return touches
        .map(
          (_TouchDetails details) => _upWithFullDetails(
            pointer: details.pointer,
            button: 0,
            clientX: details.clientX,
            clientY: details.clientY,
            pointerType: 'touch',
          ),
        )
        .toList();
  }

  @override
  DomEvent mouseUp({
    double? clientX,
    double? clientY,
    int? button,
    int? buttons,
    int? pointerId = 1,
  }) {
    return _upWithFullDetails(
      pointer: pointerId,
      button: button,
      buttons: buttons,
      clientX: clientX,
      clientY: clientY,
      pointerType: 'mouse',
    );
  }

  DomEvent _upWithFullDetails({
    double? clientX,
    double? clientY,
    int? button,
    int? buttons,
    int? pointer,
    String? pointerType,
  }) {
    return createDomPointerEvent('pointerup', <String, dynamic>{
      'bubbles': true,
      'pointerId': pointer,
      'button': button,
      'buttons': buttons,
      'clientX': clientX,
      'clientY': clientY,
      'pointerType': pointerType,
    });
  }

  @override
  List<DomEvent> multiTouchCancel(List<_TouchDetails> touches) {
    assert(
      touches.every((_TouchDetails details) => details.coalescedEvents == null),
      'Coalesced events are not allowed for pointercancel events.',
    );
    return touches
        .map(
          (_TouchDetails details) => createDomPointerEvent('pointercancel', <String, dynamic>{
            'bubbles': true,
            'pointerId': details.pointer,
            'button': 0,
            'buttons': 0,
            'clientX': 0,
            'clientY': 0,
            'pointerType': 'touch',
          }),
        )
        .toList();
  }

  // STYLUSES

  DomEvent stylusTouchDown({
    double? clientX,
    double? clientY,
    int? buttons,
    int? pointerId = 1000,
  }) {
    return _downWithFullDetails(
      pointer: pointerId,
      buttons: buttons,
      button: 0,
      clientX: clientX,
      clientY: clientY,
      pointerType: 'pen',
    );
  }

  DomEvent stylusTouchUp({double? clientX, double? clientY, int? buttons, int? pointerId = 1000}) {
    return _upWithFullDetails(
      pointer: pointerId,
      buttons: buttons,
      button: 0,
      clientX: clientX,
      clientY: clientY,
      pointerType: 'pen',
    );
  }
}

class MockPointerSupportDetector implements PointerSupportDetector {
  MockPointerSupportDetector(this.hasPointerEvents);

  @override
  final bool hasPointerEvents;
}
