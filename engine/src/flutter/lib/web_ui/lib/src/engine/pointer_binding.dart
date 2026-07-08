// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:ui/src/engine/keyboard_binding.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../engine.dart' show registerHotRestartListener;
import 'browser_detection.dart' show isIosSafari, isMacOS;
import 'dom.dart';
import 'platform_dispatcher.dart';
import 'pointer_binding/event_position_helper.dart';
import 'pointer_converter.dart';
import 'semantics.dart';
import 'view_embedder/embedding_strategy/full_page_embedding_strategy.dart';
import 'window.dart';

/// Set this flag to true to log all the browser events.
const bool _debugLogPointerEvents = false;

/// Set this to true to log all the events sent to the Flutter framework.
const bool _debugLogFlutterEvents = false;

// Note: debugResetIframeDetectionCache() and debugSetIframeEmbeddingForTests()
// are now in dom.dart as shared utilities.

/// Resets full-page app detection override for tests.
@visibleForTesting
void debugResetFullPageAppCache() {
  _WheelEventListenerMixin._debugIsFullPageApp = null;
}

/// Overrides full-page app detection for tests. Pass `null` to restore auto-detection.
@visibleForTesting
void debugSetFullPageAppForTests(bool? isFullPage) {
  _WheelEventListenerMixin._debugIsFullPageApp = isFullPage;
}

/// The signature of a callback that handles pointer events.
typedef _PointerDataCallback = void Function(DomEvent event, List<ui.PointerData>);

// The mask for the bitfield of event buttons. Buttons not contained in this
// mask are cut off.
//
// In Flutter we used `kMaxUnsignedSMI`, but since that value is not available
// here, we use an already very large number (30 bits).
const int _kButtonsMask = 0x3FFFFFFF;

// Assumes the device supports at most one mouse, one touch screen, and one
// trackpad, therefore these pointer events are assigned fixed device IDs.
const int _mouseDeviceId = -1;
const int _trackpadDeviceId = -2;
// For now only one stylus is supported.
//
// Device may support multiple styluses, but `PointerEvent` does not
// distinguish between them with unique identifiers. Additionally, repeated
// touches from the same stylus will be assigned different `pointerId`s each
// time. Since it's really hard to handle, support for multiple styluses is
// left for when demanded.
const int _stylusDeviceId = -4;

const int _kPrimaryMouseButton = 0x1;
const int _kSecondaryMouseButton = 0x2;
const int _kMiddleMouseButton = 0x4;
const int _kStylusContact = 0x1;
const int _kPrimaryStylusButton = 0x2;
const int _kSecondaryStylusButton = 0x4;
const int _kHtmlPenEraserButton = 0x20;

int _nthButton(int n) => 0x1 << n;

/// Convert the `button` property of PointerEvent to a bit mask of its `buttons`
/// property.
///
/// The `button` property is a integer describing the button changed in an event,
/// which is sequentially 0 for LMB, 1 for MMB, 2 for RMB, 3 for backward and
/// 4 for forward, etc.
///
/// The `buttons` property is a bitfield describing the buttons pressed after an
/// event, which is 0x1 for LMB, 0x4 for MMB, 0x2 for RMB, 0x8 for backward
/// and 0x10 for forward, etc.
@visibleForTesting
int convertButtonToButtons(int button) {
  assert(button >= 0, 'Unexpected negative button $button.');
  return switch (button) {
    0 => _kPrimaryMouseButton,
    1 => _kMiddleMouseButton,
    2 => _kSecondaryMouseButton,
    _ => _nthButton(button),
  };
}

/// Wrapping the Safari iOS workaround that adds a dummy event listener
/// More info about the issue and workaround: https://github.com/flutter/flutter/issues/70858
class SafariPointerEventWorkaround {
  SafariPointerEventWorkaround._();

  DomEventListener? _listener;

  void workAroundMissingPointerEvents() {
    // We only need to attach the listener once.
    if (_listener == null) {
      _listener = createDomEventListener((DomEvent _) {});
      domDocument.addEventListener('touchstart', _listener);
    }
  }

  void dispose() {
    if (_listener != null) {
      domDocument.removeEventListener('touchstart', _listener);
      _listener = null;
    }
  }
}

class PointerBinding {
  PointerBinding(
    this.view, {
    PointerSupportDetector detector = const PointerSupportDetector(),
    SafariPointerEventWorkaround? safariWorkaround,
  }) : _pointerDataConverter = PointerDataConverter(),
       _detector = detector {
    if (isIosSafari) {
      _safariWorkaround = safariWorkaround ?? _defaultSafariWorkaround;
      _safariWorkaround!.workAroundMissingPointerEvents();
    }
    _adapter = _createAdapter();
    assert(() {
      registerHotRestartListener(dispose);
      return true;
    }());
  }

  static final SafariPointerEventWorkaround _defaultSafariWorkaround =
      SafariPointerEventWorkaround._();
  static final ClickDebouncer clickDebouncer = ClickDebouncer();

  /// Resets global pointer state that's not tied to any single [PointerBinding]
  /// instance.
  @visibleForTesting
  static void debugResetGlobalState() {
    clickDebouncer.reset();
    PointerDataConverter.globalPointerState.reset();
  }

  SafariPointerEventWorkaround? _safariWorkaround;

  /// Performs necessary clean up for PointerBinding including removing event listeners
  /// and clearing the existing pointer state
  void dispose() {
    _adapter.dispose();
    _safariWorkaround?.dispose();
  }

  final EngineFlutterView view;
  DomElement get rootElement => view.dom.rootElement;

  final PointerSupportDetector _detector;
  final PointerDataConverter _pointerDataConverter;
  KeyboardConverter? _keyboardConverter = KeyboardBinding.instance?.converter;
  late _BaseAdapter _adapter;

  @visibleForTesting
  void debugOverrideKeyboardConverter(KeyboardConverter? keyboardConverter) {
    _keyboardConverter = keyboardConverter;
  }

  _BaseAdapter _createAdapter() {
    if (_detector.hasPointerEvents) {
      return _PointerAdapter(this);
    }
    throw UnsupportedError(
      'This browser does not support pointer events which '
      'are necessary to handle interactions with Flutter Web apps.',
    );
  }
}

@visibleForTesting
typedef QueuedEvent = ({DomEvent event, Duration timeStamp, List<ui.PointerData> data});

@visibleForTesting
typedef DebounceState = ({
  bool started,
  DomEventTarget target,
  Timer timer,
  List<QueuedEvent> queue,
});

/// Disambiguates taps and clicks that are produced both by the framework from
/// `pointerdown`/`pointerup` events and those detected as DOM "click" events by
/// the browser.
///
/// The implementation is waiting for a `pointerdown`, and as soon as it sees
/// one stops forwarding pointer events to the framework, and instead queues
/// them in a list. The queuing process stops as soon as one of the following
/// two conditions happens first:
///
/// * 200ms passes after the `pointerdown` event. Most clicks, even slow ones,
///   are typically done by then. Importantly, screen readers simulate clicks
///   much faster than 200ms. So if the timer expires, it is likely the user is
///   not interested in producing a click, so the debouncing process stops and
///   all queued events are forwarded to the framework. If, for example, a
///   tappable node is inside a scrollable viewport, the events can be
///   intrepreted by the framework to initiate scrolling.
/// * A `click` event arrives. If the event queue has not been flushed to the
///   framework, the event is forwarded to the framework as a
///   `SemanticsAction.tap`, and all the pointer events are dropped. If, by the
///   time the click event arrives, the queue was flushed (but no more than 50ms
///   ago), then the click event is dropped instead under the assumption that
///   the flushed pointer events are interpreted by the framework as the desired
///   gesture. Clicks generated by a physical mouse are an exception: the queued
///   pointer events are flushed and the click is dropped, because pointer
///   events describe the interaction more precisely than a
///   `SemanticsAction.tap` can.
///
/// This mechanism is in place to deal with https://github.com/flutter/flutter/issues/130162.
class ClickDebouncer {
  ClickDebouncer() {
    assert(() {
      registerHotRestartListener(reset);
      return true;
    }());
  }

  DebounceState? _state;

  @visibleForTesting
  DebounceState? get debugState => _state;

  // The timestamp of the last "pointerup" DOM event that was sent to the
  // framework.
  //
  // Not to be confused with the time when it was flushed. The two may be far
  // apart because the flushing can happen after a delay due to timer, or events
  // that happen after the said "pointerup".
  Duration? _lastSentPointerUpTimeStamp;

  /// Returns true if the debouncer has a non-empty queue of pointer events that
  /// were withheld from the framework.
  ///
  /// This value is normally false, and it flips to true when the first
  /// pointerdown is observed that lands on a tappable semantics node, denoted
  /// by the presence of the `flt-tappable` attribute.
  bool get isDebouncing => _isDebouncing;
  bool _isDebouncing = false;

  /// Whether the pointer events withheld from the framework were generated by
  /// a physical mouse.
  ///
  /// Chrome turns screen reader activation into a synthetic `pointerdown`,
  /// `pointerup` and `click` with `pointerType: 'mouse'`, all dispatched in a
  /// single task. A physical mouse click spans at least two tasks, one for the
  /// press and one for the release, by which point debouncing has started.
  bool get _isDebouncingMouseEvents {
    final DebounceState? state = _state;
    if (state == null || !state.started) {
      return false;
    }
    final List<QueuedEvent> queue = state.queue;
    if (queue.isEmpty) {
      return false;
    }
    final List<ui.PointerData> data = queue.first.data;
    return data.isNotEmpty && data.first.kind == ui.PointerDeviceKind.mouse;
  }

  /// Processes a pointer event.
  ///
  /// If semantics are off, simply forwards the event to the framework.
  ///
  /// If currently debouncing events (see [isDebouncing]), adds the event to
  /// the debounce queue, unless the target of the event is different from the
  /// target that initiated the debouncing process, in which case stops
  /// debouncing and flushes pointer events to the framework.
  ///
  /// If the event is a `pointerdown` and the target is `flt-tappable`, begins
  /// debouncing events.
  ///
  /// In all other situations forwards the event to the framework.
  void onPointerData(DomEvent event, List<ui.PointerData> data) {
    if (!EnginePlatformDispatcher.instance.semanticsEnabled) {
      _sendToFramework(event, data);
      return;
    }

    if (isDebouncing) {
      _debounce(event, data);
    } else if (event.type == 'pointerdown') {
      _maybeStartDebouncing(event, data);
    } else {
      if (event.type == 'pointerup') {
        // Record the last pointerup event even if not debouncing. This is
        // because the sequence of pointerdown-pointerup could indicate a
        // long-press, and the debounce timer is not long enough to capture it.
        // If a "click" is observed after a long-press it should be
        // discarded.
        _lastSentPointerUpTimeStamp = _BaseAdapter._eventTimeStampToDuration(event.timeStamp!);
      }
      _sendToFramework(event, data);
    }
  }

  /// Notifies the debouncer of the browser-detected "click" DOM event.
  ///
  /// Forwards the event to the framework, unless it is deduplicated because
  /// the corresponding pointer down/up events were recently flushed to the
  /// framework already.
  void onClick(DomEvent click, int viewId, int semanticsNodeId, bool isListening) {
    assert(click.type == 'click');

    if (!isDebouncing) {
      // There's no pending queue of pointer events that are being debounced. It
      // is a standalone click event. Unless pointer down/up were flushed
      // recently and if the node is currently listening to event, forward to
      // the framework.
      if (isListening && _shouldSendClickEventToFramework(click)) {
        _sendSemanticsTapToFramework(click, viewId, semanticsNodeId);
      }
      return;
    }

    if (isListening) {
      if (_isDebouncingMouseEvents) {
        // The queued pointer events carry the exact position and device kind of
        // the interaction, while `SemanticsAction.tap` carries neither, forcing
        // the framework to synthesize a tap at the center of the semantics
        // node. Flush the pointer events so that mouse gestures are recognized
        // exactly like they are when semantics is off.
        //
        // Assistive technologies drive taps through clicks that come with no
        // pointer events at all, through touch, or through mouse events
        // synthesized in the same task as the click, so they keep using the
        // semantics action below.
        //
        // See https://github.com/flutter/flutter/issues/188859
        click.stopPropagation();
        _flush();
        return;
      }

      // There's a pending queue of pointer events. Prefer sending the tap action
      // instead of pointer events, because the pointer events may not land on the
      // combined semantic node and miss the click/tap.
      final DebounceState state = _state!;
      _state = null;
      state.timer.cancel();
      _sendSemanticsTapToFramework(click, viewId, semanticsNodeId);
    } else {
      // The semantic node is not listening to taps. Flush the pointer events
      // for the framework to figure out what to do with them. It's possible
      // the framework is interested in gestures other than taps.
      click.stopPropagation();
      _flush();
    }
  }

  void _sendSemanticsTapToFramework(DomEvent click, int viewId, int semanticsNodeId) {
    // Tappable nodes can be nested inside other tappable nodes. If a click
    // lands on an inner element and is allowed to propagate, it will also
    // land on the ancestor tappable, leading to both the descendant and the
    // ancestor sending SemanticsAction.tap to the framework, creating a double
    // tap/click, which is wrong. More details:
    //
    // https://github.com/flutter/flutter/issues/134842
    click.stopPropagation();

    EnginePlatformDispatcher.instance.invokeOnSemanticsAction(
      viewId,
      semanticsNodeId,
      ui.SemanticsAction.tap,
      null,
    );
    reset();
  }

  /// Starts debouncing pointer events if the [event] is a `pointerdown` on a
  /// tappable element.
  ///
  /// To work around an issue in iOS Safari, the debouncing does not start
  /// immediately, but at the end of the event loop.
  ///
  /// See also:
  ///
  ///  * [_doStartDebouncing], which actually starts the debouncing.
  void _maybeStartDebouncing(DomEvent event, List<ui.PointerData> data) {
    assert(!isDebouncing, 'Cannot start debouncing. Already debouncing.');
    assert(event.type == 'pointerdown', 'Click debouncing must begin with a pointerdown');

    final DomEventTarget? target = event.target;
    if (target.isA<DomElement>() && (target! as DomElement).hasAttribute('flt-tappable')) {
      _isDebouncing = true;
      _state = (
        started: false,
        target: event.target!,
        // In some cases, iOS Safari tracks timers that are initiated from within a `pointerdown`
        // event, and waits until those timers go off before sending the `click` event.
        //
        // This iOS Safari behavior breaks the `ClickDebouncer` because it creates a 200ms timer. To
        // work around it, the `ClickDebouncer` should start debouncing after the end of the event
        // loop.
        //
        // See: https://github.com/flutter/flutter/issues/172180
        timer: Timer(Duration.zero, _doStartDebouncing),
        queue: <QueuedEvent>[
          (
            event: event,
            timeStamp: _BaseAdapter._eventTimeStampToDuration(event.timeStamp!),
            data: data,
          ),
        ],
      );
    } else {
      // The event landed on an non-tappable target. Assume this won't lead to
      // double clicks and forward the event to the framework.
      _sendToFramework(event, data);
    }
  }

  /// The core logic for starting to debounce pointer events.
  ///
  /// This method is called asynchronously from [_maybeStartDebouncing].
  void _doStartDebouncing() {
    // It's possible that debouncing was canceled between the pointerdown event and the execution
    // of this method.
    if (!isDebouncing) {
      return;
    }

    _state = (
      started: true,
      target: _state!.target,
      queue: _state!.queue,
      // The 200ms duration was chosen empirically by testing tapping, mouse
      // clicking, trackpad tapping and clicking, as well as the following
      // screen readers: TalkBack on Android, VoiceOver on macOS, Narrator/
      // NVDA/JAWS on Windows. 200ms seemed to hit the sweet spot by
      // satisfying the following:
      //   * It was short enough that delaying the `pointerdown` still allowed
      //     drag gestures to begin reasonably soon (e.g. scrolling).
      //   * It was long enough to register taps and clicks.
      //   * It was successful at detecting taps generated by all tested
      //     screen readers.
      timer: Timer(const Duration(milliseconds: 200), _onTimerExpired),
    );
  }

  void _debounce(DomEvent event, List<ui.PointerData> data) {
    assert(
      isDebouncing,
      'Cannot debounce event. Debouncing state not established by _startDebouncing.',
    );

    final DebounceState state = _state!;
    state.queue.add((
      event: event,
      timeStamp: _BaseAdapter._eventTimeStampToDuration(event.timeStamp!),
      data: data,
    ));

    // It's only interesting to debounce clicks when both `pointerdown` and
    // `pointerup` land on the same element.
    if (event.type == 'pointerup') {
      final targetChanged = event.target != state.target;
      if (targetChanged) {
        _flush();
      }
    }
  }

  void _onTimerExpired() {
    if (!isDebouncing) {
      return;
    }
    _flush();
  }

  // If the click event happens soon after the last `pointerup` event that was
  // already flushed to the framework, the click event is dropped to avoid
  // double click.
  bool _shouldSendClickEventToFramework(DomEvent click) {
    final Duration? lastSentPointerUpTimeStamp = _lastSentPointerUpTimeStamp;

    if (lastSentPointerUpTimeStamp == null) {
      // We haven't seen a pointerup. It's standalone click event. Let it through.
      return true;
    }

    final Duration clickTimeStamp = _BaseAdapter._eventTimeStampToDuration(click.timeStamp!);
    final Duration delta = clickTimeStamp - lastSentPointerUpTimeStamp;
    return delta >= const Duration(milliseconds: 50);
  }

  void _flush() {
    assert(isDebouncing);

    final DebounceState state = _state!;
    state.timer.cancel();

    final aggregateData = <ui.PointerData>[];
    for (final QueuedEvent queuedEvent in state.queue) {
      if (queuedEvent.event.type == 'pointerup') {
        _lastSentPointerUpTimeStamp = queuedEvent.timeStamp;
      }
      aggregateData.addAll(queuedEvent.data);
    }

    _sendToFramework(null, aggregateData);
    _state = null;
    _isDebouncing = false;
  }

  void _sendToFramework(DomEvent? event, List<ui.PointerData> data) {
    final packet = ui.PointerDataPacket(data: data.toList());
    if (_debugLogFlutterEvents) {
      for (final datum in data) {
        print('fw:${datum.change}    ${datum.physicalX},${datum.physicalY}');
      }
    }
    EnginePlatformDispatcher.instance.invokeOnPointerDataPacket(packet);
  }

  /// Flushes any in-progress debounce, then forwards [data] to the framework.
  ///
  /// For synthetic events that must not be queued or dropped by an in-progress
  /// debounce, such as cancels that repair a pointer the browser abandoned.
  /// Flushing first keeps the stream ordered: a queued `pointerdown` has to
  /// reach the framework before the cancel that closes it out, otherwise the
  /// framework is left holding a down it can never match.
  void flushAndSend(List<ui.PointerData> data) {
    if (isDebouncing) {
      _flush();
    }
    _sendToFramework(null, data);
  }

  /// Cancels any pending debounce process and forgets anything that happened so
  /// far.
  ///
  /// This object can be used as if it was just initialized.
  void reset() {
    _state?.timer.cancel();
    _state = null;
    _isDebouncing = false;
    _lastSentPointerUpTimeStamp = null;
  }
}

class PointerSupportDetector {
  const PointerSupportDetector();

  bool get hasPointerEvents => domWindow.has('PointerEvent');

  @override
  String toString() => 'pointers:$hasPointerEvents';
}

/// Encapsulates a DomEvent registration so it can be easily unregistered later.
@visibleForTesting
class Listener {
  Listener._({required this.event, required this.target, required this.handler});

  /// Registers a listener for the given `event` on a `target`.
  ///
  /// If `passive` is null uses the default behavior determined by the event
  /// type. If `passive` is true, marks the handler as non-blocking for the
  /// built-in browser behavior. This means the browser will not wait for the
  /// handler to finish execution before performing the default action
  /// associated with this event. If `passive` is false, the browser will wait
  /// for the handler to finish execution before performing the respective
  /// action.
  factory Listener.register({
    required String event,
    required DomEventTarget target,
    required DartDomEventListener handler,
    bool? passive,
  }) {
    final DomEventListener jsHandler = createDomEventListener(handler);

    if (passive == null) {
      target.addEventListener(event, jsHandler);
    } else {
      final eventOptions = <String, Object>{'passive': passive};
      target.addEventListener(event, jsHandler, eventOptions.toJSAnyDeep);
    }

    final listener = Listener._(event: event, target: target, handler: jsHandler);

    return listener;
  }

  final String event;
  final DomEventTarget target;
  final DomEventListener handler;

  void unregister() {
    target.removeEventListener(event, handler);
  }
}

/// Common functionality that's shared among adapters.
abstract class _BaseAdapter {
  _BaseAdapter(this._owner) {
    setup();
  }

  final PointerBinding _owner;

  EngineFlutterView get _view => _owner.view;
  _PointerDataCallback get _callback => PointerBinding.clickDebouncer.onPointerData;
  PointerDataConverter get _pointerDataConverter => _owner._pointerDataConverter;
  KeyboardConverter? get _keyboardConverter => _owner._keyboardConverter;

  final List<Listener> _listeners = <Listener>[];
  DomWheelEvent? _lastWheelEvent;
  bool _lastWheelEventWasTrackpad = false;

  /// Two flags to track scroll handling for the two-flag system:
  /// 1. _lastWheelEventAllowedDefault: true if a scrollable is at boundary
  /// 2. _lastWheelEventHandledByWidget: true if a scrollable consumed the event
  ///
  /// This enables proper handling of nested scrollables:
  /// - If inner scrollable handles the event, don't scroll parent page
  /// - If all scrollables are at boundary, scroll parent page
  bool _lastWheelEventAllowedDefault = false;
  bool _lastWheelEventHandledByWidget = false;

  DomElement get _viewTarget => _view.dom.rootElement;
  DomEventTarget get _globalTarget => _view.embeddingStrategy.globalEventTarget;

  /// Each subclass is expected to override this method to attach its own event
  /// listeners and convert events into pointer events.
  void setup();

  /// Cleans up all event listeners attached by this adapter.
  void dispose() {
    for (final Listener listener in _listeners) {
      listener.unregister();
    }
    _listeners.clear();
  }

  /// Adds a listener for the given [eventName] to [target].
  ///
  /// Generally speaking, down and leave events should use [_rootElement]
  /// as the [target], while move and up events should use [domWindow]
  /// instead, because the browser doesn't fire the latter two for DOM elements
  /// when the pointer is outside the window.
  void addEventListener(DomEventTarget target, String eventName, DartDomEventListener handler) {
    void loggedHandler(DomEvent event) {
      if (_debugLogPointerEvents) {
        if (event.isA<DomPointerEvent>()) {
          final pointerEvent = event as DomPointerEvent;
          final ui.Offset offset = computeEventOffsetToTarget(event, _view);
          print(
            '${pointerEvent.type}    '
            '${offset.dx.toStringAsFixed(1)},'
            '${offset.dy.toStringAsFixed(1)}',
          );
        } else {
          print(event.type);
        }
      }
      // Report the event to semantics. This information is used to debounce
      // browser gestures. Semantics tells us whether it is safe to forward
      // the event to the framework.
      if (EngineSemantics.instance.receiveGlobalEvent(event)) {
        handler(event);
      }
    }

    _listeners.add(Listener.register(event: eventName, target: target, handler: loggedHandler));
  }

  /// Converts a floating number timestamp (in milliseconds) to a [Duration] by
  /// splitting it into two integer components: milliseconds + microseconds.
  static Duration _eventTimeStampToDuration(num milliseconds) {
    final int ms = milliseconds.toInt();
    final int micro = ((milliseconds - ms) * Duration.microsecondsPerMillisecond).toInt();
    return Duration(milliseconds: ms, microseconds: micro);
  }
}

mixin _WheelEventListenerMixin on _BaseAdapter {
  static double? _defaultScrollLineHeight;

  /// Test-only override for full-page app detection.
  static bool? _debugIsFullPageApp;

  /// Check if Flutter is running as a full-page app (not embedded as a component).
  ///
  /// This distinction is important for scroll handling in iframes:
  /// - Full-page in iframe: conditionally preventDefault, let browser bubble to parent at boundary
  /// - Custom element in iframe: let browser handle normal scroll flow
  bool get _isFullPageApp {
    // Test override takes precedence
    if (_debugIsFullPageApp != null) {
      return _debugIsFullPageApp!;
    }
    return _view.embeddingStrategy is FullPageEmbeddingStrategy;
  }

  bool _isAcceleratedMouseWheelDelta(num delta, num? wheelDelta) {
    // On macOS, scrolling using a mouse wheel by default uses an acceleration
    // curve, so delta values ramp up and are not at fixed multiples of 120.
    // But in this case, the wheelDelta properties of the event still keep
    // their original values.
    // For all events without this acceleration curve applied, the wheelDelta
    // values are by convention three times greater than the delta values and with
    // the opposite sign.
    if (wheelDelta == null) {
      return false;
    }
    // Account for observed issues with integer truncation by allowing +-1px error.
    return (wheelDelta - (-3 * delta)).abs() > 1;
  }

  bool _isTrackpadEvent(DomWheelEvent event) {
    // This function relies on deprecated and non-standard implementation
    // details. Useful reference material can be found below.
    //
    // https://source.chromium.org/chromium/chromium/src/+/main:ui/events/event.cc
    // https://source.chromium.org/chromium/chromium/src/+/main:ui/events/cocoa/events_mac.mm
    // https://github.com/WebKit/WebKit/blob/main/Source/WebCore/platform/mac/PlatformEventFactoryMac.mm
    // https://searchfox.org/mozilla-central/source/dom/events/WheelEvent.h
    // https://learn.microsoft.com/en-us/windows/win32/inputdev/wm-mousewheel
    if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
      // Firefox has restricted the wheelDelta properties, they do not provide
      // enough information to accurately disambiguate trackpad events from mouse
      // wheel events.
      return false;
    }
    if (_isAcceleratedMouseWheelDelta(event.deltaX, event.wheelDeltaX) ||
        _isAcceleratedMouseWheelDelta(event.deltaY, event.wheelDeltaY)) {
      return false;
    }
    if (((event.deltaX % 120 == 0) && (event.deltaY % 120 == 0)) ||
        (((event.wheelDeltaX ?? 1) % 120 == 0) && ((event.wheelDeltaY ?? 1) % 120) == 0)) {
      // While not in any formal web standard, `blink` and `webkit` browsers use
      // a delta of 120 to represent one mouse wheel turn. If both dimensions of
      // the delta are divisible by 120, this event is probably from a mouse.
      // Checking if wheelDeltaX and wheelDeltaY are both divisible by 120
      // catches any macOS accelerated mouse wheel deltas which by random chance
      // are not caught by _isAcceleratedMouseWheelDelta.
      final num deltaXChange = (event.deltaX - (_lastWheelEvent?.deltaX ?? 0)).abs();
      final num deltaYChange = (event.deltaY - (_lastWheelEvent?.deltaY ?? 0)).abs();
      if ((_lastWheelEvent == null) ||
          (deltaXChange == 0 && deltaYChange == 0) ||
          !(deltaXChange < 20 && deltaYChange < 20)) {
        // A trackpad event might by chance have a delta of exactly 120, so
        // make sure this event does not have a similar delta to the previous
        // one before calling it a mouse event.
        if (event.timeStamp != null && _lastWheelEvent?.timeStamp != null) {
          // If the event has a large delta to the previous event, check if
          // it was preceded within 50 milliseconds by a trackpad event. This
          // handles unlucky 120-delta trackpad events during rapid movement.
          final num diffMs = event.timeStamp! - _lastWheelEvent!.timeStamp!;
          if (diffMs < 50 && _lastWheelEventWasTrackpad) {
            return true;
          }
        }
        return false;
      }
    }
    return true;
  }

  List<ui.PointerData> _convertWheelEventToPointerData(DomWheelEvent event) {
    const domDeltaPixel = 0x00;
    const domDeltaLine = 0x01;
    const domDeltaPage = 0x02;

    ui.PointerDeviceKind kind = ui.PointerDeviceKind.mouse;
    int deviceId = _mouseDeviceId;
    if (_isTrackpadEvent(event)) {
      kind = ui.PointerDeviceKind.trackpad;
      deviceId = _trackpadDeviceId;
    }

    // Flutter only supports pixel scroll delta. Convert deltaMode values
    // to pixels.
    double deltaX = event.deltaX;
    double deltaY = event.deltaY;

    // When mouse input is received while shift is pressed (regardless of
    // any other pressed keys), Mac automatically flips the axis. Other
    // platforms do not do this, so we flip it back to normalize the input
    // received by the framework. The keyboard+mouse-scroll mechanism is exposed
    // in the ScrollBehavior of the framework so developers can customize the
    // behavior.
    // At time of change, Apple does not expose any other type of API or signal
    // that the X/Y axes have been flipped.
    //
    // The same conversion happens on the native side, see:
    // https://github.com/flutter/flutter/commit/be9ae4793d1e6aff6ad108200c4319fb1c82db96
    if (isMacOS && kind == ui.PointerDeviceKind.mouse && event.getModifierState('Shift')) {
      final temp = deltaX;
      deltaX = deltaY;
      deltaY = temp;
    }

    switch (event.deltaMode.toInt()) {
      case domDeltaLine:
        _defaultScrollLineHeight ??= _computeDefaultScrollLineHeight();
        deltaX *= _defaultScrollLineHeight!;
        deltaY *= _defaultScrollLineHeight!;
      case domDeltaPage:
        deltaX *= _view.physicalSize.width;
        deltaY *= _view.physicalSize.height;
      case domDeltaPixel:
        if (isMacOS) {
          // Safari and Firefox seem to report delta in logical pixels while
          // Chrome uses physical pixels.
          deltaX *= _view.devicePixelRatio;
          deltaY *= _view.devicePixelRatio;
        }
      default:
        break;
    }

    final data = <ui.PointerData>[];
    final ui.Offset offset = computeEventOffsetToTarget(event, _view);
    var ignoreCtrlKey = false;
    if (isMacOS) {
      ignoreCtrlKey = _isPhysicalControlKeyPressed;
    }
    if (event.ctrlKey && !ignoreCtrlKey) {
      _pointerDataConverter.convert(
        data,
        viewId: _view.viewId,
        change: ui.PointerChange.hover,
        timeStamp: _BaseAdapter._eventTimeStampToDuration(event.timeStamp!),
        kind: kind,
        signalKind: ui.PointerSignalKind.scale,
        device: deviceId,
        physicalX: offset.dx * _view.devicePixelRatio,
        physicalY: offset.dy * _view.devicePixelRatio,
        buttons: event.buttons!.toInt(),
        pressure: 1.0,
        pressureMax: 1.0,
        scale: math.exp(-deltaY / 200),
      );
    } else {
      _pointerDataConverter.convert(
        data,
        viewId: _view.viewId,
        change: ui.PointerChange.hover,
        timeStamp: _BaseAdapter._eventTimeStampToDuration(event.timeStamp!),
        kind: kind,
        signalKind: ui.PointerSignalKind.scroll,
        device: deviceId,
        physicalX: offset.dx * _view.devicePixelRatio,
        physicalY: offset.dy * _view.devicePixelRatio,
        buttons: event.buttons!.toInt(),
        pressure: 1.0,
        pressureMax: 1.0,
        scrollDeltaX: deltaX,
        scrollDeltaY: deltaY,
        onRespond: ({bool allowPlatformDefault = false}) {
          // Track both: platform default and widget handling
          if (allowPlatformDefault) {
            // Widget is at boundary, wants platform to handle
            _lastWheelEventAllowedDefault = true;
          } else {
            // Widget explicitly handled this event
            _lastWheelEventHandledByWidget = true;
          }
        },
      );
    }
    _lastWheelEvent = event;
    _lastWheelEventWasTrackpad = kind == ui.PointerDeviceKind.trackpad;
    return data;
  }

  /// Whether a physical Control key is currently held down.
  ///
  /// Browsers also set [DomWheelEvent.ctrlKey] on the wheel events they
  /// synthesize for trackpad pinch gestures, so that flag alone cannot tell a
  /// pinch apart from the user scrolling with the Control key pressed. A pinch
  /// never involves a key press, which is what the keyboard converter tracks.
  bool get _isPhysicalControlKeyPressed =>
      (_keyboardConverter?.keyIsPressed(kPhysicalControlLeft) ?? false) ||
      (_keyboardConverter?.keyIsPressed(kPhysicalControlRight) ?? false);

  /// Whether [event] is the browser's Control+wheel zoom shortcut.
  ///
  /// On Windows, Linux and ChromeOS, scrolling the wheel with the Control key
  /// held zooms the page, and the framework should stay out of the way, just
  /// like it does for the Control+Plus and Control+Minus shortcuts.
  ///
  /// macOS and iOS are excluded: Control+wheel does not zoom the browser
  /// there, and [_convertWheelEventToPointerData] already reports a wheel
  /// event with a physically pressed Control key as a plain scroll on macOS.
  bool _isBrowserZoomShortcut(DomWheelEvent event) {
    if (!event.ctrlKey) {
      return false;
    }
    final ui_web.OperatingSystem os = ui_web.browser.operatingSystem;
    if (os == ui_web.OperatingSystem.macOs || os == ui_web.OperatingSystem.iOs) {
      return false;
    }
    return _isPhysicalControlKeyPressed;
  }

  void _addWheelEventListener(DartDomEventListener handler) {
    _listeners.add(
      Listener.register(event: 'wheel', target: _viewTarget, handler: handler, passive: false),
    );
  }

  void _handleWheelEvent(DomEvent event) {
    // Wheel events should switch semantics to pointer event mode, because wheel
    // events should always be handled by the framework.
    // See: https://github.com/flutter/flutter/issues/159358
    if (!EngineSemantics.instance.receiveGlobalEvent(event)) {
      return;
    }

    assert(event.isA<DomWheelEvent>());
    if (_debugLogPointerEvents) {
      print(event.type);
    }

    // Reset flags before dispatching to framework
    _lastWheelEventAllowedDefault = false;
    _lastWheelEventHandledByWidget = false;

    final wheelEvent = event as DomWheelEvent;

    if (_isBrowserZoomShortcut(wheelEvent)) {
      // The user is holding the Control key while turning the wheel. Outside
      // of macOS that is the browser's own zoom shortcut, so the event is
      // neither forwarded to the framework nor cancelled: the browser gets to
      // zoom the page, exactly as it does on any other web page.
      //
      // See https://github.com/flutter/flutter/issues/129933.
      return;
    }

    // Dispatch to framework (this triggers onRespond callbacks synchronously)
    _callback(event, _convertWheelEventToPointerData(wheelEvent));

    // Determine if we should prevent default
    final bool isInIframe = isEmbeddedInIframe();

    // Special handling only for full-page Flutter apps running inside an iframe.
    // Custom element apps (Flutter embedded as a component) should let the
    // browser handle normal scroll flow.
    if (isInIframe && _isFullPageApp) {
      // Full-page app in an iframe: only preventDefault when Flutter handles
      // the scroll. When scrollables are at boundary, skip preventDefault to
      // let the browser naturally bubble the scroll to the parent window.
      //
      // Fixes GitHub issue #156985
      final bool shouldScrollParent =
          _lastWheelEventAllowedDefault && !_lastWheelEventHandledByWidget;
      if (!shouldScrollParent) {
        event.preventDefault();
      }
    } else {
      // Original behavior for:
      // 1. Apps NOT in an iframe (normal page)
      // 2. Multi-view mode inside an iframe
      //
      // Only preventDefault when a scrollable widget handles the event.
      // This preserves native scroll behavior when Flutter can't scroll.
      if (!_lastWheelEventAllowedDefault) {
        event.preventDefault();
      }
    }
  }

  /// For browsers that report delta line instead of pixels such as FireFox
  /// compute line height using the default font size.
  ///
  /// Use Firefox to test this code path.
  double _computeDefaultScrollLineHeight() {
    const kFallbackFontHeight = 16.0;
    final DomHTMLDivElement probe = createDomHTMLDivElement();
    probe.style
      ..fontSize = 'initial'
      ..display = 'none';
    domDocument.body!.append(probe);
    String fontSize = domWindow.getComputedStyle(probe).fontSize;
    double? res;
    if (fontSize.contains('px')) {
      fontSize = fontSize.replaceAll('px', '');
      res = double.tryParse(fontSize);
    }
    probe.remove();
    return res == null ? kFallbackFontHeight : res / 4.0;
  }
}

@immutable
class _SanitizedDetails {
  const _SanitizedDetails({required this.buttons, required this.change, required this.kind});

  final ui.PointerChange change;
  final int buttons;
  final ui.PointerDeviceKind kind;

  @override
  String toString() => '$runtimeType(change: $change, buttons: $buttons, kind: $kind)';
}

class _ButtonSanitizer {
  int _pressedButtons = 0;
  ui.PointerDeviceKind? _pressedKind;

  /// Whether any button of the pointer is currently pressed.
  bool get isPressed => _pressedButtons != 0;

  /// Transform [DomPointerEvent.buttons] to Flutter's PointerEvent buttons.
  int _htmlButtonsToFlutterButtons(int buttons, ui.PointerDeviceKind kind) {
    if (kind == ui.PointerDeviceKind.stylus && buttons & _kHtmlPenEraserButton != 0) {
      return (buttons & _kStylusContact) |
          (buttons & _kPrimaryStylusButton) |
          _kSecondaryStylusButton;
    }
    // Flutter's button definition conveniently matches that of JavaScript
    // from primary button (0x1) to forward button (0x10), which allows us to
    // avoid transforming it bit by bit.
    return buttons & _kButtonsMask;
  }

  ui.PointerDeviceKind _htmlButtonsToPointerKind(int buttons, ui.PointerDeviceKind kind) {
    if (kind == ui.PointerDeviceKind.stylus && buttons & _kHtmlPenEraserButton != 0) {
      return ui.PointerDeviceKind.invertedStylus;
    }
    return kind;
  }

  /// Given [DomPointerEvent.button] and [DomPointerEvent.buttons], tries to
  /// infer the correct value for Flutter buttons.
  int _inferDownFlutterButtons(int button, int buttons, ui.PointerDeviceKind kind) {
    if (buttons == 0 && button > -1) {
      // In some cases, the browser sends `buttons:0` in a down event. In such
      // case, we try to infer the value from `button`.
      buttons = convertButtonToButtons(button);
    }
    return _htmlButtonsToFlutterButtons(buttons, kind);
  }

  _SanitizedDetails sanitizeDownEvent({
    required int button,
    required int buttons,
    required ui.PointerDeviceKind kind,
  }) {
    // If the pointer is already down, we just send a move event with the new
    // `buttons` value.
    if (_pressedButtons != 0) {
      return sanitizeMoveEvent(buttons: buttons, kind: kind);
    }

    _pressedButtons = _inferDownFlutterButtons(button, buttons, kind);
    _pressedKind = _htmlButtonsToPointerKind(buttons, kind);

    return _SanitizedDetails(
      change: ui.PointerChange.down,
      buttons: _pressedButtons,
      kind: _pressedKind!,
    );
  }

  _SanitizedDetails sanitizeMoveEvent({required int buttons, required ui.PointerDeviceKind kind}) {
    final int newPressedButtons = _htmlButtonsToFlutterButtons(buttons, kind);
    // This could happen when the user clicks RMB then moves the mouse quickly.
    // The browser sends a move event with `buttons:2` even though there's no
    // buttons down yet.
    if (_pressedButtons == 0 && newPressedButtons != 0) {
      return _SanitizedDetails(
        change: ui.PointerChange.hover,
        buttons: _pressedButtons,
        kind: _htmlButtonsToPointerKind(buttons, kind),
      );
    }

    _pressedButtons = newPressedButtons;
    _pressedKind = _pressedButtons == 0 ? null : _htmlButtonsToPointerKind(buttons, kind);

    return _SanitizedDetails(
      change: _pressedButtons == 0 ? ui.PointerChange.hover : ui.PointerChange.move,
      buttons: _pressedButtons,
      kind: _pressedKind ?? _htmlButtonsToPointerKind(buttons, kind),
    );
  }

  _SanitizedDetails? sanitizeMissingRightClickUp({
    required int buttons,
    required ui.PointerDeviceKind kind,
  }) {
    final int newPressedButtons = _htmlButtonsToFlutterButtons(buttons, kind);
    // This could happen when RMB is clicked and released but no pointerup
    // event was received because context menu was shown.
    if (_pressedButtons != 0 && newPressedButtons == 0) {
      final ui.PointerDeviceKind sanitizedKind =
          _pressedKind ?? _htmlButtonsToPointerKind(buttons, kind);
      _pressedButtons = 0;
      _pressedKind = null;
      return _SanitizedDetails(
        change: ui.PointerChange.up,
        buttons: _pressedButtons,
        kind: sanitizedKind,
      );
    }
    return null;
  }

  _SanitizedDetails? sanitizeLeaveEvent({
    required int buttons,
    required ui.PointerDeviceKind kind,
  }) {
    final int newPressedButtons = _htmlButtonsToFlutterButtons(buttons, kind);

    // The move event already handles the case where the pointer is currently
    // down, in which case handling the leave event as well is superfluous.
    if (newPressedButtons == 0) {
      _pressedButtons = 0;
      _pressedKind = null;

      return _SanitizedDetails(
        change: ui.PointerChange.hover,
        buttons: _pressedButtons,
        kind: _htmlButtonsToPointerKind(buttons, kind),
      );
    }

    return null;
  }

  _SanitizedDetails? sanitizeUpEvent({required int? buttons, required ui.PointerDeviceKind kind}) {
    // The pointer could have been released by a `pointerout` event, in which
    // case `pointerup` should have no effect.
    if (_pressedButtons == 0) {
      return null;
    }

    final int htmlButtons = buttons ?? 0;
    _pressedButtons = _htmlButtonsToFlutterButtons(htmlButtons, kind);

    if (_pressedButtons == 0) {
      final ui.PointerDeviceKind sanitizedKind =
          _pressedKind ?? _htmlButtonsToPointerKind(htmlButtons, kind);
      _pressedKind = null;
      // All buttons have been released.
      return _SanitizedDetails(
        change: ui.PointerChange.up,
        buttons: _pressedButtons,
        kind: sanitizedKind,
      );
    } else {
      _pressedKind = _htmlButtonsToPointerKind(htmlButtons, kind);
      // There are still some unreleased buttons, we shouldn't send an up event
      // yet. Instead we send a move event to update the position of the pointer.
      return _SanitizedDetails(
        change: ui.PointerChange.move,
        buttons: _pressedButtons,
        kind: _htmlButtonsToPointerKind(htmlButtons, kind),
      );
    }
  }

  _SanitizedDetails sanitizeCancelEvent({required ui.PointerDeviceKind kind}) {
    final ui.PointerDeviceKind sanitizedKind = _pressedKind ?? kind;
    _pressedButtons = 0;
    _pressedKind = null;
    return _SanitizedDetails(
      change: ui.PointerChange.cancel,
      buttons: _pressedButtons,
      kind: sanitizedKind,
    );
  }
}

typedef _PointerEventListener = dynamic Function(DomPointerEvent event);

/// Adapter class to be used with browsers that support native pointer events.
///
/// For the difference between MouseEvent and PointerEvent, see _MouseAdapter.
class _PointerAdapter extends _BaseAdapter with _WheelEventListenerMixin {
  _PointerAdapter(super.owner);

  final Map<int, _ButtonSanitizer> _sanitizers = <int, _ButtonSanitizer>{};

  /// Touch devices that went down and have not been released yet.
  ///
  /// A device leaves this set when the browser reports `pointerup` or
  /// `pointercancel`, or when [_cancelAbandonedTouches] gives up on it. It is
  /// what that method reconciles against the touches actually on the surface.
  final Set<int> _downTouchDevices = <int>{};

  @visibleForTesting
  Iterable<int> debugTrackedDevices() => _sanitizers.keys;

  _ButtonSanitizer _ensureSanitizer(int device) {
    return _sanitizers.putIfAbsent(device, () => _ButtonSanitizer());
  }

  _ButtonSanitizer _getSanitizer(int device) {
    assert(_sanitizers[device] != null);
    return _sanitizers[device]!;
  }

  bool _hasSanitizer(int device) {
    return _sanitizers.containsKey(device);
  }

  void _removePointerIfUnhoverable(DomPointerEvent event) {
    if (event.pointerType == 'touch') {
      final int device = _getPointerId(event);
      _sanitizers.remove(device);
      _downTouchDevices.remove(device);
    }
  }

  void _addPointerEventListener(
    DomEventTarget target,
    String eventName,
    _PointerEventListener handler, {
    bool checkModifiers = true,
  }) {
    addEventListener(target, eventName, (DomEvent event) {
      final pointerEvent = event as DomPointerEvent;
      if (checkModifiers) {
        _checkModifiersState(event);
      }
      handler(pointerEvent);
    });
  }

  void _checkModifiersState(DomPointerEvent event) {
    _keyboardConverter?.synthesizeModifiersIfNeeded(
      event.getModifierState('Alt'),
      event.getModifierState('Control'),
      event.getModifierState('Meta'),
      event.getModifierState('Shift'),
      event.timeStamp!,
    );
  }

  /// Captures the pointer of [event] to [_viewTarget] if the press landed on
  /// Flutter content.
  ///
  /// While a pointer is captured, the browser sends all of its events to
  /// [_viewTarget], even when the pointer moves over an `<iframe>` platform
  /// view, so drags that start on Flutter content keep receiving move events.
  /// The browser automatically releases the capture on `pointerup` and
  /// `pointercancel`, so `releasePointerCapture` does not need to be called
  /// manually. See https://w3c.github.io/pointerevents/#implicit-release-of-pointer-capture
  /// See https://github.com/flutter/flutter/issues/141307
  ///
  /// Presses on platform view content, the text editing host and the semantics
  /// host are not captured, so those elements keep receiving their own pointer
  /// events.
  void _capturePointerIfFlutterContent(DomPointerEvent event) {
    // Only capture when `event.target` is the view root (`<flutter-view>`) or
    // the glass pane (`_view.dom.platformViewsHost`, i.e. `<flt-glass-pane>`).
    //
    // Despite its field name, `platformViewsHost` (`<flt-glass-pane>`) is also
    // the shadow host for the scene's `#shadow-root` (`renderingHost`). Events
    // from Flutter content inside that shadow root (such as hit-test proxies in
    // `<flt-scene-host>`) are retargeted by the browser across the shadow
    // boundary to `<flt-glass-pane>`.
    //
    // By contrast, platform views (`<flt-platform-view>` and their inner DOM
    // elements) are light-DOM children of `<flt-glass-pane>` projected via
    // `<slot>`, so the browser does not retarget their events to
    // `<flt-glass-pane>`—`event.target` remains the platform view element
    // itself. Likewise, presses on text fields or semantics nodes have an
    // `event.target` inside `textEditingHost` or `semanticsHost`. All of those
    // satisfy `target != _viewTarget && target != _view.dom.platformViewsHost`
    // and return early without capturing.
    final DomEventTarget? target = event.target;
    if (target != _viewTarget && target != _view.dom.platformViewsHost) {
      return;
    }
    final double? pointerId = event.pointerId;
    if (pointerId == null) {
      return;
    }
    try {
      _viewTarget.setPointerCapture(pointerId);
    } catch (_) {
      // Capture is best-effort. `setPointerCapture` throws if the pointer is
      // not active (as with synthetic events) or the element is disconnected.
      // The press itself has already been reported either way.
    }
  }

  @override
  void setup() {
    _addPointerEventListener(_viewTarget, 'pointerdown', (DomPointerEvent event) {
      final ui.PointerDeviceKind kind = _pointerTypeToDeviceKind(event.pointerType!);
      final int device = _getPointerId(event);
      final pointerData = <ui.PointerData>[];
      final _ButtonSanitizer sanitizer = _ensureSanitizer(device);
      final _SanitizedDetails? up = sanitizer.sanitizeMissingRightClickUp(
        buttons: event.buttons!.toInt(),
        kind: kind,
      );
      if (up != null) {
        _convertEventsToPointerData(data: pointerData, event: event, details: up);
      }
      final _SanitizedDetails down = sanitizer.sanitizeDownEvent(
        button: event.button.toInt(),
        buttons: event.buttons!.toInt(),
        kind: kind,
      );
      _convertEventsToPointerData(data: pointerData, event: event, details: down);
      if (event.pointerType == 'touch') {
        _downTouchDevices.add(device);
      }
      _callback(event, pointerData);
      _capturePointerIfFlutterContent(event);

      if (event.target == _viewTarget) {
        // Ensure smooth focus transitions between text fields within the Flutter view.
        // Without preventing the default and this delay, the engine may not have fully
        // rendered the next input element, leading to the focus incorrectly returning to
        // the main Flutter view instead.
        // A zero-length timer is sufficient in all tested browsers to achieve this.
        event.preventDefault();
        Timer(Duration.zero, () {
          EnginePlatformDispatcher.instance.requestViewFocusChange(
            viewId: _view.viewId,
            state: ui.ViewFocusState.focused,
            direction: ui.ViewFocusDirection.undefined,
          );
        });
      }
    });

    // Move event listeners are attached to `_globalTarget` rather than
    // `_viewTarget`. When a pointer is captured to `_viewTarget` on pointerdown,
    // its move events are routed to `_viewTarget` even over iframes and bubble
    // to `_globalTarget`. Pointers that are not captured (hovers, and presses on
    // platform views or the text editing host) must still be tracked, including
    // outside of the view, which a listener on `_viewTarget` alone would miss.
    //
    // TODO(dkwingsmt): Investigate whether we can configure the behavior for
    // `_viewTarget`. https://github.com/flutter/flutter/issues/157968
    _addPointerEventListener(_globalTarget, 'pointermove', (DomPointerEvent moveEvent) {
      final ui.PointerDeviceKind kind = _pointerTypeToDeviceKind(moveEvent.pointerType!);
      final int device = _getPointerId(moveEvent);
      final _ButtonSanitizer sanitizer = _ensureSanitizer(device);
      final pointerData = <ui.PointerData>[];
      final List<DomPointerEvent> expandedEvents = _expandEvents(moveEvent);
      for (final event in expandedEvents) {
        final _SanitizedDetails? up = sanitizer.sanitizeMissingRightClickUp(
          buttons: event.buttons!.toInt(),
          kind: kind,
        );
        if (up != null) {
          _convertEventsToPointerData(
            data: pointerData,
            event: event,
            details: up,
            pointerId: device,
            eventTarget: moveEvent.target,
          );
        }
        final _SanitizedDetails move = sanitizer.sanitizeMoveEvent(
          buttons: event.buttons!.toInt(),
          kind: kind,
        );
        _convertEventsToPointerData(
          data: pointerData,
          event: event,
          details: move,
          pointerId: device,
          eventTarget: moveEvent.target,
        );
      }
      _callback(moveEvent, pointerData);
    });

    _addPointerEventListener(_viewTarget, 'pointerleave', (DomPointerEvent event) {
      final ui.PointerDeviceKind kind = _pointerTypeToDeviceKind(event.pointerType!);
      final int device = _getPointerId(event);
      final _ButtonSanitizer sanitizer = _ensureSanitizer(device);
      final pointerData = <ui.PointerData>[];
      final _SanitizedDetails? details = sanitizer.sanitizeLeaveEvent(
        buttons: event.buttons!.toInt(),
        kind: kind,
      );
      if (details != null) {
        _convertEventsToPointerData(data: pointerData, event: event, details: details);
        _callback(event, pointerData);
      }
    }, checkModifiers: false);

    // TODO(dit): This must happen in the flutterViewElement, https://github.com/flutter/flutter/issues/116561
    _addPointerEventListener(_globalTarget, 'pointerup', (DomPointerEvent event) {
      final ui.PointerDeviceKind kind = _pointerTypeToDeviceKind(event.pointerType!);
      final int device = _getPointerId(event);
      if (_hasSanitizer(device)) {
        final pointerData = <ui.PointerData>[];
        final _SanitizedDetails? details = _getSanitizer(device)
            .sanitizeUpEvent(buttons: event.buttons?.toInt(), kind: kind);
        _removePointerIfUnhoverable(event);
        if (details != null) {
          _convertEventsToPointerData(data: pointerData, event: event, details: details);
          _callback(event, pointerData);
        }
      }
    });

    // TODO(dit): Synthesize a "cancel" event when 'pointerup' happens outside of the flutterViewElement, https://github.com/flutter/flutter/issues/116561

    // A browser fires cancel event if it concludes the pointer will no longer
    // be able to generate events (example: device is deactivated)
    _addPointerEventListener(_viewTarget, 'pointercancel', (DomPointerEvent event) {
      final ui.PointerDeviceKind kind = _pointerTypeToDeviceKind(event.pointerType!);
      final int device = _getPointerId(event);
      if (_hasSanitizer(device)) {
        final pointerData = <ui.PointerData>[];
        final _SanitizedDetails details = _getSanitizer(device).sanitizeCancelEvent(kind: kind);
        _removePointerIfUnhoverable(event);
        _convertEventsToPointerData(data: pointerData, event: event, details: details);
        _callback(event, pointerData);
      }
    }, checkModifiers: false);

    // The browser automatically releases pointer capture on `pointerup` and
    // `pointercancel`, so `releasePointerCapture` never needs to be called
    // explicitly. See
    // https://w3c.github.io/pointerevents/#implicit-release-of-pointer-capture
    //
    // However, capture can also be taken away without a `pointerup` or a
    // `pointercancel`, for example when the page calls `releasePointerCapture`
    // or captures the pointer to another element, or, in some browsers, when
    // the window loses focus. If buttons are still pressed, the press will
    // never be released, so cancel it. The event bubbles, so ignore captures
    // lost by descendants (such as platform view content); only the capture
    // this adapter set on the view root matters.
    _addPointerEventListener(_viewTarget, 'lostpointercapture', (DomPointerEvent event) {
      if (event.target != _viewTarget) {
        return;
      }
      final int device = _getPointerId(event);
      if (_hasSanitizer(device)) {
        final _ButtonSanitizer sanitizer = _getSanitizer(device);
        if (sanitizer.isPressed) {
          final pointerData = <ui.PointerData>[];
          final ui.PointerDeviceKind kind = _pointerTypeToDeviceKind(event.pointerType!);
          final _SanitizedDetails details = sanitizer.sanitizeCancelEvent(kind: kind);
          _removePointerIfUnhoverable(event);
          _convertEventsToPointerData(data: pointerData, event: event, details: details);
          _callback(event, pointerData);
        }
      }
    }, checkModifiers: false);

    // Safety net for touches the browser abandons without a `pointerup` or a
    // `pointercancel`. See [_cancelAbandonedTouches].
    addEventListener(_globalTarget, 'touchend', (DomEvent event) {
      _cancelAbandonedTouches(event as DomTouchEvent);
    });
    addEventListener(_globalTarget, 'touchcancel', (DomEvent event) {
      _cancelAbandonedTouches(event as DomTouchEvent);
    });

    _addWheelEventListener((DomEvent event) {
      _handleWheelEvent(event);
    });
  }

  /// Cancels touch pointers that the browser stopped reporting mid-gesture.
  ///
  /// iOS WebKit stops dispatching pointer events for a touch once it promotes
  /// that touch to a native gesture, such as dragging the caret inside a text
  /// field. It delivers neither `pointerup` nor `pointercancel`, so the
  /// framework is left with a pointer that never lifts, and any gesture
  /// recognizer tracking it is wedged forever.
  ///
  /// Observed on iOS 27; iOS 26 does not do it. Gated to iOS because the
  /// reconciliation below relies on WebKit behavior that other engines do not
  /// guarantee, in particular that a `Touch.identifier` equals its pointer
  /// event's `pointerId`. Despite its name, [isIosSafari] means WebKit on iOS,
  /// so the gate covers every browser on iOS, not just Safari.
  /// See: https://github.com/flutter/flutter/issues/188781
  ///
  /// On iOS WebKit, `touches` still reports the truth throughout: it lists the
  /// touches in contact with the surface, and drops an abandoned one once the
  /// finger leaves. Only the pointer events go missing. So any touch this class
  /// believes is down, but which the browser does not report as being on the
  /// surface, has been abandoned and must be cancelled.
  ///
  /// The cancel does not join the click debouncer's queue: it repairs an older
  /// pointer and must not be dropped by debouncing of a concurrent tap. Any
  /// queued events are flushed ahead of it, so the framework still sees the
  /// abandoned pointer's `down` before its `cancel`.
  void _cancelAbandonedTouches(DomTouchEvent event) {
    if (!isIosSafari || _downTouchDevices.isEmpty) {
      return;
    }

    final onSurface = <int>{
      for (final DomTouch touch in event.touches)
        if (touch.identifier?.toInt() case final int device) device,
    };
    final Set<int> stale = _downTouchDevices.difference(onSurface);
    if (stale.isEmpty) {
      return;
    }

    final pointerData = <ui.PointerData>[];
    final Duration timeStamp = _BaseAdapter._eventTimeStampToDuration(event.timeStamp!);
    for (final device in stale) {
      _sanitizers.remove(device);
      // `convert` defaults `change` to `PointerChange.cancel`. It also replaces
      // a cancel's coordinates with the pointer's last known location, so no
      // position is supplied here.
      _pointerDataConverter.convert(
        pointerData,
        viewId: _view.viewId,
        timeStamp: timeStamp,
        signalKind: ui.PointerSignalKind.none,
        device: device,
        pressureMax: 1.0,
      );
    }
    _downTouchDevices.removeAll(stale);

    PointerBinding.clickDebouncer.flushAndSend(pointerData);
  }

  // For each event that is de-coalesced from `event` and described in
  // `details`, convert it to pointer data and store in `data`.
  void _convertEventsToPointerData({
    required List<ui.PointerData> data,
    required DomPointerEvent event,
    required _SanitizedDetails details,
    // `pointerId` and `eventTarget` are optional but useful when it's not
    // desired to get those values from the event object. For example, when the
    // event is a coalesced event.
    int? pointerId,
    DomEventTarget? eventTarget,
  }) {
    final double tilt = _computeHighestTilt(event);
    final Duration timeStamp = _BaseAdapter._eventTimeStampToDuration(event.timeStamp!);
    final num? pressure = event.pressure;
    final ui.Offset offset = computeEventOffsetToTarget(event, _view, eventTarget: eventTarget);
    _pointerDataConverter.convert(
      data,
      viewId: _view.viewId,
      change: details.change,
      timeStamp: timeStamp,
      kind: details.kind,
      signalKind: ui.PointerSignalKind.none,
      device: pointerId ?? _getPointerId(event),
      physicalX: offset.dx * _view.devicePixelRatio,
      physicalY: offset.dy * _view.devicePixelRatio,
      buttons: details.buttons,
      pressure: pressure == null ? 0.0 : pressure.toDouble(),
      pressureMax: 1.0,
      tilt: tilt,
    );
  }

  List<DomPointerEvent> _expandEvents(DomPointerEvent event) {
    // For browsers that don't support `getCoalescedEvents`, we fallback to
    // using the original event.
    if (event.has('getCoalescedEvents')) {
      final List<DomPointerEvent> coalescedEvents = event
          .getCoalescedEvents()
          .cast<DomPointerEvent>();
      // Some events don't perform coalescing, so they return an empty list. In
      // that case, we also fallback to using the original event.
      if (coalescedEvents.isNotEmpty) {
        return coalescedEvents;
      }
    }
    // Important: coalesced events lack the `eventTarget` property (because they're
    // being handled in a deferred way).
    //
    // See the "Note" here: https://developer.mozilla.org/en-US/docs/Web/API/Event/currentTarget
    return <DomPointerEvent>[event];
  }

  ui.PointerDeviceKind _pointerTypeToDeviceKind(String pointerType) {
    return switch (pointerType) {
      'mouse' => ui.PointerDeviceKind.mouse,
      'pen' => ui.PointerDeviceKind.stylus,
      'touch' => ui.PointerDeviceKind.touch,
      _ => ui.PointerDeviceKind.unknown,
    };
  }

  int _getPointerId(DomPointerEvent event) {
    // All mouse pointer events are given `_mouseDeviceId`, including wheel
    // events, because wheel events might come before any other PointerEvents,
    // and wheel PointerEvents don't contain pointerIds.
    return switch (_pointerTypeToDeviceKind(event.pointerType!)) {
      ui.PointerDeviceKind.mouse => _mouseDeviceId,

      ui.PointerDeviceKind.stylus || ui.PointerDeviceKind.invertedStylus => _stylusDeviceId,

      // Trackpad processing doesn't call this function.
      ui.PointerDeviceKind.trackpad => throw Exception('Unreachable'),

      ui.PointerDeviceKind.touch || ui.PointerDeviceKind.unknown => event.pointerId!.toInt(),
    };
  }

  /// Tilt angle is -90 to + 90. Take maximum deflection and convert to radians.
  double _computeHighestTilt(DomPointerEvent e) =>
      (e.tiltX!.abs() > e.tiltY!.abs() ? e.tiltX : e.tiltY)! / 180.0 * math.pi;
}
