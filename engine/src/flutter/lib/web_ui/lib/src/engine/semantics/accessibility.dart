// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import '../dom.dart';
import '../services.dart';
import '../util.dart';

/// Determines the assertiveness level of the accessibility announcement.
///
/// It is used to set the priority with which assistive technology should treat announcements.
///
/// The order of this enum must match the order of the values in semantics_event.dart in framework.
enum Assertiveness { polite, assertive }

/// Duration for which a live message will be present in the DOM for the screen
/// reader to announce it.
///
/// This was determined by trial and error with some extra buffer added.
Duration liveMessageDuration = const Duration(milliseconds: 300);

/// Sets [liveMessageDuration] to reduce the delay in tests.
void setLiveMessageDurationForTest(Duration duration) {
  liveMessageDuration = duration;
}

/// Makes accessibility announcements using `aria-live` DOM elements.
class AccessibilityAnnouncements {
  /// Creates a new instance with its own DOM elements used for announcements.
  factory AccessibilityAnnouncements({required DomElement hostElement}) {
    final DomHTMLElement politeElement = _createElement(Assertiveness.polite);
    final DomHTMLElement assertiveElement = _createElement(Assertiveness.assertive);
    hostElement.append(politeElement);
    hostElement.append(assertiveElement);
    return AccessibilityAnnouncements._(hostElement, politeElement, assertiveElement);
  }

  AccessibilityAnnouncements._(this._hostElement, this._politeElement, this._assertiveElement);

  /// The announcement host: the element the live elements belong in whenever no
  /// modal dialog needs them.
  final DomElement _hostElement;

  /// A live region element with `aria-live` set to "polite", used to announce
  /// accouncements politely.
  final DomHTMLElement _politeElement;

  /// A live region element with `aria-live` set to "assertive", used to announce
  /// accouncements assertively.
  final DomHTMLElement _assertiveElement;

  /// Whether to append a non-breaking space to the end of the message
  /// before outputting it.
  ///
  /// It's used to work around a VoiceOver bug where announcing the same message
  /// repeatedly results in subsequent messages not being announced despite the
  /// fact that the previous announcement was already removed from the DOM a
  /// long while back. See https://github.com/flutter/flutter/issues/142250.
  bool _appendSpace = false;

  /// The pending restore of the polite live element: the timer that clears its
  /// text and moves it back to the announcement host.
  Timer? _politeRestoreTimer;

  /// The pending restore of the assertive live element: the timer that clears
  /// its text and moves it back to the announcement host.
  Timer? _assertiveRestoreTimer;

  /// Looks up the element used to announce messages of the given [assertiveness].
  DomHTMLElement ariaLiveElementFor(Assertiveness assertiveness) {
    return switch (assertiveness) {
      Assertiveness.polite => _politeElement,
      Assertiveness.assertive => _assertiveElement,
    };
  }

  /// Makes an accessibity announcement from a message sent by the framework
  /// over the 'flutter/accessibility' channel.
  ///
  /// The encoded message is passed as [data], and will be decoded using [codec].
  void handleMessage(StandardMessageCodec codec, ByteData? data) {
    final inputMap = codec.decodeMessage(data) as Map<dynamic, dynamic>;
    final Map<dynamic, dynamic> dataMap = inputMap.readDynamicJson('data');
    final String? message = dataMap.tryString('message');
    if (message != null && message.isNotEmpty) {
      /// The default value for assertiveness is `polite`.
      final int assertivenessIndex = dataMap.tryInt('assertiveness') ?? 0;
      final Assertiveness assertiveness = Assertiveness.values[assertivenessIndex];
      announce(message, assertiveness);
    }
  }

  /// Makes an accessibility announcement using an `aria-live` element.
  ///
  /// [message] is the text of the announcement.
  ///
  /// [assertiveness] controls how interruptive the announcement is.
  void announce(String message, Assertiveness assertiveness) {
    // When a modal dialog is present (aria-modal="true"), screen readers ignore
    // content outside the dialog. To ensure announcements are heard, we temporarily
    // move the EXISTING aria-live element INTO the topmost modal dialog, make the
    // announcement, then move it back to the announcement host. This works because
    // VoiceOver already knows about the existing aria-live element from when the
    // page loaded.
    //
    // The live element is placed on every announcement, and always restored to
    // the announcement host rather than to whatever parent it had at call time.
    // An earlier announcement may have left it in a dialog that is still open, or
    // in one that has since been removed from the DOM together with it.
    //
    // See: https://github.com/flutter/flutter/issues/179076
    // See: https://github.com/flutter/flutter/issues/198430
    final DomHTMLElement ariaLiveElement = ariaLiveElementFor(assertiveness);
    final DomElement targetParent = _findTopmostModalDialog() ?? _hostElement;
    if (ariaLiveElement.parentElement != targetParent) {
      targetParent.append(ariaLiveElement);
    }

    // See the doc-comment for [_appendSpace] for the rationale.
    final messageText = _appendSpace ? '$message\u00A0' : message;
    _appendSpace = !_appendSpace;

    // We use Timer with Duration.zero to defer setting the announcement text
    // to the next event loop iteration. This is critical for VoiceOver to work
    // correctly: when a button is clicked, VoiceOver immediately starts processing
    // the button's accessible name. If we set the aria-live text synchronously
    // (in the same event loop tick), VoiceOver may not have yet committed the
    // button label to its speech queue, causing the announcement to replace or
    // interfere with the button label. By deferring to the next tick, VoiceOver
    // has time to queue the button label first, and then our announcement is
    // properly queued after it.
    //
    // See: https://github.com/flutter/flutter/issues/179076
    Timer(Duration.zero, () {
      ariaLiveElement.text = messageText;
    });

    // Only the latest announcement of each assertiveness level owns the pending
    // restore, so an earlier timer cannot clear the text or move the live
    // element out of a dialog while a later message is still being read.
    final restoreTimer = Timer(liveMessageDuration, () {
      ariaLiveElement.text = '';
      if (ariaLiveElement.parentElement != _hostElement) {
        _hostElement.append(ariaLiveElement);
      }
    });
    switch (assertiveness) {
      case Assertiveness.polite:
        _politeRestoreTimer?.cancel();
        _politeRestoreTimer = restoreTimer;
      case Assertiveness.assertive:
        _assertiveRestoreTimer?.cancel();
        _assertiveRestoreTimer = restoreTimer;
    }
  }

  static DomElement? _findTopmostModalDialog() {
    final List<DomElement> modalElements = domDocument
        .querySelectorAll('[aria-modal="true"]')
        .toList();
    if (modalElements.isEmpty) {
      return null;
    }
    return modalElements.last;
  }

  static DomHTMLElement _createElement(Assertiveness assertiveness) {
    final ariaLiveValue = (assertiveness == Assertiveness.assertive) ? 'assertive' : 'polite';
    final liveRegion = createDomElement('flt-announcement-$ariaLiveValue') as DomHTMLElement;
    liveRegion.style
      ..position = 'fixed'
      ..overflow = 'hidden'
      ..transform = 'translate(-99999px, -99999px)'
      ..width = '1px'
      ..height = '1px';
    liveRegion.setAttribute('aria-live', ariaLiveValue);
    return liveRegion;
  }
}
