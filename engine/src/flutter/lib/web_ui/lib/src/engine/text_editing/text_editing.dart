// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../browser_detection.dart' show isIosSafari;
import '../configuration.dart';
import '../dom.dart';
import '../mouse/prevent_default.dart';
import '../platform_dispatcher.dart';
import '../semantics.dart';
import '../services.dart';
import '../text/paragraph.dart';
import '../util.dart';
import '../view_embedder/flutter_view_manager.dart';
import '../window.dart';
import 'autofill_hint.dart';
import 'composition_aware_mixin.dart';
import 'input_action.dart';
import 'input_type.dart';
import 'text_capitalization.dart';

/// Make the content editable span visible to facilitate debugging.
bool _debugVisibleTextEditing = false;

/// Set this to `true` to print when text input commands are scheduled and run.
bool _debugPrintTextInputCommands = false;

/// The `keyCode` of the "Enter" key.
const int _kReturnKeyCode = 13;

/// Offset in pixels to place an element outside of the screen.
const int offScreenOffset = -9999;

/// Blink and Webkit engines, bring an overlay on top of the text field when it
/// is autofilled.
bool browserHasAutofillOverlay() =>
    ui_web.browser.browserEngine == ui_web.BrowserEngine.blink ||
    ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit;

/// `transparentTextEditing` class is configured to make the autofill overlay
/// transparent.
const String transparentTextEditingClass = 'transparentTextEditing';

/// How long to wait before treating a blur that named no incoming element as a
/// real focus loss.
///
/// Several browser behaviors blur transiently and restore focus a moment later:
/// backgrounding a tab fires blur before `visibilitychange`, and on iOS a
/// native caret or selection drag blurs the input mid-gesture before WebKit
/// refocuses it. Waiting this long lets those settle before the engine acts.
///
/// Shared by [DefaultTextEditingStrategy.handleBlur] and [ViewFocusBinding],
/// which defer the same gesture and must not disagree about the window.
/// [ViewFocusBinding] also waits this long while a password manager steps
/// between the fields of an autofill form.
const Duration kTransientBlurSettleDelay = Duration(milliseconds: 100);

/// Marks the `<form>` the engine builds for an autofill group with more than one
/// field. A password manager steps between the fields of such a form while it
/// fills it, which is what [ViewFocusBinding] defers its unfocused report for.
const String autofillFormClass = 'flt-autofill-form';

void _emptyCallback(dynamic _) {}

/// The smallest font size that does not make iOS zoom the page.
///
/// iOS zooms when it focuses an editable element whose font size is below this,
/// and leaves the page zoomed afterwards.
///
/// See:
/// * https://github.com/flutter/flutter/issues/192327
/// * https://github.com/flutter/flutter/issues/196959
const double iosMinimumEditableFontSize = 16.0;

/// Raises [element]'s font size to [iosMinimumEditableFontSize] on iOS when
/// [frameworkFontSize] is smaller than that, or absent.
///
/// iOS zooms the whole page when it focuses an editable element below the
/// threshold, and leaves it zoomed. The element is invisible, so enlarging a
/// small size changes nothing the user sees, and a larger framework size is kept
/// as it is.
///
/// Called both at element creation (when no framework style has arrived yet and
/// the element would fall back to the browser default, 11px on iOS) and from
/// [EditableTextStyle.applyToDomElement] after the inline `font` shorthand is
/// written, because the framework font size may be below the threshold.
///
/// Assigning `font-size` as a longhand after that inline `font` shorthand
/// overrides only the size and leaves the rest of the shorthand alone. It also
/// has to be set on the element rather than in the global stylesheet, because an
/// inline declaration outranks any stylesheet rule.
void applyIosMinimumFontSize(DomHTMLElement element, double? frameworkFontSize) {
  if (!isIosSafari) {
    return;
  }
  final double effectiveFontSize = math.max(iosMinimumEditableFontSize, frameworkFontSize ?? 0.0);
  element.style.fontSize = '${effectiveFontSize}px';
}

/// These style attributes are constant throughout the life time of an input
/// element.
///
/// They are assigned once during the creation of the DOM element.
void _setStaticStyleAttributes(DomHTMLElement domElement) {
  domElement.classList.add(HybridTextEditing.textEditingClass);

  final DomCSSStyleDeclaration elementStyle = domElement.style;
  elementStyle
    // Prevent (forced-colors: active) from making our invisible text fields visible.
    // For more details, see: https://developer.mozilla.org/en-US/docs/Web/CSS/forced-color-adjust
    ..setProperty('forced-color-adjust', 'none')
    ..whiteSpace = 'pre-wrap'
    ..position = 'absolute'
    ..top = '0'
    ..left = '0'
    ..margin = '0'
    ..padding = '0'
    ..opacity = '1'
    ..color = 'transparent'
    ..backgroundColor = 'transparent'
    ..background = 'transparent'
    // This property makes the input's blinking cursor transparent.
    ..caretColor = 'transparent'
    ..outline = 'none'
    ..border = 'none'
    ..resize = 'none'
    ..textShadow = 'none'
    ..overflow = 'hidden'
    ..transformOrigin = '0 0 0';

  // Seed the iOS font-size floor so focusing the element before the first
  // [EditableTextStyle] arrives cannot fall back to WebKit's 11px default and
  // zoom the page.
  applyIosMinimumFontSize(domElement, null);

  if (browserHasAutofillOverlay()) {
    domElement.classList.add(transparentTextEditingClass);
  }

  if (_debugVisibleTextEditing) {
    elementStyle
      ..color = 'purple'
      ..outline = '1px solid purple';
  }
}

/// Password managers and browser autofill skip inputs that are effectively
/// zero-sized, so the invisible autofill proxies are floored to this small but
/// non-trivial size to keep them detectable. This only raises a floor and never
/// shrinks a normally sized field.
const String _kAutofillFieldMinWidth = '40px';
const String _kAutofillFieldMinHeight = '20px';

/// Sets attributes to hide autofill elements.
///
/// These style attributes are constant throughout the life time of an input
/// element.
///
/// They are assigned once during the creation of the DOM element.
void _styleAutofillElements(
  DomHTMLElement domElement, {
  bool isOffScreen = false,
  bool shouldHideElement = true,
  bool shouldDisablePointerEvents = false,
}) {
  final DomCSSStyleDeclaration elementStyle = domElement.style;
  elementStyle
    ..whiteSpace = 'pre-wrap'
    ..margin = '0'
    ..padding = '0'
    ..opacity = '1'
    ..color = 'transparent'
    ..backgroundColor = 'transparent'
    ..background = 'transparent'
    ..outline = 'none'
    ..border = 'none'
    ..resize = 'none'
    ..textShadow = 'transparent'
    ..transformOrigin = '0 0 0';

  if (isOffScreen) {
    elementStyle
      ..top = '${offScreenOffset}px'
      ..left = '${offScreenOffset}px';
  }

  if (shouldHideElement) {
    // The form, its submit button and, in semantics mode off WebKit, the
    // non-focused fields take this branch. 1px rather than 0 keeps a minimal
    // layout box (see https://github.com/flutter/flutter/issues/71275). Clear
    // any min floor first so it cannot override the 1px.
    elementStyle
      ..setProperty('min-width', '0px')
      ..setProperty('min-height', '0px')
      ..width = '1px'
      ..height = '1px';
  } else {
    // Discoverable (but invisible) autofill fields must be big enough for
    // password managers to treat them as real fields rather than skip them as
    // effectively zero-sized. The framework editable geometry can report a 1px
    // size, so floor it with min-width/min-height. This never shrinks a
    // normally-sized field.
    elementStyle
      ..setProperty('min-width', _kAutofillFieldMinWidth)
      ..setProperty('min-height', _kAutofillFieldMinHeight);
  }

  if (shouldDisablePointerEvents) {
    elementStyle.pointerEvents = 'none';
  }

  if (browserHasAutofillOverlay()) {
    domElement.classList.add(transparentTextEditingClass);
  }

  /// This property makes the input's blinking cursor transparent.
  elementStyle.setProperty('caret-color', 'transparent');
}

void _ensureEditingElementInView(DomElement element, int viewId) {
  final bool isAlreadyAppended = element.isConnected ?? false;
  if (!isAlreadyAppended) {
    // If the element is not already appended to a view, we don't need to move
    // it anywhere.
    return;
  }

  final FlutterViewManager viewManager = EnginePlatformDispatcher.instance.viewManager;
  final EngineFlutterView? currentView = viewManager.findViewForElement(element);
  if (currentView == null) {
    // For some reason, the input element was in the DOM, but it wasn't part of
    // any Flutter view. Should we throw?
    return;
  }

  if (currentView.viewId != viewId) {
    _insertEditingElementInView(element, viewId);
  }
}

void _insertEditingElementInView(DomElement element, int viewId) {
  final FlutterViewManager viewManager = EnginePlatformDispatcher.instance.viewManager;
  final EngineFlutterView? view = viewManager[viewId];
  assert(
    view != null,
    'Could not find View with id $viewId. This should never happen, please file a bug!',
  );
  final DomElement host = view!.dom.textEditingHost;
  // Do not cause DOM disturbance unless necessary. Doing superfluous DOM operations may seem
  // harmless, but it actually causes focus changes that could break things.
  if (!host.contains(element)) {
    host.append(element);
  }
}

/// Form that contains all the fields in the same AutofillGroup.
///
/// An [EngineAutofillForm] will only be constructed when autofill is enabled
/// (the default) on the current input field. See the [fromFrameworkMessage]
/// static method.
class EngineAutofillForm {
  EngineAutofillForm({
    required this.viewId,
    required this.items,
    required this.formIdentifier,
    required this.focusedElementId,
    this.associateFocusedElementByAttribute = false,
  });

  DomHTMLFormElement? formElement;

  final elements = <String, DomHTMLElement>{};

  final Map<String, String> _lastSentAutofillText = <String, String>{};

  final Map<String, String> _lastFrameworkText = <String, String>{};

  final Map<String, FieldItem> items;

  /// Identifier for the form.
  ///
  /// It is constructed by concatenating unique ids of input elements on the
  /// form.
  ///
  /// It is used for storing the form until submission.
  /// See [dormantForms].
  final String formIdentifier;

  /// The ID of the view that this form is rendered into.
  final int viewId;

  final String focusedElementId;

  /// Whether the real focused text field lives outside [formElement] and is
  /// associated with it via the HTML `form` attribute.
  ///
  /// This is used by semantics mode, where moving the real text field into the
  /// form would break accessibility traversal.
  final bool associateFocusedElementByAttribute;

  bool get _isSafariStrategy =>
      textEditing.strategy is SafariDesktopTextEditingStrategy ||
      textEditing.strategy is IOSTextEditingStrategy;

  /// Whether the current browser engine is WebKit (Safari and all iOS
  /// browsers).
  ///
  /// WebKit's own autofill refuses an input that is zero-sized. Other engines'
  /// built-in autofill tolerates one, but password manager extensions do not on
  /// any engine (see [_hideNonFocusedFields]). On WebKit only the focused field
  /// takes pointer events. An engine check is used rather than the active text
  /// editing strategy because in semantics mode the active strategy is
  /// [SemanticsTextEditingStrategy], not the Safari/iOS strategy, so the
  /// strategy type alone would miss WebKit there.
  bool get _isWebKit => ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit;

  /// Whether the non-focused fields are hidden instead of keeping a real size.
  ///
  /// Outside semantics mode every field keeps a real size, because password
  /// managers skip a field too small to see. In semantics mode they are hidden
  /// off WebKit.
  bool get _hideNonFocusedFields => associateFocusedElementByAttribute && !_isWebKit;

  /// Stable DOM id for the form, used so a focused element that lives outside
  /// the form, in semantics mode, can be associated with it via the HTML `form`
  /// attribute.
  ///
  /// Derived from [formIdentifier] so it stays the same when the form goes
  /// dormant and is woken again by a new instance, and so that distinct
  /// identifiers map to distinct ids. The latter matters when multiple autofill
  /// forms coexist in one document, for example multi-view, multiple autofill
  /// groups, or a dormant form left in the DOM, where a focused element must
  /// never be associated with the wrong form.
  String get formDomId => 'flt-af-$formIdentifier';

  /// Creates an [EngineAutofillForm] from the JSON representation of a Flutter
  /// framework `TextInputConfiguration` object.
  ///
  /// The `focusedElementAutofill` argument corresponds to the "autofill" field
  /// in a `TextInputConfiguration`. Not having this field indicates autofill
  /// is explicitly disabled on the text field by the developer.
  ///
  /// The `fields` argument corresponds to the "fields" field in a
  /// `TextInputConfiguration`.
  ///
  /// Returns null if autofill is disabled for the input field.
  static EngineAutofillForm? fromFrameworkMessage(
    int viewId,
    Map<String, dynamic>? focusedElementAutofill,
    List<dynamic>? fields,
  ) {
    // Autofill value will be null if the developer explicitly disables it on
    // the input field.
    if (focusedElementAutofill == null) {
      return null;
    }

    final items = <String, FieldItem>{};

    // If there is only one text field in the autofill model, `fields` will be
    // null. `focusedElementAutofill` contains the information about the one
    // text field.
    if (fields != null) {
      for (final Map<String, dynamic> field in fields.cast<Map<String, dynamic>>()) {
        final autofillInfo = AutofillInfo.fromFrameworkMessage(
          field.readJson('autofill'),
          textCapitalization: TextCapitalizationConfig.fromInputConfiguration(
            field.readString('textCapitalization'),
          ),
        );

        final EngineInputType inputType = EngineInputType.fromName(
          field.readJson('inputType').readString('name'),
        );

        items[autofillInfo.uniqueIdentifier] = FieldItem(
          inputType: inputType,
          autofillInfo: autofillInfo,
        );
      }
    } else {
      final autofillInfo = AutofillInfo.fromFrameworkMessage(focusedElementAutofill);

      // Any `inputType` is okay here since this will not be used to create the focused element
      // here. The focused element is a special case that is created outside of the
      // `EngineAutofillForm`.
      const EngineInputType inputType = EngineInputType.none;

      items[autofillInfo.uniqueIdentifier] = FieldItem(
        inputType: inputType,
        autofillInfo: autofillInfo,
      );
    }

    return EngineAutofillForm(
      viewId: viewId,
      items: items,
      formIdentifier: _getFormIdentifier(items),
      focusedElementId: focusedElementAutofill.readString('uniqueIdentifier'),
    );
  }

  EngineAutofillForm copyWith({bool? associateFocusedElementByAttribute}) {
    return EngineAutofillForm(
      viewId: viewId,
      items: items,
      formIdentifier: formIdentifier,
      focusedElementId: focusedElementId,
      associateFocusedElementByAttribute:
          associateFocusedElementByAttribute ?? this.associateFocusedElementByAttribute,
    );
  }

  static String _getFormIdentifier(Map<String, FieldItem> items) {
    final ids = <String>[];
    for (final FieldItem item in items.values) {
      ids.add(item.autofillInfo.uniqueIdentifier);
    }

    ids.sort();
    return ids.join('*');
  }

  /// Wakes up the form with the given focused element.
  ///
  /// The [focusedElement] is inserted into the form, replacing the old focused
  /// element.
  ///
  /// When [associateFocusedElementByAttribute] is true (semantics mode), the focused
  /// element is a real `<input>` owned by the semantics tree and must stay in
  /// its `<flt-semantics>` node. Moving it into the form regressed a11y tab
  /// traversal (see flutter/flutter#180652).
  /// Instead it is linked to the form via the HTML `form` attribute, and any
  /// synthetic placeholder previously created for that field is removed so the
  /// field is represented in the form exactly once.
  void wakeUp(DomHTMLElement focusedElement, AutofillInfo focusedAutofill) {
    // Since we're disabling pointer events on the form to fix Safari autofill,
    // we need to explicitly set pointer events on the active input element in
    // order to calculate the correct pointer event offsets.
    // See: https://github.com/flutter/flutter/issues/136006
    if (_isSafariStrategy) {
      focusedElement.style.pointerEvents = 'all';
    }

    EngineAutofillForm? existingForm = dormantForms[formIdentifier];
    if (existingForm != null &&
        existingForm.associateFocusedElementByAttribute != associateFocusedElementByAttribute) {
      existingForm._cancelPendingPark();
      existingForm.formElement?.remove();
      dormantForms.remove(formIdentifier);
      existingForm = null;
    }

    final firstWakeUp = formElement == null;

    if (firstWakeUp) {
      assert(elements.isEmpty);

      if (existingForm != null) {
        // If the form already has a dormant DOM element, let's use it instead of creating a new one.
        formElement = existingForm.formElement;
        elements.addAll(existingForm.elements);
        // Carry over the per-field tracking so the reused form remembers the
        // last framework value and the last value forwarded for each field.
        // Each text input connection builds a new form instance, so without
        // this the tracking would reset on every focus change and the form
        // could not tell a programmatic framework update apart from a browser
        // autofill.
        _lastFrameworkText.addAll(existingForm._lastFrameworkText);
        _lastSentAutofillText.addAll(existingForm._lastSentAutofillText);
        // The adopted DOM elements still carry the dormant instance's
        // listeners (goDormant deliberately keeps them so a late fill on the
        // dormant form is not lost). This instance rebinds its own below in
        // attachPersistentFormListeners; cancel the old ones so listener sets
        // do not accumulate across focus cycles and, more importantly, so the
        // old instance's listener for what is now the focused field does not
        // re-forward the user's typing as an autofill. That listener was
        // bound when the field was not focused, so it forwards
        // unconditionally, and _sendAutofillEditingState collapses the
        // selection to the end of the text on every keystroke.
        existingForm._cancelFormSubscriptions();
        existingForm._cancelPendingPark();
      } else {
        formElement = _createFormElementAndFields(focusedElement, focusedAutofill);
        _insertEditingElementInView(formElement!, viewId);
      }
    }

    if (associateFocusedElementByAttribute) {
      // Promote the focused field to its real (semantics-owned) element: drop
      // any synthetic placeholder so the field is not submitted twice, then
      // link the real element to the form by attribute.
      final DomElement? synthetic = elements[focusedAutofill.uniqueIdentifier];
      if (synthetic != null && synthetic != focusedElement) {
        synthetic.remove();
      }
      elements.remove(focusedAutofill.uniqueIdentifier);
      focusedElement.setAttribute('form', formDomId);
    } else if (!formElement!.contains(focusedElement)) {
      // There's potentially a new focused element that needs to be inserted
      // into the existing form.
      //
      // Do not cause DOM disturbance unless necessary. Doing superfluous DOM
      // operations may seem harmless, but it actually causes focus changes that
      // could break things.
      //
      // Find the matching element and replace it with the new focused element.
      final DomHTMLElement oldFocusedElement = elements[focusedAutofill.uniqueIdentifier]!;
      // Before discarding the old focused element, salvage any value the browser
      // autofilled into it while it was blurred (e.g. a mobile password manager
      // filling the field the user tapped). The element is about to be
      // replaced, so this is the only chance to forward that value.
      final oldDomState = EditingState.fromDomElement(oldFocusedElement);
      final String frameworkText = focusedAutofill.editingState.text;
      if (oldDomState.text.isNotEmpty &&
          oldDomState.text != frameworkText &&
          oldDomState.text != _lastSentAutofillText[focusedAutofill.uniqueIdentifier]) {
        _sendAutofillEditingState(focusedAutofill.uniqueIdentifier, oldDomState);
      }
      elements[focusedAutofill.uniqueIdentifier] = focusedElement;
      oldFocusedElement.replaceWith(focusedElement);
    }

    // The elements are reused from one connection to the next (see
    // _reuseDormantAutofillElementOrCreate), so which one is the focused field
    // changes while the elements stay. Everything that depends on it is set
    // here, for every field, on every wake.
    for (final MapEntry<String, DomHTMLElement> entry in elements.entries) {
      final isFocused = entry.key == focusedAutofill.uniqueIdentifier;
      final DomHTMLElement element = entry.value;
      // On WebKit only the focused field takes pointer events. Elsewhere every
      // field stays hit-testable, because password managers confirm a field by
      // hit-testing it.
      element.style.pointerEvents = isFocused || !_isWebKit ? 'all' : 'none';
      // That also makes the other fields targets for real taps. Suppress the
      // default action, so a tap does not move the browser's focus to an
      // invisible field. A manager focuses a field with .focus(), which fires
      // no pointer event, and the tap still reaches the app (see
      // computeEventOffsetToTarget).
      for (final type in const <String>['pointerdown', 'mousedown']) {
        if (isFocused) {
          element.removeEventListener(type, preventDefaultListener);
        } else {
          element.addEventListener(type, preventDefaultListener);
        }
      }
      // Show the mouse cursor the framework set on the view, not the text
      // cursor of an input, over whatever the fields cover.
      element.style.setProperty('cursor', 'inherit');
      // The focused field stays interactive (its tabIndex is set in
      // _reuseDormantAutofillElementOrCreate); the others are kept discoverable
      // for password managers but out of the tab order.
      if (isFocused) {
        element.removeAttribute('aria-hidden');
      } else {
        element.tabIndex = -1;
        _hideSyntheticElementFromAssistiveTechnology(element);
      }
    }

    _updateFieldValues();
    attachPersistentFormListeners();
    scanForAutofilledValues();
  }

  /// Whether focus left the form to something that is not a DOM element, as a
  /// password manager's menu does while it fills the form.
  ///
  /// While this is set the fields are held at their current positions instead
  /// of tracking the browser's scroll and relayout. Some extension overlays race
  /// their own DOM insertion when the page mutates the tree mid-fill, so holding
  /// still avoids interfering with them. The filled values still arrive through
  /// the input and change listeners.
  bool _fillWindowActive = false;

  /// Whether this form instance has been deactivated ([goDormant]) and its
  /// focused field no longer has a live connection. While dormant, the
  /// persistent listeners forward the focused field's events too; while live,
  /// the focused field is delivered by
  /// [DefaultTextEditingStrategy.handleChange] instead.
  bool _isDormant = false;

  /// Whether the fields are held still for a fill. See [beginFillWindow].
  bool get fillWindowActive => _fillWindowActive;

  /// The focused field's latest placement, received while the fill window held
  /// the fields still. See [holdPlacement].
  EditableTextGeometry? _heldPlacement;

  /// Holds the fields still while focus is away from the form, as when a
  /// password manager's menu takes it to fill the form.
  ///
  /// Ended by [endFillWindow] when any field of the form or the page gets the
  /// focus, or when the form goes dormant: an event boundary, not a timeout.
  void beginFillWindow() {
    _fillWindowActive = true;
  }

  /// Defers [geometry] for the focused field until the fill window ends, so a
  /// resize or scroll during a fill is applied late instead of lost.
  void holdPlacement(EditableTextGeometry geometry) {
    _heldPlacement = geometry;
  }

  /// Ends the window opened by [beginFillWindow], so placement resumes.
  ///
  /// A placement held during the window is applied now, to the focused field
  /// and the fields clustered under it. It moves them but not the focus: the
  /// manager may have just focused another field to fill it.
  void endFillWindow() {
    _fillWindowActive = false;
    final EditableTextGeometry? held = _heldPlacement;
    _heldPlacement = null;
    final DomHTMLElement? focused = elements[focusedElementId];
    if (held != null && focused != null) {
      held.applyToDomElement(focused);
      clusterNonFocusedFieldsAt(focused);
    }
  }

  /// Positions the non-focused proxies right next to the focused field.
  ///
  /// Only the focused field receives an on-screen geometry (transform) from the
  /// framework; without help the other proxies sit at the form origin, far away.
  /// Some password managers then fail to associate the far-away field and fill
  /// only the focused one. Stacking the siblings just under the focused field,
  /// at the same size, presents an adjacent login form they fill completely.
  ///
  /// The siblings share the focused field's containing block and take its
  /// transform, moved down by whole rows in the field's own coordinates. So
  /// they follow the field wherever the page places the view, including under
  /// a transformed ancestor, and turn and scale with it.
  ///
  /// Called after the geometry transform has been applied to [focusedElement].
  void clusterNonFocusedFieldsAt(DomHTMLElement focusedElement) {
    // Held still during a fill; see beginFillWindow.
    if (_fillWindowActive) {
      return;
    }
    // Rows are as tall as the field's box, min-height floor included.
    final int rowHeight = focusedElement.offsetHeight.toInt();
    // Not laid out yet, so there is nothing reliable to anchor to.
    if (rowHeight == 0) {
      return;
    }
    final DomCSSStyleDeclaration focusedStyle = focusedElement.style;
    final String fieldTransform = focusedStyle.transform == 'none' ? '' : focusedStyle.transform;
    // Row 0 is the focused field; the others take the rows below it.
    var row = 1;
    for (final DomHTMLElement element in elements.values) {
      if (identical(element, focusedElement)) {
        continue;
      }
      element.style
        ..position = 'absolute'
        ..top = '0'
        ..left = '0'
        ..width = focusedStyle.width
        ..height = focusedStyle.height
        ..transform = '$fieldTransform translateY(${row * rowHeight}px)'.trim();
      row++;
    }
  }

  /// Demotes a field that is losing focus in semantics mode back to a synthetic
  /// in-form placeholder.
  ///
  /// In semantics mode the focused field is represented by its real element via
  /// the `form` attribute (see [wakeUp]). When it blurs, the real element must
  /// be detached from the form and replaced by a synthetic element carrying its
  /// last value, so the field still participates in form submission (credential
  /// save via `TextInput.finishAutofillContext`) and stays grouped when another
  /// field in the group is focused.
  void demoteFocusedToSynthetic(DomHTMLElement realElement, AutofillInfo autofill) {
    realElement.removeAttribute('form');
    final String id = autofill.uniqueIdentifier;
    final FieldItem? field = items[id];
    if (field == null || formElement == null) {
      return;
    }
    if (elements[id] != null && elements[id] != realElement) {
      // A synthetic placeholder already represents this field.
      return;
    }
    // The -1 tab index value makes this element not reachable by keyboard.
    final DomHTMLElement synthetic = field.inputType.createDomElement()..tabIndex = -1;
    field.autofillInfo.applyToDomElement(synthetic);
    // Preserve the value the user (or autofill) just put in the real element so
    // the field still submits correctly for credential save.
    EditingState.fromDomElement(realElement).applyTextToDomElement(synthetic);
    _styleAutofillElements(
      synthetic,
      shouldHideElement: !_isWebKit,
      shouldDisablePointerEvents: _isWebKit,
    );
    _hideSyntheticElementFromAssistiveTechnology(synthetic);
    elements[id] = synthetic;
    formElement!.append(synthetic);
  }

  /// Hides a synthetic autofill element from screen readers in semantics mode.
  ///
  /// Synthetic elements exist for the browser's autofill and form submission.
  /// They always use `tabIndex = -1` so keyboard and IME focus traversal cannot
  /// land on them (see https://github.com/flutter/flutter/issues/195741).
  ///
  /// The semantics tree already exposes each field through its own element, so
  /// a synthetic copy would show up as an extra, unlabeled control, and the
  /// dormant form keeps it in the page for the rest of the session. Browser
  /// autofill does not read ARIA, so credential save and autofill keep working
  /// through these elements.
  ///
  /// Without semantics, password manager extensions fill these elements, and
  /// some of them skip elements hidden with `aria-hidden="true"`, so ARIA
  /// hiding is skipped in that mode.
  ///
  /// See: https://github.com/flutter/flutter/issues/195174
  void _hideSyntheticElementFromAssistiveTechnology(DomHTMLElement element) {
    if (!associateFocusedElementByAttribute) {
      return;
    }
    element.setAttribute('aria-hidden', 'true');
  }

  /// Makes the form dormant.
  ///
  /// A dormant form stays in the DOM and does not interact with the framework until it's woken up.
  ///
  /// The form is kept in the DOM to:
  /// 1. Allow the browser to autofill it.
  /// 2. Allow submitting the form later.
  void goDormant() {
    assert(formElement != null);

    // Read before the window is ended below.
    final bool fillInProgress = _fillWindowActive;
    // The form is deactivated; end any open fill window so it never stays
    // frozen. Its connection is closing, so a held placement is dropped.
    _heldPlacement = null;
    endFillWindow();
    _isDormant = true;
    dormantForms[formIdentifier] = this;
    _styleAutofillElements(formElement!, isOffScreen: true);
    if (fillInProgress) {
      // Focus left to a password manager, which fills a field only if the field
      // hit-tests back to itself, so the fields stay where they are until the
      // fill is over: the next real tap on the page, or the window getting the
      // focus back from a manager popup.
      _parkWhenFillEnds();
    } else {
      _parkFields();
    }
  }

  /// Parks the fields of a form that went dormant during a fill, on the window
  /// getting the focus back or on a capturing `pointerdown`. See [goDormant].
  DomEventListener? _pendingPark;

  void _parkWhenFillEnds() {
    _cancelPendingPark();
    final DomEventListener park = createDomEventListener((DomEvent _) => _parkFields());
    _pendingPark = park;
    domWindow.addEventListener('focus', park);
    // Capturing, so the tap is seen before anything below handles it.
    domWindow.addEventListener('pointerdown', park, true.toJS);
  }

  void _cancelPendingPark() {
    final DomEventListener? park = _pendingPark;
    if (park == null) {
      return;
    }
    domWindow.removeEventListener('focus', park);
    domWindow.removeEventListener('pointerdown', park, true.toJS);
    _pendingPark = null;
  }

  /// Moves every field off screen and out of the tab order, so nothing of a
  /// dismissed form stays hit-testable or reachable with Tab.
  ///
  /// The form element itself is not positioned, so each field is moved, and the
  /// fields [clusterNonFocusedFieldsAt] stacked under the focused field drop
  /// the size and on-screen transform they took from it. Each field keeps a
  /// size above the min floor: password managers judge whether a field is
  /// fillable by its size, not its position. The next [wakeUp] places them
  /// again.
  void _parkFields() {
    _cancelPendingPark();
    for (final MapEntry<String, DomHTMLElement> entry in elements.entries) {
      final DomHTMLElement element = entry.value;
      element.tabIndex = -1;
      if (entry.key != focusedElementId) {
        element.style
          ..removeProperty('width')
          ..removeProperty('height')
          ..removeProperty('transform');
      }
      _styleAutofillElements(
        element,
        isOffScreen: true,
        shouldHideElement: _hideNonFocusedFields,
        shouldDisablePointerEvents: _isWebKit,
      );
    }
  }

  DomHTMLFormElement _createFormElementAndFields(
    DomHTMLElement focusedElement,
    AutofillInfo focusedAutofill,
  ) {
    assert(this.formElement == null);
    assert(elements.isEmpty);

    final DomHTMLFormElement formElement = createDomHTMLFormElement();
    // A password manager steps between the fields of a form only when there is
    // more than one; [ViewFocusBinding] scopes its unfocus deferral to these.
    if (items.length > 1) {
      formElement.classList.add(autofillFormClass);
    }
    // Validation is in the framework side.
    formElement.noValidate = true;
    formElement.method = 'post';
    formElement.action = '#';
    formElement.id = formDomId;
    formElement.addEventListener('submit', preventDefaultListener);

    // We need to explicitly disable pointer events on the form in Safari Desktop and iOS,
    // so that we don't have pointer event collisions if users hover over or click
    // into the invisible autofill elements within the form.
    _styleAutofillElements(formElement, shouldDisablePointerEvents: _isWebKit);

    for (final FieldItem field in items.values) {
      final DomHTMLElement htmlElement;
      if (field.autofillInfo.uniqueIdentifier == focusedAutofill.uniqueIdentifier) {
        if (associateFocusedElementByAttribute) {
          // The focused element is a real semantics-owned element that stays
          // in its `<flt-semantics>` node and is linked via the `form`
          // attribute by [wakeUp]. Do not create or append a synthetic
          // placeholder for it here, otherwise the field would be submitted
          // twice.
          continue;
        }
        // Do not create the focused element here since it is created already. Use the provided one.
        htmlElement = focusedElement;
      } else {
        // The -1 tab index value makes this element not reachable by keyboard.
        htmlElement = field.inputType.createDomElement()..tabIndex = -1;
        field.autofillInfo.applyToDomElement(htmlElement);

        // Keep the non-focused autofill fields sized and placed in the DOM (see
        // [_hideNonFocusedFields]), only visually transparent. Safari and
        // password managers ignore zero-sized or hidden inputs, which breaks a
        // paired username and password fill.
        // (ref: https://github.com/flutter/flutter/issues/71275)
        _styleAutofillElements(
          htmlElement,
          shouldHideElement: _hideNonFocusedFields,
          shouldDisablePointerEvents: _isWebKit,
        );
        _hideSyntheticElementFromAssistiveTechnology(htmlElement);
      }

      elements[field.autofillInfo.uniqueIdentifier] = htmlElement;
      formElement.append(htmlElement);
    }

    // In order to submit the form when Framework sends a `TextInput.commit`
    // message, we add a submit button to the form.
    // The -1 tab index value makes this element not reachable by keyboard.
    //
    // aria-hidden is unconditional, unlike the fields' semantics-gated
    // [_hideSyntheticElementFromAssistiveTechnology]: the button is engine plumbing that only
    // [saveForms] ever clicks, programmatically, and it is not a fill
    // candidate, so the manager objection to aria-hidden inputs does not apply.
    // Without it, a screen reader's form-controls listing announces a Submit
    // button that makes the invisible proxies read as a real login form.
    final DomHTMLInputElement submitButton = createDomHTMLInputElement()
      ..tabIndex = -1
      ..setAttribute('aria-hidden', 'true');
    _styleAutofillElements(submitButton, isOffScreen: true);
    submitButton.className = 'submitBtn';
    submitButton.type = 'submit';
    formElement.append(submitButton);

    return formElement;
  }

  /// Updates the field values in this form.
  void _updateFieldValues() {
    for (final String key in elements.keys) {
      final DomHTMLElement element = elements[key]!;
      final AutofillInfo autofill = items[key]!.autofillInfo;

      // A field's DOM value and the framework's stored value can diverge in two
      // ways. When the browser autofills the field, the DOM holds a value the
      // framework has not seen yet, so it must be forwarded and kept. Otherwise
      // the framework is the source of truth, either it just changed (a
      // programmatic update) or it is already in sync. The last framework value
      // per field tells them apart: an autofill is an unchanged framework value
      // next to a changed DOM value.
      //
      // This runs for the focused field too. On mobile a password manager fills
      // the field the user tapped (the focused field) while it is blurred, and
      // that value would otherwise never be forwarded: the focused field has no
      // other recovery path.
      final domEditingState = EditingState.fromDomElement(element);
      final String frameworkText = autofill.editingState.text;
      final String lastFrameworkText =
          _lastFrameworkText[autofill.uniqueIdentifier] ?? frameworkText;
      _lastFrameworkText[autofill.uniqueIdentifier] = frameworkText;
      final frameworkUnchanged = frameworkText == lastFrameworkText;
      if (frameworkUnchanged &&
          domEditingState.text.isNotEmpty &&
          domEditingState.text != frameworkText) {
        // The browser autofilled this field (the framework's own value is
        // unchanged next to a different DOM value). Forward it and keep it
        // instead of clearing it.
        if (domEditingState.text != _lastSentAutofillText[autofill.uniqueIdentifier]) {
          _sendAutofillEditingState(autofill.uniqueIdentifier, domEditingState);
        }
        continue;
      }
      // The framework wins: it changed (a programmatic update) or is in sync.
      // Only push the framework value onto non-focused elements; the focused
      // element's selection/cursor is owned by the active connection, and
      // applying selection on non-focused elements may cause them to gain focus
      // unexpectedly.
      if (key != focusedElementId) {
        autofill.editingState.applyTextToDomElement(element);
      }
    }
  }

  /// Records the framework's own value for [fieldId] so a later
  /// [scanForAutofilledValues] or [_updateFieldValues] does not mistake it for a
  /// browser autofill and echo it straight back. The field's *current* framework
  /// value must be compared against, not the stale config-time
  /// [AutofillInfo.editingState].
  void noteFrameworkEditingState(String fieldId, EditingState editingState) {
    _lastSentAutofillText[fieldId] = editingState.text;
  }

  /// Scans every field for a value the browser autofilled but the framework has
  /// not seen yet, and forwards it. Unlike [_updateFieldValues] this never
  /// pushes framework values back onto the DOM, so it is safe to call repeatedly
  /// (e.g. when the window regains focus or the page becomes visible) to pick up
  /// an autofill that arrived without an input event and without the user
  /// refocusing the field. Skips a value already in [_lastSentAutofillText].
  void scanForAutofilledValues() {
    if (elements.isEmpty) {
      return;
    }
    // Keep the non-focused proxies clustered under the focused field. Also done
    // here because [wakeUp] reaches the scan after placement without going
    // through updateElementPlacement.
    final DomHTMLElement? focused = elements[focusedElementId];
    if (focused != null) {
      clusterNonFocusedFieldsAt(focused);
    }
    for (final String key in elements.keys) {
      final DomHTMLElement element = elements[key]!;
      final AutofillInfo autofill = items[key]!.autofillInfo;
      final domState = EditingState.fromDomElement(element);
      final String? lastSent = _lastSentAutofillText[autofill.uniqueIdentifier];

      // Only forward a value the browser autofilled, i.e. one that differs from
      // both what was last forwarded and the framework's own value. Without the
      // second check the framework's value (applied to the DOM via
      // setEditingState) would be echoed straight back as a fake autofill.
      if (domState.text.isNotEmpty &&
          domState.text != lastSent &&
          domState.text != autofill.editingState.text) {
        _sendAutofillEditingState(autofill.uniqueIdentifier, domState);
      }
    }
  }

  final List<DomSubscription> _formSubscriptions = <DomSubscription>[];

  void _cancelFormSubscriptions() {
    for (final DomSubscription subscription in _formSubscriptions) {
      subscription.cancel();
    }
    _formSubscriptions.clear();
  }

  /// The DOM events that carry a browser autofill. Browsers and password
  /// managers fill a (possibly blurred) field by setting its value and
  /// dispatching 'input'/'change'. A fill that fires neither is picked up by
  /// [scanForAutofilledValues] when the window gets the focus back.
  static const List<String> _autofillEventTypes = <String>['input', 'change'];

  /// Forwards the element's current value to the framework when the browser has
  /// autofilled it: a non-empty value that differs from what was last forwarded
  /// for the field.
  void _forwardAutofillIfChanged(DomHTMLElement element, AutofillInfo autofillInfo) {
    final domState = EditingState.fromDomElement(element);
    if (domState.text.isNotEmpty &&
        domState.text != _lastSentAutofillText[autofillInfo.uniqueIdentifier]) {
      _sendAutofillEditingState(autofillInfo.uniqueIdentifier, domState);
    }
  }

  /// Binds autofill listeners to every field for the lifetime of the (re)woken
  /// form, replacing any previous set. Used in semantics mode too.
  ///
  /// The subscriptions are owned by the form in [_formSubscriptions], so they
  /// are rebound each time the form wakes and outlive the connection. The
  /// focused field is observed only after its connection has closed (see the
  /// guard in the listener); while it is live its edits and autofills are
  /// delivered by [DefaultTextEditingStrategy.handleChange]. Every field also
  /// ends the fill window when it gets the focus.
  void attachPersistentFormListeners() {
    _cancelFormSubscriptions();

    for (final String key in elements.keys) {
      final DomHTMLElement element = elements[key]!;
      final FieldItem? fieldItem = items[key];
      if (fieldItem == null) {
        continue;
      }
      final isFocusedField = key == focusedElementId;
      final AutofillInfo autofillInfo = fieldItem.autofillInfo;
      for (final String type in _autofillEventTypes) {
        _formSubscriptions.add(
          DomSubscription(
            element,
            type,
            createDomEventListener((DomEvent _) {
              // While the form is live the focused field's edits and autofills
              // are delivered by handleChange; observing it here too would
              // re-forward the user's own typing as a browser autofill. Once
              // the form went dormant (its connection closed) forward from
              // here, so a manager filling the focused field after it lost
              // focus still reaches the framework (routed via the last
              // connection on the framework side). Dormancy is tracked on the
              // form itself rather than through textEditing.isEditing: the
              // form belongs to one HybridTextEditing instance and must not
              // consult the shared singleton's state.
              if (isFocusedField && !_isDormant) {
                return;
              }
              _forwardAutofillIfChanged(element, autofillInfo);
            }),
          ),
        );
      }
      // A password manager does not always hand the focus back to the field it
      // was invoked from; it can focus another field of the form to fill it.
      // Any field gaining the focus ends the fill window, so placement does not
      // stay frozen at stale coordinates. See [beginFillWindow].
      _formSubscriptions.add(
        DomSubscription(element, 'focus', createDomEventListener((DomEvent _) => endFillWindow())),
      );
    }
  }

  /// Sends the 'TextInputClient.updateEditingStateWithTag' message to the framework.
  void _sendAutofillEditingState(String tag, EditingState editingState) {
    // Collapse selection to end of text for autofilled values so Chrome's
    // DOM selection highlight doesn't leave the field text selected in Flutter.
    final collapsedEditingState = EditingState(
      text: editingState.text,
      baseOffset: editingState.text.length,
      extentOffset: editingState.text.length,
    );
    _lastSentAutofillText[tag] = collapsedEditingState.text;
    EnginePlatformDispatcher.instance.invokeOnPlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateEditingStateWithTag', <dynamic>[
          0,
          <String, dynamic>{tag: collapsedEditingState.toFlutter()},
        ]),
      ),
      _emptyCallback,
    );
  }
}

/// Holds information about a single field in an autofill group.
class FieldItem {
  FieldItem({required this.inputType, required this.autofillInfo});

  /// The input type of the field.
  final EngineInputType inputType;

  /// The autofill information for the field.
  final AutofillInfo autofillInfo;
}

/// Autofill related values.
///
/// These values are to be used when a text field have autofill enabled.
@visibleForTesting
class AutofillInfo {
  AutofillInfo({
    required this.editingState,
    required this.uniqueIdentifier,
    required this.autofillHint,
    required this.textCapitalization,
    this.placeholder,
  });

  factory AutofillInfo.fromFrameworkMessage(
    Map<String, dynamic> autofill, {
    TextCapitalizationConfig textCapitalization =
        const TextCapitalizationConfig.defaultCapitalization(),
  }) {
    final String uniqueIdentifier = autofill.readString('uniqueIdentifier');
    final List<dynamic>? hintsList = autofill.tryList('hints');
    final String? firstHint = (hintsList == null || hintsList.isEmpty)
        ? null
        : hintsList.first as String;
    final editingState = EditingState.fromFrameworkMessage(autofill.readJson('editingValue'));
    return AutofillInfo(
      uniqueIdentifier: uniqueIdentifier,
      autofillHint: (firstHint != null)
          ? BrowserAutofillHints.instance.flutterToEngine(firstHint)
          : null,
      editingState: editingState,
      placeholder: autofill.tryString('hintText'),
      textCapitalization: textCapitalization,
    );
  }

  /// The current text and selection state of a text field.
  final EditingState editingState;

  /// Unique value set by the developer or generated by the framework.
  ///
  /// Used as id of the text field.
  ///
  /// An example an id generated by the framework: `EditableText-285283643`.
  final String uniqueIdentifier;

  /// Information on how should autofilled text capitalized.
  ///
  /// For example for [TextCapitalization.characters] each letter is converted
  /// to upper case.
  ///
  /// This value is not necessary for autofilling the focused element since
  /// [DefaultTextEditingStrategy.inputConfiguration] already has this
  /// information.
  ///
  /// On the other hand for the multi element forms, for the input elements
  /// other the focused field, we need to use this information.
  final TextCapitalizationConfig textCapitalization;

  /// The type of information expected in the field, specified by the developer.
  ///
  /// Used as a guidance to the browser as to the type of information expected
  /// in the field.
  /// See: https://developer.mozilla.org/en-US/docs/Web/HTML/Attributes/autocomplete
  final String? autofillHint;

  /// The optional hint text placed on the view that typically suggests what
  /// sort of input the field accepts, for example "enter your password here".
  ///
  /// If the developer does not specify any [autofillHints], the [placeholder]
  /// can be a useful indication to the platform autofill service as to what
  /// information is expected in this field.
  final String? placeholder;

  void applyToDomElement(DomHTMLElement domElement, {bool focusedElement = false}) {
    final String? autofillHint = this.autofillHint;
    final String? placeholder = this.placeholder;
    if (domElement.isA<DomHTMLInputElement>()) {
      final element = domElement as DomHTMLInputElement;
      if (placeholder != null) {
        element.placeholder = placeholder;
      }
      if (autofillHint != null) {
        element.name = autofillHint;
        element.id = autofillHint;
        if (autofillHint.contains('password')) {
          element.type = 'password';
        } else {
          element.type = 'text';
        }
      }
      element.autocomplete = autofillHint ?? 'on';
    } else if (domElement.isA<DomHTMLTextAreaElement>()) {
      final element = domElement as DomHTMLTextAreaElement;
      if (placeholder != null) {
        element.placeholder = placeholder;
      }
      if (autofillHint != null) {
        element.name = autofillHint;
        element.id = autofillHint;
      }
      element.setAttribute('autocomplete', autofillHint ?? 'on');
    }
  }
}

/// Replaces a range of text in the original string with the text given in the
/// replacement string.
String _replace(String originalText, String replacementText, ui.TextRange replacedRange) {
  assert(replacedRange.isValid);
  assert(replacedRange.start <= originalText.length && replacedRange.end <= originalText.length);

  final normalizedRange = ui.TextRange(
    start: math.min(replacedRange.start, replacedRange.end),
    end: math.max(replacedRange.start, replacedRange.end),
  );

  return normalizedRange.textBefore(originalText) +
      replacementText +
      normalizedRange.textAfter(originalText);
}

/// The change between the last editing state and the current editing state
/// of a text field.
///
/// This is packaged into a JSON and sent to the framework
/// to be processed into a concrete [TextEditingDelta].
class TextEditingDeltaState {
  TextEditingDeltaState({
    this.oldText = '',
    this.deltaText = '',
    this.deltaStart = -1,
    this.deltaEnd = -1,
    this.baseOffset,
    this.extentOffset,
    this.composingOffset,
    this.composingExtent,
  });

  /// Infers the correct delta values based on information from the new editing state
  /// and the last editing state.
  ///
  /// For a deletion, the length and the direction of the deletion (backward or forward)
  /// are calculated by comparing the new and last editing states.
  /// If the deletion is backward, the length is subtracted from the [deltaEnd]
  /// that we set when beforeinput was fired to determine the [deltaStart].
  /// If the deletion is forward, [deltaStart] is set to the new editing state baseOffset
  /// and [deltaEnd] is set to [deltaStart] incremented by the length of the deletion.
  ///
  /// For a replacement at a selection we set the [deltaStart] to be the beginning of the selection
  /// from the last editing state.
  ///
  /// For the composing region we check if a composing range was captured by the compositionupdate event,
  /// we have a non empty [deltaText], and that we did not have an active selection. An active selection
  /// would mean we are not composing.
  ///
  /// We then verify that the delta we collected results in the text contained within the new editing state
  /// when applied to the last editing state. If it is not then we use our new editing state as the source of truth,
  /// and use regex to find the correct [deltaStart] and [deltaEnd].
  static TextEditingDeltaState inferDeltaState(
    EditingState newEditingState,
    EditingState? lastEditingState,
    TextEditingDeltaState lastTextEditingDeltaState,
  ) {
    final TextEditingDeltaState newTextEditingDeltaState = lastTextEditingDeltaState.copyWith();
    final previousSelectionWasCollapsed =
        lastEditingState?.baseOffset == lastEditingState?.extentOffset;
    final bool isTextBeingRemoved =
        newTextEditingDeltaState.deltaText.isEmpty && newTextEditingDeltaState.deltaEnd != -1;
    final bool isTextBeingChangedAtActiveSelection =
        newTextEditingDeltaState.deltaText.isNotEmpty && !previousSelectionWasCollapsed;

    if (isTextBeingRemoved) {
      // When text is deleted outside of the composing region or is cut using the native toolbar,
      // we calculate the length of the deleted text by comparing the new and old editing state lengths.
      // If the deletion is backward, the length is subtracted from the [deltaEnd]
      // that we set when beforeinput was fired to determine the [deltaStart].
      // If the deletion is forward, [deltaStart] is set to the new editing state baseOffset
      // and [deltaEnd] is set to [deltaStart] incremented by the length of the deletion.
      final int deletedLength =
          newTextEditingDeltaState.oldText.length - newEditingState.text.length;
      final backwardDeletion = newEditingState.baseOffset != lastEditingState?.baseOffset;
      if (backwardDeletion) {
        newTextEditingDeltaState.deltaStart = newTextEditingDeltaState.deltaEnd - deletedLength;
      } else {
        // Forward deletion
        newTextEditingDeltaState.deltaStart = newEditingState.baseOffset;
        newTextEditingDeltaState.deltaEnd = newTextEditingDeltaState.deltaStart + deletedLength;
      }
    } else if (isTextBeingChangedAtActiveSelection) {
      final bool isPreviousSelectionInverted =
          lastEditingState!.baseOffset > lastEditingState.extentOffset;
      // When a selection of text is replaced by a copy/paste operation we set the starting range
      // of the delta to be the beginning of the selection of the previous editing state.
      newTextEditingDeltaState.deltaStart = isPreviousSelectionInverted
          ? lastEditingState.extentOffset
          : lastEditingState.baseOffset;
    }

    // If we are composing then set the delta range to the composing region we
    // captured in compositionupdate.
    final bool isCurrentlyComposing =
        newTextEditingDeltaState.composingOffset != null &&
        newTextEditingDeltaState.composingOffset != newTextEditingDeltaState.composingExtent;
    if (newTextEditingDeltaState.deltaText.isNotEmpty &&
        previousSelectionWasCollapsed &&
        isCurrentlyComposing) {
      newTextEditingDeltaState.deltaStart = newTextEditingDeltaState.composingOffset!;
    }

    final bool isDeltaRangeEmpty =
        newTextEditingDeltaState.deltaStart == -1 &&
        newTextEditingDeltaState.deltaStart == newTextEditingDeltaState.deltaEnd;
    if (!isDeltaRangeEmpty) {
      // To verify the range of our delta we should compare the newEditingState's
      // text with the delta applied to the oldText. If they differ then capture
      // the correct delta range from the newEditingState's text value.
      //
      // We can assume the deltaText for additions and replacements to the text value
      // are accurate. What may not be accurate is the range of the delta.
      //
      // We can think of the newEditingState as our source of truth.
      //
      // This verification is needed for cases such as the insertion of a period
      // after a double space, and the insertion of an accented character through
      // a native composing menu.
      final replacementRange = ui.TextRange(
        start: newTextEditingDeltaState.deltaStart,
        end: newTextEditingDeltaState.deltaEnd,
      );
      final String textAfterDelta = _replace(
        newTextEditingDeltaState.oldText,
        newTextEditingDeltaState.deltaText,
        replacementRange,
      );
      final isDeltaVerified = textAfterDelta == newEditingState.text;

      if (!isDeltaVerified) {
        // 1. Find all matches for deltaText.
        // 2. Apply matches/replacement to oldText until oldText matches the
        // new editing state's text value.
        final bool isPeriodInsertion = newTextEditingDeltaState.deltaText.contains('.');
        final deltaTextPattern = RegExp(RegExp.escape(newTextEditingDeltaState.deltaText));
        for (final Match match in deltaTextPattern.allMatches(newEditingState.text)) {
          String textAfterMatch;
          int actualEnd;
          final bool isMatchWithinOldTextBounds =
              match.start >= 0 && match.end <= newTextEditingDeltaState.oldText.length;
          if (!isMatchWithinOldTextBounds) {
            actualEnd = match.start + newTextEditingDeltaState.deltaText.length - 1;
            textAfterMatch = _replace(
              newTextEditingDeltaState.oldText,
              newTextEditingDeltaState.deltaText,
              ui.TextRange(start: match.start, end: actualEnd),
            );
          } else {
            actualEnd = actualEnd = isPeriodInsertion ? match.end - 1 : match.end;
            textAfterMatch = _replace(
              newTextEditingDeltaState.oldText,
              newTextEditingDeltaState.deltaText,
              ui.TextRange(start: match.start, end: actualEnd),
            );
          }

          if (textAfterMatch == newEditingState.text) {
            newTextEditingDeltaState.deltaStart = match.start;
            newTextEditingDeltaState.deltaEnd = actualEnd;
            break;
          }
        }
      }
    }

    // Update selection of the delta using information from the new editing state.
    newTextEditingDeltaState.baseOffset = newEditingState.baseOffset;
    newTextEditingDeltaState.extentOffset = newEditingState.extentOffset;

    return newTextEditingDeltaState;
  }

  /// The text before the text field was updated.
  String oldText;

  /// The text that is being inserted/replaced into the text field.
  /// This will be an empty string for deletions and non text updates
  /// such as selection updates.
  String deltaText;

  /// The position in the text field where the change begins.
  ///
  /// Has a default value of -1 to signify an empty range.
  int deltaStart;

  /// The position in the text field where the change ends.
  ///
  /// Has a default value of -1 to signify an empty range.
  int deltaEnd;

  /// The updated starting position of the selection in the text field.
  int? baseOffset;

  /// The updated terminating position of the selection in the text field.
  int? extentOffset;

  /// The starting position of the composing region.
  int? composingOffset;

  /// The terminating position of the composing region.
  int? composingExtent;

  Map<String, dynamic> toFlutter() => <String, dynamic>{
    'deltas': <Map<String, dynamic>>[
      <String, dynamic>{
        'oldText': oldText,
        'deltaText': deltaText,
        'deltaStart': deltaStart,
        'deltaEnd': deltaEnd,
        'selectionBase': baseOffset,
        'selectionExtent': extentOffset,
        'composingBase': composingOffset,
        'composingExtent': composingExtent,
      },
    ],
  };

  TextEditingDeltaState copyWith({
    String? oldText,
    String? deltaText,
    int? deltaStart,
    int? deltaEnd,
    int? baseOffset,
    int? extentOffset,
    int? composingOffset,
    int? composingExtent,
  }) {
    return TextEditingDeltaState(
      oldText: oldText ?? this.oldText,
      deltaText: deltaText ?? this.deltaText,
      deltaStart: deltaStart ?? this.deltaStart,
      deltaEnd: deltaEnd ?? this.deltaEnd,
      baseOffset: baseOffset ?? this.baseOffset,
      extentOffset: extentOffset ?? this.extentOffset,
      composingOffset: composingOffset ?? this.composingOffset,
      composingExtent: composingExtent ?? this.composingExtent,
    );
  }
}

/// The current text and selection state of a text field.
class EditingState {
  EditingState({
    required this.text,
    required int baseOffset,
    required int extentOffset,
    this.composingBaseOffset = -1,
    this.composingExtentOffset = -1,
  }) : // Don't allow negative numbers.
       baseOffset = math.max(0, baseOffset),
       // Don't allow negative numbers.
       extentOffset = math.max(0, extentOffset);

  /// Creates an [EditingState] instance using values from an editing state Map
  /// coming from Flutter.
  ///
  /// The `editingState` Map has the following structure:
  /// ```json
  /// {
  ///   "text": "The text here",
  ///   "selectionBase": 0,
  ///   "selectionExtent": 0,
  ///   "selectionAffinity": "TextAffinity.upstream",
  ///   "selectionIsDirectional": false,
  ///   "composingBase": -1,
  ///   "composingExtent": -1
  /// }
  /// ```
  ///
  /// Flutter Framework can send the [selectionBase] and [selectionExtent] as
  /// -1, if so 0 assigned to the [baseOffset] and [extentOffset]. -1 is not a
  /// valid selection range for input DOM elements.
  factory EditingState.fromFrameworkMessage(Map<String, dynamic> flutterEditingState) {
    final String text = flutterEditingState.readString('text');
    final int selectionBase = flutterEditingState.readInt('selectionBase');
    final int selectionExtent = flutterEditingState.readInt('selectionExtent');
    final int composingBase = flutterEditingState.readInt('composingBase');
    final int composingExtent = flutterEditingState.readInt('composingExtent');

    return EditingState(
      text: text,
      baseOffset: selectionBase,
      extentOffset: selectionExtent,
      composingBaseOffset: composingBase,
      composingExtentOffset: composingExtent,
    );
  }

  /// Creates an [EditingState] instance using values from the editing element
  /// in the DOM.
  ///
  /// [domElement] can be a [InputElement] or a [TextAreaElement] depending on
  /// the [InputType] of the text field.
  factory EditingState.fromDomElement(DomHTMLElement domElement) {
    if (domElement.isA<DomHTMLInputElement>()) {
      final element = domElement as DomHTMLInputElement;
      final int selectionEnd = element.selectionEnd?.toInt() ?? 0;
      final int selectionStart = element.selectionStart?.toInt() ?? 0;
      if (element.selectionDirection == 'backward') {
        return EditingState(
          text: element.value,
          baseOffset: selectionEnd,
          extentOffset: selectionStart,
        );
      } else {
        return EditingState(
          text: element.value,
          baseOffset: selectionStart,
          extentOffset: selectionEnd,
        );
      }
    } else if (domElement.isA<DomHTMLTextAreaElement>()) {
      final element = domElement as DomHTMLTextAreaElement;
      final int selectionEnd = element.selectionEnd?.toInt() ?? 0;
      final int selectionStart = element.selectionStart?.toInt() ?? 0;
      if (element.selectionDirection == 'backward') {
        return EditingState(
          text: element.value,
          baseOffset: selectionEnd,
          extentOffset: selectionStart,
        );
      } else {
        return EditingState(
          text: element.value,
          baseOffset: selectionStart,
          extentOffset: selectionEnd,
        );
      }
    } else {
      throw UnsupportedError('Initialized with unsupported input type');
    }
  }

  // Pick the smallest selection index for base.
  int get minOffset => math.min(baseOffset, extentOffset);
  // Pick the greatest selection index for extent.
  int get maxOffset => math.max(baseOffset, extentOffset);

  EditingState copyWith({
    String? text,
    int? baseOffset,
    int? extentOffset,
    int? composingBaseOffset,
    int? composingExtentOffset,
  }) {
    return EditingState(
      text: text ?? this.text,
      baseOffset: baseOffset ?? this.baseOffset,
      extentOffset: extentOffset ?? this.extentOffset,
      composingBaseOffset: composingBaseOffset ?? this.composingBaseOffset,
      composingExtentOffset: composingExtentOffset ?? this.composingExtentOffset,
    );
  }

  /// The counterpart of [EditingState.fromFrameworkMessage]. It generates a Map that
  /// can be sent to Flutter.
  // TODO(mdebbar): Should we get `selectionAffinity` and other properties from flutter's editing state?
  Map<String, dynamic> toFlutter() => <String, dynamic>{
    'text': text,
    'selectionBase': baseOffset,
    'selectionExtent': extentOffset,
    'composingBase': composingBaseOffset,
    'composingExtent': composingExtentOffset,
  };

  /// The current text being edited.
  final String text;

  /// The offset at which the text selection originates.
  final int baseOffset;

  /// The offset at which the text selection terminates.
  final int extentOffset;

  /// The offset at which [CompositionAwareMixin.composingText] begins, if any.
  final int composingBaseOffset;

  /// The offset at which [CompositionAwareMixin.composingText] terminates, if any.
  final int composingExtentOffset;

  /// Whether the current editing state is valid or not.
  bool get isValid => baseOffset >= 0 && extentOffset >= 0;

  @override
  int get hashCode =>
      Object.hash(text, baseOffset, extentOffset, composingBaseOffset, composingExtentOffset);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (runtimeType != other.runtimeType) {
      return false;
    }
    return other is EditingState &&
        other.text == text &&
        other.minOffset == minOffset &&
        other.maxOffset == maxOffset &&
        other.composingBaseOffset == composingBaseOffset &&
        other.composingExtentOffset == composingExtentOffset;
  }

  @override
  String toString() {
    var result = super.toString();
    assert(() {
      result =
          'EditingState("$text", base:$baseOffset, extent:$extentOffset, composingBase:$composingBaseOffset, composingExtent:$composingExtentOffset)';
      return true;
    }());
    return result;
  }

  /// Sets the selection values of a DOM element using this [EditingState].
  ///
  /// [domElement] can be a [InputElement] or a [TextAreaElement] depending on
  /// the [InputType] of the text field.
  ///
  /// This should only be used by focused elements only, because only focused
  /// elements can have their text selection range set. Attempting to set
  /// selection range on a non-focused element will cause it to request focus.
  ///
  /// See also:
  ///
  ///  * [applyTextToDomElement], which is used for non-focused elements.
  void applyToDomElement(DomHTMLElement? domElement) {
    if (domElement != null && domElement.isA<DomHTMLInputElement>()) {
      final element = domElement as DomHTMLInputElement;
      element.value = text;
      element.setSelectionRange(minOffset, maxOffset);
    } else if (domElement != null && domElement.isA<DomHTMLTextAreaElement>()) {
      final element = domElement as DomHTMLTextAreaElement;
      element.value = text;
      element.setSelectionRange(minOffset, maxOffset);
    } else {
      throw UnsupportedError(
        'Unsupported DOM element type: <${domElement?.tagName}> (${domElement.runtimeType})',
      );
    }
  }

  /// Applies the [text] to the [domElement].
  ///
  /// This is used by non-focused elements.
  ///
  /// See also:
  ///
  ///  * [applyToDomElement], which is used for focused elements.
  void applyTextToDomElement(DomHTMLElement? domElement) {
    if (domElement != null && domElement.isA<DomHTMLInputElement>()) {
      final element = domElement as DomHTMLInputElement;
      element.value = text;
    } else if (domElement != null && domElement.isA<DomHTMLTextAreaElement>()) {
      final element = domElement as DomHTMLTextAreaElement;
      element.value = text;
    } else {
      throw UnsupportedError('Unsupported DOM element type');
    }
  }
}

/// Controls the appearance of the input control being edited.
///
/// For example, [inputType] determines whether we should use `<input>` or
/// `<textarea>` as a backing DOM element.
///
/// This corresponds to Flutter's [TextInputConfiguration].
class InputConfiguration {
  InputConfiguration({
    required this.viewId,
    this.inputType = EngineInputType.text,
    this.inputAction = 'TextInputAction.done',
    this.obscureText = false,
    this.readOnly = false,
    this.autocorrect = true,
    this.textCapitalization = const TextCapitalizationConfig.defaultCapitalization(),
    this.autofill,
    this.autofillGroup,
    this.enableDeltaModel = false,
    this.enableInteractiveSelection = true,
  });

  InputConfiguration.fromFrameworkMessage(Map<String, dynamic> flutterInputConfiguration)
    : viewId = flutterInputConfiguration.tryInt('viewId') ?? kImplicitViewId,
      inputType = EngineInputType.fromName(
        flutterInputConfiguration.readJson('inputType').readString('name'),
        isDecimal: flutterInputConfiguration.readJson('inputType').tryBool('decimal') ?? false,
        isMultiline:
            flutterInputConfiguration.readJson('inputType').tryBool('isMultiline') ?? false,
      ),
      inputAction = flutterInputConfiguration.tryString('inputAction') ?? 'TextInputAction.done',
      obscureText = flutterInputConfiguration.tryBool('obscureText') ?? false,
      readOnly = flutterInputConfiguration.tryBool('readOnly') ?? false,
      autocorrect = flutterInputConfiguration.tryBool('autocorrect') ?? true,
      textCapitalization = TextCapitalizationConfig.fromInputConfiguration(
        flutterInputConfiguration.readString('textCapitalization'),
      ),
      autofill = flutterInputConfiguration.containsKey('autofill')
          ? AutofillInfo.fromFrameworkMessage(flutterInputConfiguration.readJson('autofill'))
          : null,
      autofillGroup = EngineAutofillForm.fromFrameworkMessage(
        flutterInputConfiguration.tryInt('viewId') ?? kImplicitViewId,
        flutterInputConfiguration.tryJson('autofill'),
        flutterInputConfiguration.tryList('fields'),
      ),
      enableDeltaModel = flutterInputConfiguration.tryBool('enableDeltaModel') ?? false,
      enableInteractiveSelection =
          flutterInputConfiguration.tryBool('enableInteractiveSelection') ?? true;

  InputConfiguration copyWith({EngineAutofillForm? autofillGroup}) {
    return InputConfiguration(
      viewId: viewId,
      inputType: inputType,
      inputAction: inputAction,
      obscureText: obscureText,
      readOnly: readOnly,
      autocorrect: autocorrect,
      textCapitalization: textCapitalization,
      autofill: autofill,
      autofillGroup: autofillGroup ?? this.autofillGroup,
      enableDeltaModel: enableDeltaModel,
      enableInteractiveSelection: enableInteractiveSelection,
    );
  }

  /// The ID of the view that contains the text field.
  final int viewId;

  /// The type of information being edited in the input control.
  final EngineInputType inputType;

  /// The default action for the input field.
  final String inputAction;

  /// Whether the text field can be edited or not.
  ///
  /// Defaults to false.
  final bool readOnly;

  /// Whether to hide the text being edited.
  final bool obscureText;

  /// Whether to enable autocorrection.
  ///
  /// Definition of autocorrect can be found in:
  /// https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  ///
  /// For future manual tests, note that autocorrect is an attribute only
  /// supported by Safari.
  final bool autocorrect;

  final bool enableDeltaModel;

  /// Autofill information for the focused text field.
  final AutofillInfo? autofill;

  final EngineAutofillForm? autofillGroup;

  final TextCapitalizationConfig textCapitalization;

  /// Whether the user can change the text selection.
  ///
  /// When this is false, the text selection cannot be adjusted by
  /// the user, text cannot be copied, and the user cannot paste into
  /// the text field from the clipboard.
  final bool enableInteractiveSelection;
}

typedef OnChangeCallback = void Function(
  EditingState? editingState,
  TextEditingDeltaState? editingDeltaState,
);
typedef OnActionCallback = void Function(String? inputAction);

/// Provides HTML DOM functionality for editable text.
///
/// A concrete implementation is picked at runtime based on the current
/// operating system, web browser, and accessibility mode.
abstract class TextEditingStrategy {
  void initializeTextEditing(
    InputConfiguration inputConfig, {
    required OnChangeCallback onChange,
    required OnActionCallback onAction,
  });

  /// Sets the initial placement of the DOM element on the UI.
  ///
  /// The element must be located exactly in the same place with the editable
  /// widget. However, its contents and cursor will be invisible.
  ///
  /// Users can interact with the element and use the functionality of the
  /// right-click menu, such as copy, paste, cut, select, translate, etc.
  void initializeElementPlacement();

  /// Register event listeners to the DOM element.
  ///
  /// These event listener will be removed in [disable].
  void addEventHandlers();

  /// Update the element's position.
  ///
  /// The position will be updated every time Flutter Framework sends
  /// 'TextInput.setEditableSizeAndTransform' message.
  void updateElementPlacement(EditableTextGeometry geometry);

  /// Set editing state of the element.
  ///
  /// This includes text and selection relelated states. The editing state will
  /// be updated every time Flutter Framework sends 'TextInput.setEditingState'
  /// message.
  void setEditingState(EditingState editingState);

  /// Set style to the native DOM element used for text editing.
  void updateElementStyle(EditableTextStyle style);

  /// Disables the element so it's no longer used for text editing.
  ///
  /// Calling [disable] also removes any registered event listeners.
  void disable();
}

/// A [TextEditingStrategy] that places its [domElement] assuming no
/// prior transform or sizing is applied to it.
///
/// This implementation is used by text editables when semantics is not
/// enabled. With semantics enabled the placement is provided by the semantics
/// tree.
class GloballyPositionedTextEditingStrategy extends DefaultTextEditingStrategy {
  GloballyPositionedTextEditingStrategy(super.owner);

  @override
  void placeElement() {
    geometry?.applyToDomElement(activeDomElement);
    // Set the last editing state if it exists, this is critical for a
    // users ongoing work to continue uninterrupted when there is an update to
    // the transform.
    lastEditingState?.applyToDomElement(domElement);
    if (hasAutofillGroup) {
      placeForm();
      // On Chrome, when a form is focused, it opens an autofill menu
      // immediately.
      // Flutter framework sends `setEditableSizeAndTransform` for informing
      // the engine about the location of the text field. This call will
      // arrive after `show` call.
      // Therefore on Chrome we place the element when
      //  `setEditableSizeAndTransform` method is called and focus on the form
      // only after placing it to the correct position. Hence autofill menu
      // does not appear on top-left of the page.
      // Refocus on the elements after applying the geometry.
      // placeForm() involves DOM manipulation which can trigger synchronous
      // events (like blur). These events might invalidate the current
      // inputConfiguration or disable the strategy before placeForm() returns.
      // Therefore, we must defensively check if the element is still valid/present.
      if (domElement == null) {
        return;
      }
      focusedFormElement?.focusWithoutScroll();
      moveFocusToActiveDomElement();
    }
  }
}

/// A [TextEditingStrategy] for Safari Desktop Browser.
///
/// It places its [domElement] assuming no prior transform or sizing is applied
/// to it.
///
/// In case of an autofill enabled form, it does not append the form element
/// to the DOM, until the geometry information is updated.
///
/// This implementation is used by text editables when semantics is not
/// enabled. With semantics enabled the placement is provided by the semantics
/// tree.
class SafariDesktopTextEditingStrategy extends DefaultTextEditingStrategy {
  SafariDesktopTextEditingStrategy(super.owner);

  /// Appending an element on the DOM for Safari Desktop Browser.
  ///
  /// This method is only called when geometry information is updated by
  /// 'TextInput.setEditableSizeAndTransform' message.
  ///
  /// This method is similar to the [GloballyPositionedTextEditingStrategy].
  /// The only part different: this method does not call `super.placeElement()`,
  /// which in current state calls `domElement.focusWithoutScroll()`.
  ///
  /// Making an extra `focus` request causes flickering in Safari.
  @override
  void placeElement() {
    geometry?.applyToDomElement(activeDomElement);
    if (hasAutofillGroup) {
      placeForm();
      // placeForm() involves DOM manipulation which can trigger synchronous
      // events (like blur), and those can disable the strategy before it
      // returns. Everything below dereferences activeDomElement, so bail out
      // rather than throwing on a strategy that is no longer active.
      if (domElement == null) {
        return;
      }
      // If domElement is not focused cursor location will not be correct.
      moveFocusToActiveDomElement();
    }
    // Set the last editing state if it exists, this is critical for a
    // users ongoing work to continue uninterrupted when there is an update to
    // the transform.
    lastEditingState?.applyToDomElement(activeDomElement);
  }

  @override
  void initializeElementPlacement() {
    if (geometry != null) {
      placeElement();
    }
    moveFocusToActiveDomElement();
  }
}

/// Class implementing the default editing strategies for text editing.
///
/// This class uses a DOM element to provide text editing capabilities.
///
/// The backing DOM element could be one of:
///
/// 1. `<input>`.
/// 2. `<textarea>`.
/// 3. `<span contenteditable="true">`.
///
/// This class includes all the default behaviour for an editing element as
/// well as the common properties such as [domElement].
///
/// Strategies written for different form factors and browsers should extend
/// this class instead of extending the interface [TextEditingStrategy]. In
/// particular, a concrete implementation is expected to override
/// [placeElement] that places the DOM element accordingly. The default
/// implementation of [placeElement] does not position the element.
///
/// Unless a formfactor/browser requires specific implementation for a specific
/// strategy the methods in this class should be used.
abstract class DefaultTextEditingStrategy
    with CompositionAwareMixin
    implements TextEditingStrategy {
  DefaultTextEditingStrategy(this.owner);

  final HybridTextEditing owner;

  bool isEnabled = false;

  /// The DOM element used for editing, if any.
  DomHTMLElement? domElement;

  /// Same as [domElement] but null-checked.
  ///
  /// This must only be called in places that know for sure that a DOM element
  /// is currently available for editing.
  DomHTMLElement get activeDomElement {
    assert(
      domElement != null,
      'The DOM element of this text editing strategy is not currently active.',
    );
    return domElement!;
  }

  /// The [FlutterView] in which [activeDomElement] is contained.
  EngineFlutterView? get activeDomElementView => _viewForElement(activeDomElement);

  EngineFlutterView? _viewForElement(DomElement element) =>
      EnginePlatformDispatcher.instance.viewManager.findViewForElement(element);

  late InputConfiguration inputConfiguration;
  EditingState? lastEditingState;

  TextEditingDeltaState? _editingDeltaState;
  TextEditingDeltaState get editingDeltaState {
    _editingDeltaState ??= TextEditingDeltaState(oldText: lastEditingState!.text);
    return _editingDeltaState!;
  }

  /// Styles associated with the editable text.
  EditableTextStyle? style;

  /// Size and transform of the editable text on the page.
  EditableTextGeometry? geometry;

  /// The scroll top of the editable text on the page.
  final Map<String, double> _preservedScrollTops = <String, double>{};

  OnChangeCallback? onChange;
  OnActionCallback? onAction;

  final List<DomSubscription> subscriptions = <DomSubscription>[];
  Timer? _pendingBlurConnectionCloseTimer;

  /// Rescan the autofill form when the window regains focus or the page becomes
  /// visible again, for as long as an autofill connection is open.
  ///
  /// A password-manager dialog that took the focus hands it back this way after
  /// filling, so values that arrived while the field was blurred still reach the
  /// framework without the user refocusing the field. The per-field input and
  /// change listeners cover fills that do fire an event.
  DomSubscription? _autofillScanFocusSubscription;
  DomSubscription? _autofillScanVisibilitySubscription;

  void _startAutofillScan() {
    if (!hasAutofillGroup) {
      return;
    }
    // Scan immediately, then again whenever the dialog hands control back.
    inputConfiguration.autofillGroup?.scanForAutofilledValues();

    _autofillScanFocusSubscription?.cancel();
    _autofillScanFocusSubscription = DomSubscription(
      domWindow,
      'focus',
      createDomEventListener((DomEvent _) {
        // The window regained focus: the manager's dialog closed, so the fill
        // window ends and placement can resume.
        inputConfiguration.autofillGroup?.endFillWindow();
        inputConfiguration.autofillGroup?.scanForAutofilledValues();
      }),
    );
    _autofillScanVisibilitySubscription?.cancel();
    _autofillScanVisibilitySubscription = DomSubscription(
      domDocument,
      'visibilitychange',
      createDomEventListener((DomEvent _) {
        if (_documentVisibilityState == 'visible') {
          inputConfiguration.autofillGroup?.endFillWindow();
          inputConfiguration.autofillGroup?.scanForAutofilledValues();
        }
      }),
    );
  }

  void _stopAutofillScan() {
    _autofillScanFocusSubscription?.cancel();
    _autofillScanFocusSubscription = null;
    _autofillScanVisibilitySubscription?.cancel();
    _autofillScanVisibilitySubscription = null;
  }

  /// Overrides the result of [domDocument.hasFocus] for testing.
  @visibleForTesting
  bool? debugDocumentHasFocusOverride;

  /// Overrides the result of [domDocument.visibilityState] for testing.
  @visibleForTesting
  String? debugDocumentVisibilityStateOverride;

  bool get _documentHasFocus => debugDocumentHasFocusOverride ?? domDocument.hasFocus();

  String get _documentVisibilityState =>
      debugDocumentVisibilityStateOverride ?? domDocument.visibilityState;

  bool get hasAutofillGroup => inputConfiguration.autofillGroup != null;

  /// Whether the focused input element is part of a form.
  bool get appendedToForm => _appendedToForm;
  bool _appendedToForm = false;

  DomHTMLFormElement? get focusedFormElement => inputConfiguration.autofillGroup?.formElement;

  /// Scrolls the active DOM element into view if running inside an iframe
  /// or in multi-view mode.
  ///
  /// This handles two cases where iOS browsers don't automatically scroll
  /// text fields into view when the keyboard appears:
  /// 1. Flutter embedded in an iframe
  /// 2. Flutter in multi-view mode (embedded as a component)
  ///
  /// See: https://github.com/flutter/flutter/issues/178743
  void scrollIntoViewIfEmbedded() {
    if (isEmbeddedInIframe() || configuration.multiViewEnabled) {
      activeDomElement.scrollIntoView(<String, dynamic>{'block': 'center', 'inline': 'nearest'});
    }
  }

  /// Returns the DOM element to use as the active editing element.
  ///
  /// If a dormant autofill form already holds an element for the field about to
  /// be edited, that element is reused instead of creating a new one. Password
  /// managers and browser autofill hold a reference to the specific input they
  /// detected and rely on it keeping a stable identity and position; creating a
  /// fresh element on every focus (and replacing the dormant one in
  /// [EngineAutofillForm.wakeUp]) makes the login form churn, which breaks
  /// detection in some password managers. Reusing keeps the element, and its
  /// geometry, stable across focus changes.
  DomHTMLElement _reuseDormantAutofillElementOrCreate(InputConfiguration inputConfig) {
    final EngineAutofillForm? autofillGroup = inputConfig.autofillGroup;
    final AutofillInfo? autofill = inputConfig.autofill;
    // The focused autofill field stays in the tab order: password managers do
    // not fill a focused field with tabindex -1. Other fields keep -1 so the
    // invisible proxy does not take keyboard focus.
    final double tabIndex = autofillGroup != null ? 0 : -1;
    final DomHTMLElement freshElement = inputConfig.inputType.createDomElement()
      ..tabIndex = tabIndex;
    if (autofillGroup != null && autofill != null) {
      final EngineAutofillForm? dormant = dormantForms[autofillGroup.formIdentifier];
      final DomHTMLElement? reused = dormant?.elements[autofill.uniqueIdentifier];
      // Only reuse the dormant element when it is the same kind of element (for
      // example not an <input> when the field now needs a <textarea>); reusing a
      // mismatched element would give the field the wrong DOM type.
      if (reused != null &&
          reused.tagName == freshElement.tagName &&
          (reused.isConnected ?? false)) {
        reused.tabIndex = tabIndex;
        // Start from the same state a freshly created element would have. The
        // dormant element still holds the value from the previous connection,
        // and the framework's own value only arrives later over the platform
        // channel. Until it does, the stale value is what password managers
        // read: managers that skip a field which already contains the value
        // they are about to write then fill nothing at all.
        if (reused.isA<DomHTMLInputElement>()) {
          (reused as DomHTMLInputElement).value = '';
        } else if (reused.isA<DomHTMLTextAreaElement>()) {
          (reused as DomHTMLTextAreaElement).value = '';
        }
        // Pointer events (disabled while it was a non-focused field) are
        // re-enabled for the focused element in wakeUp.
        return reused;
      }
    }
    return freshElement;
  }

  @override
  void initializeTextEditing(
    InputConfiguration inputConfig, {
    required OnChangeCallback onChange,
    required OnActionCallback onAction,
  }) {
    assert(!isEnabled);
    _pendingBlurConnectionCloseTimer?.cancel();
    _pendingBlurConnectionCloseTimer = null;
    _stopAutofillScan();

    domElement = _reuseDormantAutofillElementOrCreate(inputConfig);
    applyConfiguration(inputConfig);

    _setStaticStyleAttributes(activeDomElement);
    style?.applyToDomElement(activeDomElement);

    if (hasAutofillGroup) {
      // Floor the focused element's size so password managers can detect it too.
      // The editable geometry can be as small as 1px, below the size managers
      // accept as a real field. min-* only acts as a floor and never shrinks a
      // normally sized field.
      activeDomElement.style
        ..setProperty('min-width', _kAutofillFieldMinWidth)
        ..setProperty('min-height', _kAutofillFieldMinHeight);
    }

    if (!hasAutofillGroup) {
      // If there is an Autofill Group the `FormElement`, it will be appended to the
      // DOM later, when the first location information arrived.
      // Otherwise, on Blink based Desktop browsers, the autofill menu appears
      // on top left of the screen.
      _insertEditingElementInView(activeDomElement, inputConfig.viewId);
      _appendedToForm = false;
    }

    initializeElementPlacement();

    isEnabled = true;
    this.onChange = onChange;
    this.onAction = onAction;

    if (hasAutofillGroup) {
      _startAutofillScan();
    }
  }

  void applyConfiguration(InputConfiguration config) {
    // A `TextInput.updateConfig` message only describes the focused field, so
    // the [EngineAutofillForm] decoded from it has no DOM form. While the
    // editing element is part of a live form, keep that form. Otherwise
    // [disable] would remove the element from the form instead of letting the
    // form go dormant, and the next connection could not reuse it.
    if (isEnabled && config.autofillGroup != null) {
      final EngineAutofillForm? activeGroup = inputConfiguration.autofillGroup;
      if (activeGroup?.formElement != null) {
        config = config.copyWith(autofillGroup: activeGroup);
      }
    }

    inputConfiguration = config;

    if (config.readOnly) {
      activeDomElement.setAttribute('readonly', 'readonly');
    } else {
      activeDomElement.removeAttribute('readonly');
    }

    if (config.obscureText) {
      activeDomElement.setAttribute('type', 'password');
    }

    config.inputType.configureInputMode(activeDomElement);

    final EngineInputAction action = EngineInputAction.fromName(config.inputAction);
    action.configureInputAction(activeDomElement);

    final AutofillInfo? autofill = config.autofill;
    if (autofill != null) {
      autofill.applyToDomElement(activeDomElement, focusedElement: true);
    } else {
      activeDomElement.setAttribute('autocomplete', 'off');
      // When the new input configuration contains a different view ID, we need
      // to move the input element to the new view.
      _ensureEditingElementInView(activeDomElement, inputConfiguration.viewId);
    }

    final autocorrectValue = config.autocorrect ? 'on' : 'off';
    activeDomElement.setAttribute('autocorrect', autocorrectValue);
    config.textCapitalization.setAutocapitalizeAttribute(activeDomElement);
  }

  @override
  void initializeElementPlacement() {
    placeElement();
  }

  @override
  void addEventHandlers() {
    // Subscribe to text and selection changes.
    subscriptions.add(
      DomSubscription(activeDomElement, 'input', createDomEventListener(handleChange)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'keydown', createDomEventListener(maybeSendAction)),
    );

    subscriptions.add(
      DomSubscription(domDocument, 'selectionchange', createDomEventListener(handleChange)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'beforeinput', createDomEventListener(handleBeforeInput)),
    );

    if (this is! SafariDesktopTextEditingStrategy) {
      // handleBlur causes Safari to reopen autofill dialogs after autofill,
      // so we don't attach the listener there.
      subscriptions.add(
        DomSubscription(activeDomElement, 'blur', createDomEventListener(handleBlur)),
      );
      // Pairs with handleBlur: a re-focus cancels a pending blur-triggered
      // connection close (e.g. when a browser autofill popup hands focus back).
      subscriptions.add(
        DomSubscription(activeDomElement, 'focus', createDomEventListener(handleFocus)),
      );
    }

    subscriptions.add(
      DomSubscription(activeDomElement, 'copy', createDomEventListener(handleClipboardEvent)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'paste', createDomEventListener(handleClipboardEvent)),
    );

    addCompositionEventHandlers(activeDomElement);

    preventDefaultForMouseEvents();
  }

  @override
  void updateElementPlacement(EditableTextGeometry textGeometry) {
    geometry = textGeometry;
    if (isEnabled) {
      // Hold the field where it is during a fill (see
      // EngineAutofillForm.beginFillWindow). Re-applying the transform as the
      // browser scrolls the field under the opening menu churns the DOM under
      // the manager's overlay, which can break its fill. The form applies the
      // held placement when the window ends.
      final EngineAutofillForm? group = inputConfiguration.autofillGroup;
      if (group != null && group.fillWindowActive) {
        group.holdPlacement(textGeometry);
        return;
      }
      // On updates, we shouldn't go through the entire placeElement() flow if
      // we are in the middle of IME composition, otherwise we risk interrupting it.
      // Geometry updates occur when a multiline input expands or contracts. If
      // we are in the middle of composition, we should just update the geometry.
      // See: https://github.com/flutter/flutter/issues/98817
      if (composingText != null) {
        geometry?.applyToDomElement(activeDomElement);
      } else {
        placeElement();
      }
      // The focused element now has its on-screen transform. Move the non-focused
      // autofill proxies next to it so proximity-based password managers see a
      // coherent login form and fill every field, not just the focused one.
      inputConfiguration.autofillGroup?.clusterNonFocusedFieldsAt(activeDomElement);
    }
  }

  @override
  void updateElementStyle(EditableTextStyle textStyle) {
    style = textStyle;
    if (isEnabled) {
      textStyle.applyToDomElement(activeDomElement);
    }
  }

  @override
  void disable() {
    assert(isEnabled);
    _pendingBlurConnectionCloseTimer?.cancel();
    _pendingBlurConnectionCloseTimer = null;
    // Editing stopped, so drop the listeners that rescan the form when the
    // window regains focus. Left attached they would rescan a form whose
    // connection is gone and, in tests, leak messages into later cases.
    _stopAutofillScan();

    // Preserve the internal scroll position.
    if (geometry != null && lastEditingState != null) {
      final key = '${geometry!.hashCode}_${lastEditingState!.text.hashCode}';
      _preservedScrollTops[key] = activeDomElement.scrollTop;
    }

    isEnabled = false;
    lastEditingState = null;
    _editingDeltaState = null;
    style = null;
    geometry = null;

    for (var i = 0; i < subscriptions.length; i++) {
      subscriptions[i].cancel();
    }
    subscriptions.clear();
    removeCompositionEventHandlers(activeDomElement);

    // If focused element is a part of a form, it needs to stay on the DOM
    // until the autofill context of the form is finalized.
    // More details on `TextInput.finishAutofillContext` call.
    if (_appendedToForm && inputConfiguration.autofillGroup?.formElement != null) {
      final EngineAutofillForm group = inputConfiguration.autofillGroup!;
      // Off screen but at its real size: password managers judge whether a
      // field is fillable by its size, some memoise that per element, and these
      // elements are reused for the life of the form. While a fill window is
      // open the field stays where it is instead, because a manager's menu
      // taking the focus is what closed this connection and a manager does not
      // fill a field it cannot hit-test. Read before goDormant ends the window.
      _styleAutofillElements(
        activeDomElement,
        isOffScreen: !group.fillWindowActive,
        shouldHideElement: false,
        shouldDisablePointerEvents: group._isWebKit,
      );
      group.goDormant();
      EnginePlatformDispatcher.instance.viewManager.safeBlur(activeDomElement);
    } else {
      EnginePlatformDispatcher.instance.viewManager.safeRemove(activeDomElement);
    }
    domElement = null;
  }

  @override
  void setEditingState(EditingState? editingState) {
    final String? previousText = lastEditingState?.text;
    lastEditingState = editingState;
    if (!isEnabled || !editingState!.isValid) {
      return;
    }
    // Writing different text into the element ends any composition in
    // progress, and Chrome does so without a `compositionend` event. This
    // happens when an input formatter rejects a dead key character. Forget the
    // composition so its stale range is not reported back to the framework.
    if (editingState.text != previousText) {
      resetComposition();
    }
    lastEditingState!.applyToDomElement(domElement);
    // Record the framework's value so a later autofill rescan does not mistake this
    // programmatic update for a browser autofill and echo it back (which would
    // collapse the cursor to the end). See EngineAutofillForm.noteFrameworkEditingState.
    inputConfiguration.autofillGroup?.noteFrameworkEditingState(
      inputConfiguration.autofill!.uniqueIdentifier,
      lastEditingState!,
    );
  }

  void placeElement() {
    moveFocusToActiveDomElement();
  }

  void placeForm() {
    // Record the framework's current value for the focused field before the form
    // wakes and scans, so the scan does not mistake the framework's own value for
    // a browser autofill and echo it back. (Recording it from setEditingState is
    // too late: the wake-up scan can run first.)
    final EditingState? currentState = lastEditingState;
    if (currentState != null) {
      inputConfiguration.autofillGroup!.noteFrameworkEditingState(
        inputConfiguration.autofill!.uniqueIdentifier,
        currentState,
      );
    }
    inputConfiguration.autofillGroup!.wakeUp(activeDomElement, inputConfiguration.autofill!);
    _appendedToForm = true;
  }

  void handleChange(DomEvent event) {
    assert(isEnabled);

    var newEditingState = EditingState.fromDomElement(activeDomElement);
    newEditingState = suppressInteractiveSelectionIfNeeded(newEditingState);
    newEditingState = determineCompositionState(newEditingState);

    TextEditingDeltaState? newTextEditingDeltaState;
    if (inputConfiguration.enableDeltaModel) {
      editingDeltaState.composingOffset = newEditingState.composingBaseOffset;
      editingDeltaState.composingExtent = newEditingState.composingExtentOffset;
      newTextEditingDeltaState = TextEditingDeltaState.inferDeltaState(
        newEditingState,
        lastEditingState,
        editingDeltaState,
      );
    }

    if (newEditingState != lastEditingState) {
      // Focusing an untouched empty field produces a null -> empty transition
      // that the framework already knows about. Record it but do not forward it,
      // to avoid pushing a redundant editing state on focus.
      final bool isInitialEmpty = lastEditingState == null && newEditingState.text.isEmpty;
      lastEditingState = newEditingState;
      if (!isInitialEmpty) {
        _editingDeltaState = newTextEditingDeltaState;
        onChange!(lastEditingState, _editingDeltaState);
        // The user's own edit was just delivered above; record it so the autofill
        // listeners do not re-forward the same value as a browser autofill.
        inputConfiguration.autofillGroup?.noteFrameworkEditingState(
          inputConfiguration.autofill!.uniqueIdentifier,
          lastEditingState!,
        );
      }
    }
    // Flush delta state.
    _editingDeltaState = null;
  }

  EditingState suppressInteractiveSelectionIfNeeded(EditingState editingState) {
    if (inputConfiguration.enableInteractiveSelection) {
      return editingState;
    }

    if (editingState.baseOffset == editingState.extentOffset) {
      return editingState;
    }

    // If interactive selection is disabled, collapse the selection to the end.
    final EditingState newEditingState = editingState.copyWith(
      baseOffset: editingState.extentOffset,
      extentOffset: editingState.extentOffset,
    );
    newEditingState.applyToDomElement(activeDomElement);
    return newEditingState;
  }

  void handleBeforeInput(DomEvent event) {
    // In some cases the beforeinput event is not fired such as when the selection
    // of a text field is updated. In this case only the oninput event is fired.
    // We still want a delta generated in these cases so we can properly update
    // the selection. We begin to set the deltaStart and deltaEnd in beforeinput
    // because a change in the selection will not have a delta range, it will only
    // have a baseOffset and extentOffset. If these are set inside of inferDeltaState
    // then the method will incorrectly report a deltaStart and deltaEnd for a non
    // text update delta.
    final String? eventData = (event['data'] as JSString?)?.toDart;
    final String? inputType = (event['inputType'] as JSString?)?.toDart;

    if (inputType != null) {
      final bool isSelectionInverted =
          lastEditingState!.baseOffset > lastEditingState!.extentOffset;
      final int deltaOffset = isSelectionInverted
          ? lastEditingState!.baseOffset
          : lastEditingState!.extentOffset;
      if (inputType.contains('delete')) {
        // The deltaStart is set in handleChange because there is where we get access
        // to the new selection baseOffset which is our new deltaStart.
        editingDeltaState.deltaText = '';
        editingDeltaState.deltaEnd = deltaOffset;
      } else if (inputType == 'insertLineBreak') {
        // event.data is null on a line break, so we manually set deltaText as a line break by setting it to '\n'.
        editingDeltaState.deltaText = '\n';
        editingDeltaState.deltaStart = deltaOffset;
        editingDeltaState.deltaEnd = deltaOffset;
      } else if (eventData != null) {
        // When event.data is not null we will begin by considering this delta as an insertion
        // at the selection extentOffset. This may change due to logic in handleChange to handle
        // composition and other IME behaviors.
        editingDeltaState.deltaText = eventData;
        editingDeltaState.deltaStart = deltaOffset;
        editingDeltaState.deltaEnd = deltaOffset;
      }
    }
  }

  void handleBlur(DomEvent event) {
    event as DomFocusEvent;

    final willGainFocusElement = event.relatedTarget as DomElement?;
    if (willGainFocusElement == null) {
      // If the element to gain focus is reported as `null`, it means that the
      // window/iframe that Flutter runs in is losing focus. In this case, the
      // engine signals to the framework to close the text input connection,
      // allowing the focus to move elsewhere.
      //
      // This is fixing https://github.com/flutter/flutter/issues/155265.
      //
      // A password manager's menu taking the focus to fill an autofill form
      // also blurs to nothing. Hold the fields still while it fills (see
      // EngineAutofillForm.beginFillWindow) and rescan when the focus comes
      // back. isEnabled is checked first because inputConfiguration is late.
      final bool autofillSession = isEnabled && hasAutofillGroup && textEditing.isEditing;
      if (autofillSession) {
        _startAutofillScan();
        inputConfiguration.autofillGroup?.beginFillWindow();
      }

      if (!_documentHasFocus) {
        _pendingBlurConnectionCloseTimer?.cancel();
        // When a browser tab is backgrounded, the input blur arrives before
        // visibilitychange. Wait briefly so tab switches can keep the text
        // connection alive, while ordinary window/iframe blurs still close it.
        _pendingBlurConnectionCloseTimer = Timer(kTransientBlurSettleDelay, () {
          _pendingBlurConnectionCloseTimer = null;
          if (_documentVisibilityState == 'hidden' || _documentHasFocus) {
            return;
          }
          // An autofill field also keeps its connection while the page is
          // visible but unfocused, as when a mobile autofill sheet takes the
          // focus to fill the form. The framework closes it when it unfocuses
          // the field. https://github.com/flutter/flutter/issues/174773
          if (isEnabled && hasAutofillGroup && textEditing.isEditing) {
            return;
          }
          textEditing.sendTextConnectionClosedToFrameworkIfAny();
        });
        return;
      }

      // The page kept the focus, so for an autofill field this is a password
      // manager's menu taking it to fill the form, and closing now would drop
      // the fill (https://github.com/flutter/flutter/issues/174773). Keep the
      // connection: the framework closes it when it unfocuses the field, which
      // is also how an autofill field closes on iOS.
      if (autofillSession) {
        return;
      }

      // On iOS WebKit, a native caret or selection drag transiently blurs the
      // hidden input mid-gesture with `relatedTarget == null` while the document
      // still has focus, and WebKit refocuses the input a frame later. Closing
      // the connection on that blink drops the keyboard; a plain <input> keeps
      // it. Defer the close and skip it if the input has regained focus by the
      // time the timer fires. A genuine blur, the Done button or tapping away,
      // does not refocus, so it still closes. [ViewFocusBinding] defers the
      // matching `focusout` the same way.
      // https://github.com/flutter/flutter/issues/189744
      if (isIosSafari) {
        _pendingBlurConnectionCloseTimer?.cancel();
        _pendingBlurConnectionCloseTimer = Timer(kTransientBlurSettleDelay, () {
          _pendingBlurConnectionCloseTimer = null;
          if (domDocument.activeElement == activeDomElement) {
            // The input refocused: this was the transient mid-gesture blur.
            return;
          }
          if (_documentVisibilityState == 'hidden') {
            // The page was backgrounded (e.g. a tab switch) after the blur was
            // scheduled; keep the connection alive, matching the branch above.
            return;
          }
          textEditing.sendTextConnectionClosedToFrameworkIfAny();
        });
        return;
      }
      textEditing.sendTextConnectionClosedToFrameworkIfAny();
    } else if (_viewForElement(willGainFocusElement) == activeDomElementView) {
      // If the focus stays within the same FlutterView, ensure the focus stays
      // on the input element.

      // TODO(yjbanov): Make text input less grabby. See: https://github.com/flutter/flutter/issues/166857
      // The motivation/reasoning behind this remains murky.
      // It's unclear why, if the browser wants to remove focus from the input,
      // we must insist that it stays on the element. This could lead to
      // different elements/widgets fighting over who gets the focus, or resist
      // to user's request to move focus elsewhere, which can be super-annoying
      // UX. We should reevaluate what it is we're trying to do here. Perhaps
      // there's a better way.
      moveFocusToActiveDomElement();
    }
  }

  /// Cancels a pending blur-triggered connection close.
  ///
  /// A blur may be transient: browser chrome such as an autofill or
  /// password-manager popup can take focus and then hand it back to the editing
  /// element. When that happens the element fires a `focus` event, which tells
  /// us the blur was not the user leaving the field, so we keep the connection.
  void handleFocus(DomEvent event) {
    _pendingBlurConnectionCloseTimer?.cancel();
    _pendingBlurConnectionCloseTimer = null;
    // For an autofill field, the focus coming back means a password manager
    // handed it back, possibly after filling the field while it was blurred:
    // end the fill window, then sync the value and rescan. Other fields need
    // nothing here; their edits arrive through input events.
    if (isEnabled && hasAutofillGroup) {
      inputConfiguration.autofillGroup?.endFillWindow();
      _forwardValueFilledWhileBlurred(event);
      inputConfiguration.autofillGroup?.scanForAutofilledValues();
    }
  }

  /// Forwards a value that a password manager put into the field while it was
  /// blurred, with the caret at its end, where a fill leaves it.
  ///
  /// Only a changed value is forwarded. While WebKit dispatches `focus`, the
  /// selection is not inside the input yet and `selectionStart` and
  /// `selectionEnd` read 0, so forwarding the DOM state of an unchanged field
  /// would move the caret to the start on every refocus, as after an iOS
  /// AutoFill. The settled selection still arrives through `selectionchange`.
  ///
  /// The caret is also set in the input, so that the selection the browser
  /// settles on, and reports through `selectionchange`, agrees with the one
  /// forwarded here.
  void _forwardValueFilledWhileBlurred(DomEvent event) {
    final domState = EditingState.fromDomElement(activeDomElement);
    if (domState.text == lastEditingState?.text) {
      return;
    }
    final int end = domState.text.length;
    domState.copyWith(baseOffset: end, extentOffset: end).applyToDomElement(activeDomElement);
    handleChange(event);
  }

  void handleClipboardEvent(DomEvent event) {
    // Prevent clipboard copy/paste if interactive selection is disabled.
    if (!inputConfiguration.enableInteractiveSelection) {
      event.preventDefault();
    }
  }

  void maybeSendAction(DomEvent e) {
    if (e.isA<DomKeyboardEvent>()) {
      final event = e as DomKeyboardEvent;
      if (event.keyCode == _kReturnKeyCode) {
        onAction!(inputConfiguration.inputAction);
        if (inputConfiguration.inputType is MultilineInputType &&
            inputConfiguration.inputAction == 'TextInputAction.newline') {
          return;
        }
        // Prevent the browser from inserting a new line.
        event.preventDefault();
      }
    }
  }

  /// Enables the element so it can be used to edit text.
  ///
  /// Register [callback] so that it gets invoked whenever any change occurs in
  /// the text editing element.
  ///
  /// Changes could be:
  /// - Text changes, or
  /// - Selection changes.
  void enable(
    InputConfiguration inputConfig, {
    required OnChangeCallback onChange,
    required OnActionCallback onAction,
  }) {
    assert(!isEnabled);

    initializeTextEditing(inputConfig, onChange: onChange, onAction: onAction);

    addEventHandlers();

    if (lastEditingState != null) {
      setEditingState(lastEditingState);
    }

    // Re-focuses after setting editing state.
    moveFocusToActiveDomElement();

    // Restore the internal scroll position.
    if (geometry != null && lastEditingState != null) {
      final key = '${geometry!.hashCode}_${lastEditingState!.text.hashCode}';
      activeDomElement.scrollTop = _preservedScrollTops.remove(key) ?? 0.0;
    }
  }

  /// Prevent default behavior for mouse down, up and move.
  ///
  /// When normal mouse events are not prevented, mouse selection
  /// conflicts with selection sent from the framework, which creates
  /// flickering during selection by mouse.
  ///
  /// On mobile browsers, mouse events are sent after a touch event,
  /// see: https://bugs.chromium.org/p/chromium/issues/detail?id=119216#c11.
  void preventDefaultForMouseEvents() {
    subscriptions.add(
      DomSubscription(
        activeDomElement,
        'mousedown',
        createDomEventListener((DomEvent event) {
          event.preventDefault();
        }),
      ),
    );

    subscriptions.add(
      DomSubscription(
        activeDomElement,
        'mouseup',
        createDomEventListener((DomEvent event) {
          event.preventDefault();
        }),
      ),
    );

    subscriptions.add(
      DomSubscription(
        activeDomElement,
        'mousemove',
        createDomEventListener((DomEvent event) {
          event.preventDefault();
        }),
      ),
    );
  }

  /// Moves the focus to the [activeDomElement].
  void moveFocusToActiveDomElement() {
    activeDomElement.focusWithoutScroll();
  }
}

/// IOS/Safari behaviour for text editing.
///
/// In iOS, the virtual keyboard might shifts the screen up to make input
/// visible depending on the location of the focused input element.
///
/// Due to this [initializeElementPlacement] and [updateElementPlacement]
/// strategies are different.
///
/// [disable] is also different since the [_positionInputElementTimer]
/// also needs to be cleaned.
class IOSTextEditingStrategy extends GloballyPositionedTextEditingStrategy {
  IOSTextEditingStrategy(super.owner);

  /// Timer that times when to set the location of the input text.
  ///
  /// This is only used for iOS. In iOS, virtual keyboard shifts the screen.
  /// There is no callback to know if the keyboard is up and how much the screen
  /// has shifted. Therefore instead of listening to the shift and passing this
  /// information to Flutter Framework, we are trying to stop the shift.
  ///
  /// In iOS, the virtual keyboard shifts the screen up if the focused input
  /// element is under the keyboard or very close to the keyboard. Before the
  /// focus is called we are positioning it offscreen. The location of the input
  /// in iOS is set to correct place, 100ms after focus. We use this timer for
  /// timing this delay.
  Timer? _positionInputElementTimer;
  static const Duration _delayBeforePlacement = Duration(milliseconds: 100);

  /// Whether or not the input element can be positioned at this point in time.
  ///
  /// This is currently only used in iOS. It's set to false before focusing the
  /// input field, and set back to true after a short timer. We do this because
  /// if the input field is positioned before focus, it could be pushed to an
  /// incorrect position by the virtual keyboard.
  ///
  /// See:
  ///
  /// * [_delayBeforePlacement] which controls how long to wait before
  ///   positioning the input field.
  bool _canPosition = true;

  @override
  void initializeTextEditing(
    InputConfiguration inputConfig, {
    required OnChangeCallback onChange,
    required OnActionCallback onAction,
  }) {
    super.initializeTextEditing(inputConfig, onChange: onChange, onAction: onAction);
    if (hasAutofillGroup) {
      placeForm();
    }
  }

  @override
  void initializeElementPlacement() {
    /// Position the element outside of the page before focusing on it. This is
    /// useful for not triggering a scroll when iOS virtual keyboard is
    /// coming up.
    activeDomElement.style.transform = 'translate(${offScreenOffset}px, ${offScreenOffset}px)';

    _canPosition = false;
  }

  @override
  void addEventHandlers() {
    // Subscribe to text and selection changes.
    subscriptions.add(
      DomSubscription(activeDomElement, 'input', createDomEventListener(handleChange)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'keydown', createDomEventListener(maybeSendAction)),
    );

    subscriptions.add(
      DomSubscription(domDocument, 'selectionchange', createDomEventListener(handleChange)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'beforeinput', createDomEventListener(handleBeforeInput)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'blur', createDomEventListener(handleBlur)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'copy', createDomEventListener(handleClipboardEvent)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'paste', createDomEventListener(handleClipboardEvent)),
    );

    addCompositionEventHandlers(activeDomElement);

    // Position the DOM element after it is focused.
    subscriptions.add(
      DomSubscription(
        activeDomElement,
        'focus',
        createDomEventListener((DomEvent event) {
          // A re-focus cancels a pending blur-triggered connection close.
          handleFocus(event);
          // Cancel previous timer if exists.
          _schedulePlacement();
        }),
      ),
    );

    _addTapListener();

    // Safari on iOS follows a tap that switches between autofill fields with a
    // synthesized click about 100 ms later. When it lands on the view before
    // this field is placed under the finger, its mousedown moves the focus to
    // the view, and the keyboard closes although [handleBlur] hands the focus
    // straight back. The framework has already handled the tap through pointer
    // events, so the focus stays on the field.
    //
    // This prevents only the focus moves that [handleBlur] reverts anyway, to
    // another element of the same view. If [handleBlur] stops reverting them
    // (https://github.com/flutter/flutter/issues/166857), remove this as well.
    if (hasAutofillGroup) {
      subscriptions.add(
        DomSubscription(
          domDocument,
          'mousedown',
          createDomEventListener((DomEvent event) {
            final target = event.target as DomElement?;
            if (target != null &&
                target != activeDomElement &&
                _viewForElement(target) == activeDomElementView) {
              event.preventDefault();
            }
          }),
        ),
      );
    }
  }

  @override
  void updateElementPlacement(EditableTextGeometry textGeometry) {
    geometry = textGeometry;
    if (isEnabled && _canPosition) {
      placeElement();
    }
  }

  @override
  void disable() {
    super.disable();
    _positionInputElementTimer?.cancel();
    _positionInputElementTimer = null;
  }

  /// On iOS long press works differently than a single tap.
  ///
  /// On a normal tap the virtual keyboard comes up and users can enter text
  /// using the keyboard.
  ///
  /// The long press on the other hand focuses on the element without bringing
  /// up the virtual keyboard. It allows the users to modify the field by using
  /// copy/cut/select/paste etc.
  ///
  /// After a long press [domElement] is positioned to the correct place. If the
  /// user later single-tap on the [domElement] the virtual keyboard will come
  /// and might shift the page up.
  ///
  /// In order to prevent this shift, on a `click` event the position of the
  /// element is again set somewhere outside of the page and
  /// [_positionInputElementTimer] timer is restarted. The element will be
  /// placed to its correct position after [_delayBeforePlacement].
  void _addTapListener() {
    subscriptions.add(
      DomSubscription(
        activeDomElement,
        'click',
        createDomEventListener((DomEvent _) {
          // Check if the element is already positioned. If not this does not fall
          // under `The user was using the long press, now they want to enter text
          // via keyboard` journey.
          if (_canPosition) {
            // Re-place the element somewhere outside of the screen.
            initializeElementPlacement();

            // Re-configure the timer to place the element.
            _schedulePlacement();
          }
        }),
      ),
    );
  }

  void _schedulePlacement() {
    _positionInputElementTimer?.cancel();
    _positionInputElementTimer = Timer(_delayBeforePlacement, () {
      _canPosition = true;
      placeElement();
    });
  }

  @override
  void placeElement() {
    moveFocusToActiveDomElement();
    geometry?.applyToDomElement(activeDomElement);
    // As in [DefaultTextEditingStrategy.updateElementPlacement], so a fill that
    // arrives while the field has the focus finds the fields together.
    inputConfiguration.autofillGroup?.clusterNonFocusedFieldsAt(activeDomElement);
    scrollIntoViewIfEmbedded();
  }
}

/// Android behaviour for text editing.
///
/// Keyboard acts differently than other devices. [addEventHandlers] handles
/// this case as an extra.
class AndroidTextEditingStrategy extends GloballyPositionedTextEditingStrategy {
  AndroidTextEditingStrategy(super.owner);

  @override
  void initializeTextEditing(
    InputConfiguration inputConfig, {
    required OnChangeCallback onChange,
    required OnActionCallback onAction,
  }) {
    super.initializeTextEditing(inputConfig, onChange: onChange, onAction: onAction);
    if (hasAutofillGroup) {
      placeForm();
    } else {
      _insertEditingElementInView(activeDomElement, inputConfig.viewId);
    }
  }

  @override
  void addEventHandlers() {
    // Subscribe to text and selection changes.
    subscriptions.add(
      DomSubscription(activeDomElement, 'input', createDomEventListener(handleChange)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'keydown', createDomEventListener(maybeSendAction)),
    );

    subscriptions.add(
      DomSubscription(domDocument, 'selectionchange', createDomEventListener(handleChange)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'beforeinput', createDomEventListener(handleBeforeInput)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'blur', createDomEventListener(handleBlur)),
    );

    // Pairs with handleBlur: a re-focus cancels a pending blur-triggered
    // connection close (e.g. when a browser autofill popup hands focus back).
    subscriptions.add(
      DomSubscription(activeDomElement, 'focus', createDomEventListener(handleFocus)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'copy', createDomEventListener(handleClipboardEvent)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'paste', createDomEventListener(handleClipboardEvent)),
    );

    addCompositionEventHandlers(activeDomElement);

    preventDefaultForMouseEvents();
  }

  @override
  void placeElement() {
    moveFocusToActiveDomElement();
    geometry?.applyToDomElement(activeDomElement);
  }
}

/// Firefox behaviour for text editing.
///
/// Selections are different in Firefox. [addEventHandlers] strategy is
/// implemented differently in Firefox.
class FirefoxTextEditingStrategy extends GloballyPositionedTextEditingStrategy {
  FirefoxTextEditingStrategy(super.owner);

  @override
  void initializeTextEditing(
    InputConfiguration inputConfig, {
    required OnChangeCallback onChange,
    required OnActionCallback onAction,
  }) {
    super.initializeTextEditing(inputConfig, onChange: onChange, onAction: onAction);
    if (hasAutofillGroup) {
      placeForm();
    }
  }

  @override
  void addEventHandlers() {
    // Subscribe to text and selection changes.
    subscriptions.add(
      DomSubscription(activeDomElement, 'input', createDomEventListener(handleChange)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'keydown', createDomEventListener(maybeSendAction)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'beforeinput', createDomEventListener(handleBeforeInput)),
    );

    addCompositionEventHandlers(activeDomElement);

    // Detects changes in text selection.
    //
    // In Firefox, when cursor moves, neither selectionChange nor onInput
    // events are triggered. We are listening to keyup event. Selection start,
    // end values are used to decide if the text cursor moved.
    //
    // Specific keycodes are not checked since users/applications can bind
    // their own keys to move the text cursor.
    // Decides if the selection has changed (cursor moved) compared to the
    // previous values.
    //
    // After each keyup, the start/end values of the selection is compared to
    // the previously saved editing state.
    subscriptions.add(
      DomSubscription(
        activeDomElement,
        'keyup',
        createDomEventListener((DomEvent event) {
          handleChange(event);
        }),
      ),
    );

    // In Firefox the context menu item "Select All" does not work without
    // listening to onSelect. On the other browsers onSelectionChange is
    // enough for covering "Select All" functionality.
    subscriptions.add(
      DomSubscription(activeDomElement, 'select', createDomEventListener(handleChange)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'blur', createDomEventListener(handleBlur)),
    );

    // Pairs with handleBlur: a re-focus cancels a pending blur-triggered
    // connection close (e.g. when a browser autofill popup hands focus back).
    subscriptions.add(
      DomSubscription(activeDomElement, 'focus', createDomEventListener(handleFocus)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'copy', createDomEventListener(handleClipboardEvent)),
    );

    subscriptions.add(
      DomSubscription(activeDomElement, 'paste', createDomEventListener(handleClipboardEvent)),
    );

    preventDefaultForMouseEvents();
  }

  @override
  void placeElement() {
    moveFocusToActiveDomElement();
    geometry?.applyToDomElement(activeDomElement);
    // Set the last editing state if it exists, this is critical for a
    // users ongoing work to continue uninterrupted when there is an update to
    // the transform.
    lastEditingState?.applyToDomElement(activeDomElement);
  }
}

/// Base class for all `TextInput` commands sent through the `flutter/textinput`
/// channel.
@immutable
abstract class TextInputCommand {
  const TextInputCommand();

  /// Executes the logic for this command.
  void run(HybridTextEditing textEditing);
}

/// Responds to the 'TextInput.setClient' message.
class TextInputSetClient extends TextInputCommand {
  const TextInputSetClient({required this.clientId, required this.configuration});

  final int clientId;
  final InputConfiguration configuration;

  @override
  void run(HybridTextEditing textEditing) {
    final bool clientIdChanged = textEditing._clientId != null && textEditing._clientId != clientId;
    if (clientIdChanged && textEditing.isEditing) {
      // We're connecting a new client. Any pending command for the previous client
      // are irrelevant at this point.
      textEditing.stopEditing();
    }
    textEditing._clientId = clientId;
    textEditing.configuration = configuration;
  }
}

/// Creates the text editing strategy used in non-a11y mode.
DefaultTextEditingStrategy createDefaultTextEditingStrategy(HybridTextEditing textEditing) {
  DefaultTextEditingStrategy strategy;

  if (ui_web.browser.operatingSystem == ui_web.OperatingSystem.iOs) {
    strategy = IOSTextEditingStrategy(textEditing);
  } else if (ui_web.browser.operatingSystem == ui_web.OperatingSystem.android) {
    strategy = AndroidTextEditingStrategy(textEditing);
  } else if (ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit) {
    strategy = SafariDesktopTextEditingStrategy(textEditing);
  } else if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
    strategy = FirefoxTextEditingStrategy(textEditing);
  } else {
    strategy = GloballyPositionedTextEditingStrategy(textEditing);
  }

  return strategy;
}

/// Responds to the 'TextInput.updateConfig' message.
class TextInputUpdateConfig extends TextInputCommand {
  const TextInputUpdateConfig();

  @override
  void run(HybridTextEditing textEditing) {
    textEditing.strategy.applyConfiguration(textEditing.configuration!);
  }
}

/// Responds to the 'TextInput.setEditingState' message.
class TextInputSetEditingState extends TextInputCommand {
  const TextInputSetEditingState({required this.state});

  final EditingState state;

  @override
  void run(HybridTextEditing textEditing) {
    textEditing.strategy.setEditingState(state);
  }
}

/// Responds to the 'TextInput.show' message.
class TextInputShow extends TextInputCommand {
  const TextInputShow();

  @override
  void run(HybridTextEditing textEditing) {
    if (!textEditing.isEditing) {
      textEditing._startEditing();
    }
  }
}

/// Responds to the 'TextInput.setEditableSizeAndTransform' message.
class TextInputSetEditableSizeAndTransform extends TextInputCommand {
  const TextInputSetEditableSizeAndTransform({required this.geometry});

  final EditableTextGeometry geometry;

  @override
  void run(HybridTextEditing textEditing) {
    textEditing.strategy.updateElementPlacement(geometry);
  }
}

/// Responds to the 'TextInput.setStyle' message.
class TextInputSetStyle extends TextInputCommand {
  const TextInputSetStyle({required this.style});

  final EditableTextStyle style;

  @override
  void run(HybridTextEditing textEditing) {
    textEditing.strategy.updateElementStyle(style);
  }
}

/// Responds to the 'TextInput.clearClient' message.
class TextInputClearClient extends TextInputCommand {
  const TextInputClearClient();

  @override
  void run(HybridTextEditing textEditing) {
    if (textEditing.isEditing) {
      textEditing.stopEditing();
    }
  }
}

/// Responds to the 'TextInput.hide' message.
class TextInputHide extends TextInputCommand {
  const TextInputHide();

  @override
  void run(HybridTextEditing textEditing) {
    if (textEditing.isEditing) {
      textEditing.stopEditing();
    }
  }
}

class TextInputSetMarkedTextRect extends TextInputCommand {
  const TextInputSetMarkedTextRect();

  @override
  void run(HybridTextEditing textEditing) {
    // No-op: this message is currently only used on iOS to implement
    // UITextInput.firstRecForRange.
  }
}

class TextInputSetCaretRect extends TextInputCommand {
  const TextInputSetCaretRect();

  @override
  void run(HybridTextEditing textEditing) {
    // No-op: not supported on this platform.
  }
}

class TextInputRequestAutofill extends TextInputCommand {
  const TextInputRequestAutofill();

  @override
  void run(HybridTextEditing textEditing) {
    // No-op: not supported on this platform.
  }
}

class TextInputFinishAutofillContext extends TextInputCommand {
  const TextInputFinishAutofillContext({required this.saveForm});

  final bool saveForm;

  @override
  void run(HybridTextEditing textEditing) {
    // Close the text editing connection. Form is finalizing.
    textEditing.sendTextConnectionClosedToFrameworkIfAny();
    if (saveForm) {
      saveForms();
    }
    // Clean the forms from DOM after submitting them.
    cleanForms();
  }
}

/// Submits the forms currently attached to the DOM.
///
/// Browser will save the information entered to the form.
///
/// Called when the form is finalized with save option `true`.
/// See: https://github.com/flutter/flutter/blob/bf9f3a3dcfea3022f9cf2dfc3ab10b120b48b19d/packages/flutter/lib/src/services/text_input.dart#L1277
void saveForms() {
  dormantForms.forEach((String identifier, EngineAutofillForm form) {
    final submitBtn = form.formElement!.getElementsByClassName('submitBtn').first as DomElement;
    submitBtn.click();
  });
}

/// Removes the forms from the DOM.
///
/// Called when the form is finalized.
void cleanForms() {
  for (final EngineAutofillForm form in dormantForms.values) {
    form._cancelPendingPark();
    form.formElement?.remove();
  }
  dormantForms.clear();
}

/// Translates the message-based communication between the framework and the
/// engine [implementation].
///
/// This class is meant to be used as a singleton.
class TextEditingChannel {
  TextEditingChannel(this.implementation);

  /// Supplies the implementation that responds to the channel messages.
  final HybridTextEditing implementation;

  /// Handles "flutter/textinput" platform messages received from the framework.
  void handleTextInput(ByteData? data, ui.PlatformMessageResponseCallback? callback) {
    const codec = JSONMethodCodec();
    final MethodCall call = codec.decodeMethodCall(data);
    final TextInputCommand command;
    switch (call.method) {
      case 'TextInput.setClient':
        final args = call.arguments! as List<Object?>;
        command = TextInputSetClient(
          clientId: args[0]! as int,
          configuration: InputConfiguration.fromFrameworkMessage(args[1]! as Map<String, Object?>),
        );

      case 'TextInput.updateConfig':
        // Set configuration eagerly because it contains data about the text
        // field used to flush the command queue. However, delay applying the
        // configuration because the strategy may not be available yet.
        implementation.configuration = InputConfiguration.fromFrameworkMessage(
          call.arguments as Map<String, dynamic>,
        );
        command = const TextInputUpdateConfig();

      case 'TextInput.setEditingState':
        command = TextInputSetEditingState(
          state: EditingState.fromFrameworkMessage(call.arguments as Map<String, dynamic>),
        );

      case 'TextInput.show':
        command = const TextInputShow();

      case 'TextInput.setEditableSizeAndTransform':
        command = TextInputSetEditableSizeAndTransform(
          geometry: EditableTextGeometry.fromFrameworkMessage(
            call.arguments as Map<String, dynamic>,
          ),
        );

      case 'TextInput.setStyle':
        command = TextInputSetStyle(
          style: EditableTextStyle.fromFrameworkMessage(call.arguments as Map<String, dynamic>),
        );

      case 'TextInput.clearClient':
        command = const TextInputClearClient();

      case 'TextInput.hide':
        command = const TextInputHide();

      case 'TextInput.requestAutofill':
        // There's no API to request autofill on the web. Instead we let the
        // browser show autofill options automatically, if available. We
        // therefore simply ignore this message.
        command = const TextInputRequestAutofill();

      case 'TextInput.finishAutofillContext':
        command = TextInputFinishAutofillContext(saveForm: call.arguments as bool);

      case 'TextInput.setMarkedTextRect':
        command = const TextInputSetMarkedTextRect();

      case 'TextInput.setCaretRect':
        command = const TextInputSetCaretRect();

      default:
        if (_debugPrintTextInputCommands) {
          print('Received unknown command on flutter/textinput channel: ${call.method}');
        }
        EnginePlatformDispatcher.instance.replyToPlatformMessage(callback, null);
        return;
    }

    implementation.acceptCommand(command, () {
      EnginePlatformDispatcher.instance.replyToPlatformMessage(
        callback,
        codec.encodeSuccessEnvelope(true),
      );
    });
  }

  /// Sends the 'TextInputClient.updateEditingState' message to the framework.
  void updateEditingState(int? clientId, EditingState? editingState) {
    EnginePlatformDispatcher.instance.invokeOnPlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateEditingState', <dynamic>[
          clientId,
          editingState!.toFlutter(),
        ]),
      ),
      _emptyCallback,
    );
  }

  /// Sends the 'TextInputClient.updateEditingStateWithDeltas' message to the framework.
  void updateEditingStateWithDelta(int? clientId, TextEditingDeltaState? editingDeltaState) {
    EnginePlatformDispatcher.instance.invokeOnPlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateEditingStateWithDeltas', <dynamic>[
          clientId,
          editingDeltaState!.toFlutter(),
        ]),
      ),
      _emptyCallback,
    );
  }

  /// Sends the 'TextInputClient.performAction' message to the framework.
  void performAction(int? clientId, String? inputAction) {
    EnginePlatformDispatcher.instance.invokeOnPlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.performAction', <dynamic>[clientId, inputAction]),
      ),
      _emptyCallback,
    );
  }

  /// Sends the 'TextInputClient.onConnectionClosed' message to the framework.
  void onConnectionClosed(int? clientId) {
    EnginePlatformDispatcher.instance.invokeOnPlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.onConnectionClosed', <dynamic>[clientId]),
      ),
      _emptyCallback,
    );
  }

  /// Sends the 'TextInputClient.onFocusReceived' message to the framework.
  void onFocusReceived(int? clientId) {
    EnginePlatformDispatcher.instance.invokeOnPlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.onFocusReceived', <dynamic>[clientId]),
      ),
      (ByteData? data) {
        if (data == null) {
          return;
        }
        final result = const JSONMethodCodec().decodeEnvelope(data) as bool;
        if (!result) {
          printWarning('Text input client did not acquire focus after platform focus received.');
        }
      },
    );
  }
}

/// Text editing singleton.
final HybridTextEditing textEditing = HybridTextEditing();

/// Map for storing forms left attached on the DOM.
///
/// Used for keeping the form elements on the DOM until user confirms to
/// save or cancel them.
///
/// See: https://github.com/flutter/flutter/blob/bf9f3a3dcfea3022f9cf2dfc3ab10b120b48b19d/packages/flutter/lib/src/services/text_input.dart#L1277
final dormantForms = <String, EngineAutofillForm>{};

/// Should be used as a singleton to provide support for text editing in
/// Flutter Web.
///
/// The approach is "hybrid" because it relies on Flutter for
/// displaying, and HTML for user interactions:
///
/// - HTML's contentEditable feature handles typing and text changes.
/// - HTML's selection API handles selection changes and cursor movements.
class HybridTextEditing {
  /// Private constructor so this class can be a singleton.
  ///
  /// The constructor also decides which text editing strategy to use depending
  /// on the operating system and browser engine.
  HybridTextEditing() {
    if (ui_web.browser.operatingSystem == ui_web.OperatingSystem.iOs) {
      // In iOS 26, the text field is blurred right before autofill occurs. We need to keep listening
      // for focus events in order to re-establish the connection with the framework when the text
      // field is focused again for autofill.
      for (final EngineFlutterView view in EnginePlatformDispatcher.instance.views) {
        _addFocusReceivedListenerToView(view.viewId);
      }
      EnginePlatformDispatcher.instance.viewManager.onViewCreated.listen(
        _addFocusReceivedListenerToView,
      );
    }
  }

  late final TextEditingChannel channel = TextEditingChannel(this);

  /// A CSS class name used to identify all elements used for text editing.
  @visibleForTesting
  static const String textEditingClass = 'flt-text-editing';

  int? _clientId;

  /// Flag which shows if there is an ongoing editing.
  ///
  /// Also used to define if a keyboard is needed.
  bool isEditing = false;

  /// Whether [element] is the DOM element currently receiving text input.
  ///
  /// [ViewFocusBinding] uses this to recognize a `focusout` that originated
  /// from the active text-editing element.
  ///
  /// Prefer this over matching on [textEditingClass]. That class is
  /// not guaranteed to be applied by all strategies.
  bool isActiveTextEditingElement(DomElement? element) =>
      isEditing && element != null && element == strategy.domElement;

  InputConfiguration? configuration;

  DefaultTextEditingStrategy? debugTextEditingStrategyOverride;

  /// Supplies the DOM element used for editing.
  late final DefaultTextEditingStrategy strategy =
      debugTextEditingStrategyOverride ??
      (EngineSemantics.instance.semanticsEnabled
          ? SemanticsTextEditingStrategy.ensureInitialized(this)
          : createDefaultTextEditingStrategy(this));

  void acceptCommand(TextInputCommand command, ui.VoidCallback callback) {
    if (_debugPrintTextInputCommands) {
      print('flutter/textinput channel command: ${command.runtimeType}');
    }
    command.run(this);
    callback();
  }

  void _startEditing() {
    assert(!isEditing);
    isEditing = true;
    strategy.enable(
      configuration!,
      onChange: (EditingState? editingState, TextEditingDeltaState? editingDeltaState) {
        if (configuration!.enableDeltaModel) {
          channel.updateEditingStateWithDelta(_clientId, editingDeltaState);
        } else {
          channel.updateEditingState(_clientId, editingState);
        }
      },
      onAction: (String? inputAction) {
        channel.performAction(_clientId, inputAction);
      },
    );
  }

  void stopEditing() {
    assert(isEditing);
    isEditing = false;
    strategy.disable();
  }

  void sendTextConnectionClosedToFrameworkIfAny() {
    if (isEditing) {
      stopEditing();
      channel.onConnectionClosed(_clientId);
    }
  }

  void _addFocusReceivedListenerToView(int viewId) {
    final EngineFlutterView? view = EnginePlatformDispatcher.instance.viewManager[viewId];
    view!.dom.textEditingHost.addEventListener(
      'focusin',
      createDomEventListener(_handleFocusReceived),
    );
  }

  void _handleFocusReceived(DomEvent event) {
    if (isEditing) {
      return;
    }
    final target = event.target as DomElement?;
    if (target == null) {
      return;
    }
    if (target.classList.contains(HybridTextEditing.textEditingClass)) {
      channel.onFocusReceived(_clientId);
    }
  }
}

/// Information on the font and alignment of a text editing element.
///
/// This information is received via TextInput.setStyle message.
class EditableTextStyle {
  EditableTextStyle({
    required this.textDirection,
    required this.fontSize,
    required this.textAlign,
    required this.fontFamily,
    required this.fontWeight,
    required this.letterSpacing,
    required this.wordSpacing,
    required this.lineHeight,
  });

  factory EditableTextStyle.fromFrameworkMessage(Map<String, dynamic> flutterStyle) {
    assert(flutterStyle.containsKey('fontSize'));
    assert(flutterStyle.containsKey('fontFamily'));
    assert(flutterStyle.containsKey('textAlignIndex'));
    assert(flutterStyle.containsKey('textDirectionIndex'));

    final textAlignIndex = flutterStyle['textAlignIndex'] as int;
    final textDirectionIndex = flutterStyle['textDirectionIndex'] as int;
    final fontWeightIndex = flutterStyle['fontWeightIndex'] as int?;

    // Convert [fontWeightIndex] to its CSS equivalent value.
    final String fontWeight = fontWeightIndex != null
        ? fontWeightIndexToCss(fontWeightIndex: fontWeightIndex)
        : 'normal';

    // Also convert [textAlignIndex] and [textDirectionIndex] to their
    // corresponding enum values in [ui.TextAlign] and [ui.TextDirection]
    // respectively.
    return EditableTextStyle(
      fontSize: flutterStyle.tryDouble('fontSize'),
      fontFamily: flutterStyle.tryString('fontFamily'),
      textAlign: ui.TextAlign.values[textAlignIndex],
      textDirection: ui.TextDirection.values[textDirectionIndex],
      fontWeight: fontWeight,
      letterSpacing: flutterStyle.tryDouble('letterSpacing'),
      wordSpacing: flutterStyle.tryDouble('wordSpacing'),
      lineHeight: flutterStyle.tryDouble('lineHeight'),
    );
  }

  /// This information will be used for changing the style of the hidden input
  /// element, which will match it's size to the size of the editable widget.
  final double? fontSize;
  final String fontWeight;
  final String? fontFamily;
  final ui.TextAlign textAlign;
  final ui.TextDirection textDirection;
  final double? letterSpacing;
  final double? wordSpacing;
  final double? lineHeight;

  String? get align => textAlignToCssValue(textAlign, textDirection);

  String get cssFont => '$fontWeight ${fontSize}px ${canonicalizeFontFamily(fontFamily)}';

  void applyToDomElement(DomHTMLElement domElement) {
    domElement.style
      ..textAlign = align!
      ..font = cssFont
      ..letterSpacing = letterSpacing != null ? '${letterSpacing}px' : ''
      ..wordSpacing = wordSpacing != null ? '${wordSpacing}px' : ''
      ..lineHeight = lineHeight != null ? '${lineHeight}px' : 'normal';
    applyIosMinimumFontSize(domElement, fontSize);
  }
}

/// Describes the location and size of the editing element on the screen.
///
/// This information is received via "TextInput.setEditableSizeAndTransform"
/// message from the framework.
@immutable
class EditableTextGeometry {
  const EditableTextGeometry({
    required this.width,
    required this.height,
    required this.globalTransform,
  });

  /// Parses the geometry from a message sent by the framework.
  factory EditableTextGeometry.fromFrameworkMessage(Map<String, dynamic> encodedGeometry) {
    assert(encodedGeometry.containsKey('width'));
    assert(encodedGeometry.containsKey('height'));
    assert(encodedGeometry.containsKey('transform'));

    final transformList = List<double>.from(
      encodedGeometry.readList('transform').map((dynamic e) => (e as num).toDouble()),
    );
    return EditableTextGeometry(
      width: encodedGeometry.readDouble('width'),
      height: encodedGeometry.readDouble('height'),
      globalTransform: Float32List.fromList(transformList),
    );
  }

  /// The width of the editable in local coordinates, i.e. before applying [globalTransform].
  final double width;

  /// The height of the editable in local coordinates, i.e. before applying [globalTransform].
  final double height;

  /// The aggregate transform rooted at the global (screen) coordinate system
  /// that places and sizes the editable.
  ///
  /// For correct sizing this transform must be applied to the [width] and
  /// [height] fields.
  final Float32List globalTransform;

  /// Applies this geometry to the DOM element.
  ///
  /// This assumes that the parent of the [domElement] has identity transform
  /// applied to it (i.e. the default). If the parent has a non-identity
  /// transform applied, this method will misplace the [domElement]. For
  /// example, if the editable DOM element is nested inside the semantics
  /// tree the semantics tree provides the placement parameters, in which
  /// case this method should not be used.
  void applyToDomElement(DomHTMLElement domElement) {
    final String cssTransform = float64ListToCssTransform(globalTransform);
    domElement.style
      ..width = '${width}px'
      ..height = '${height}px'
      ..transform = cssTransform;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is EditableTextGeometry &&
        other.width == width &&
        other.height == height &&
        listEquals<double>(other.globalTransform, globalTransform);
  }

  @override
  int get hashCode => Object.hash(width, height, Object.hashAll(globalTransform));
}
