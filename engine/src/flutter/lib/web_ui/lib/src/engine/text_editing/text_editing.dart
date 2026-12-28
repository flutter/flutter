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
const Duration kTransientBlurSettleDelay = Duration(milliseconds: 100);

/// The class of autofill fields that are not focused, but placed where the user
/// sees them. The styles are in `StyleManager`.
const String _autofillFieldClass = 'flt-autofill-field';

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
    elementStyle
      ..width = '0'
      ..height = '0';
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

  /// The unique identifier of the focused field, or null if this form was
  /// [prerender]ed and none of its fields has been focused yet.
  final String? focusedElementId;

  /// Listeners that forward autofills while the form is [_isIdle].
  ///
  /// While the form is awake, the text editing strategy manages the listeners
  /// instead. See [addInputEventListeners].
  final List<DomSubscription> _idleSubscriptions = <DomSubscription>[];

  /// Whether the form can be autofilled although none of its fields is focused.
  ///
  /// This is the case while its group is in [registeredAutofillGroups].
  bool _isIdle = false;

  /// What the framework last said about the fields of this form, or null if it
  /// did not register them.
  Map<String, FieldItem>? get _registeredItems {
    if (associateFocusedElementByAttribute) {
      // With semantics enabled, the semantics tree places the fields.
      return null;
    }
    for (final EngineAutofillForm form in registeredAutofillGroups.values) {
      if (form.formIdentifier == formIdentifier) {
        return form.items;
      }
    }
    return null;
  }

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
  /// WebKit refuses to autofill an input that is zero-sized, so synthetic
  /// autofill fields must keep a real size on WebKit, while other engines
  /// tolerate zero-sized fields. An engine check is used rather than the active
  /// text editing strategy because in semantics mode the active strategy is
  /// [SemanticsTextEditingStrategy], not the Safari/iOS strategy, so the
  /// strategy type alone would miss WebKit there.
  bool get _isWebKit => ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit;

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

    final Map<String, FieldItem> items;

    // If there is only one text field in the autofill model, `fields` will be
    // null. `focusedElementAutofill` contains the information about the one
    // text field.
    if (fields != null) {
      items = _fieldItemsFromFrameworkMessage(fields);
    } else {
      final autofillInfo = AutofillInfo.fromFrameworkMessage(focusedElementAutofill);

      // Any `inputType` is okay here since this will not be used to create the focused element
      // here. The focused element is a special case that is created outside of the
      // `EngineAutofillForm`.
      const EngineInputType inputType = EngineInputType.none;

      items = <String, FieldItem>{
        autofillInfo.uniqueIdentifier: FieldItem(inputType: inputType, autofillInfo: autofillInfo),
      };
    }

    return EngineAutofillForm(
      viewId: viewId,
      items: items,
      formIdentifier: _getFormIdentifier(items),
      focusedElementId: focusedElementAutofill.readString('uniqueIdentifier'),
    );
  }

  /// Creates an [EngineAutofillForm] for an autofill group that has no focused
  /// field.
  ///
  /// The `fields` argument has the same format as in [fromFrameworkMessage], and
  /// must not be empty.
  ///
  /// The form has no DOM elements until [prerender] is called.
  static EngineAutofillForm fromUnfocusedGroup(List<dynamic> fields) {
    assert(fields.isNotEmpty);
    final Map<String, FieldItem> items = _fieldItemsFromFrameworkMessage(fields);
    return EngineAutofillForm(
      // All fields of an autofill group are in the same view.
      viewId: (fields.first as Map<String, dynamic>).tryInt('viewId') ?? kImplicitViewId,
      items: items,
      formIdentifier: _getFormIdentifier(items),
      focusedElementId: null,
    );
  }

  static Map<String, FieldItem> _fieldItemsFromFrameworkMessage(List<dynamic> fields) {
    final items = <String, FieldItem>{};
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

      final Map<String, dynamic>? geometry = field.tryJson('geometry');
      items[autofillInfo.uniqueIdentifier] = FieldItem(
        inputType: inputType,
        autofillInfo: autofillInfo,
        obscureText: field.tryBool('obscureText') ?? false,
        readOnly: field.tryBool('readOnly') ?? false,
        geometry: geometry == null ? null : EditableTextGeometry.fromFrameworkMessage(geometry),
      );
    }
    return items;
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

    EngineAutofillForm? existingForm =
        dormantForms[formIdentifier] ?? _takePrerenderedForm(formIdentifier);
    existingForm?._endIdle();
    if (existingForm != null &&
        existingForm.associateFocusedElementByAttribute != associateFocusedElementByAttribute) {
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
      final DomElement oldFocusedElement = elements[focusedAutofill.uniqueIdentifier]!;
      elements[focusedAutofill.uniqueIdentifier] = focusedElement;
      oldFocusedElement.replaceWith(focusedElement);
    }

    _updateFieldValues();
    _placeRegisteredFields();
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
    field.applyToDomElement(synthetic);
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

  /// Adds the form to the DOM before any of its fields is focused.
  ///
  /// Browsers look for forms to autofill when the page loads, and password
  /// managers expect to find the fields where the user sees them. Without this,
  /// there is nothing to find until the user focuses one of the fields.
  ///
  /// The first [wakeUp] of a form with the same [formIdentifier] takes over the
  /// DOM elements.
  ///
  /// See: https://github.com/flutter/flutter/issues/127694
  void prerender() {
    formElement = _createFormElementAndFields();
    for (final MapEntry<String, DomHTMLElement>(key: id, value: element) in elements.entries) {
      final EditingState editingState = items[id]!.autofillInfo.editingState;
      editingState.applyTextToDomElement(element);
      _lastFrameworkText[id] = editingState.text;
    }
    _insertEditingElementInView(formElement!, viewId);
    _startIdle();
  }

  /// Keeps the form autofillable while none of its fields is focused.
  ///
  /// Values that are autofilled are sent to the framework right away, because
  /// there might never be a text input connection that picks them up.
  void _startIdle() {
    assert(!_isIdle);
    _isIdle = true;
    final DomHTMLElement? lastFocusedElement = elements[focusedElementId];
    if (lastFocusedElement != null) {
      // The text editing strategy kept this element in sync with the framework.
      _lastFrameworkText[focusedElementId!] = EditingState.fromDomElement(lastFocusedElement).text;
    }
    for (final MapEntry<String, DomHTMLElement>(key: id, value: element) in elements.entries) {
      final AutofillInfo autofill = items[id]!.autofillInfo;
      _idleSubscriptions.addAll(<DomSubscription>[
        DomSubscription(
          element,
          'input',
          createDomEventListener((DomEvent event) {
            _handleChange(element, autofill);
            // The framework has this value now. If it holds a different one by
            // the time the form wakes up, then the app changed it.
            _lastFrameworkText[id] = _lastSentAutofillText[id]!;
          }),
        ),
        DomSubscription(element, 'beforeinput', createDomEventListener(_preventUserInput)),
        for (final type in const <String>['focus', 'input'])
          DomSubscription(
            element,
            type,
            createDomEventListener((DomEvent event) => _scheduleFocusReport(id, element)),
          ),
      ]);
    }
    _placeRegisteredFields();
  }

  /// Reverts [_startIdle], and does nothing if the form is not idle.
  void _endIdle() {
    if (!_isIdle) {
      return;
    }
    _isIdle = false;
    for (final DomSubscription subscription in _idleSubscriptions) {
      subscription.cancel();
    }
    _idleSubscriptions.clear();
    _focusReportTimer?.cancel();
    _focusReportTimer = null;
    elements.values.forEach(_unplaceField);
  }

  Timer? _focusReportTimer;

  /// Tells the framework that the browser moved the focus to a field.
  ///
  /// Password managers leave the focus in a field after they have filled the
  /// form, so that the user can continue to type, or press enter to log in. To
  /// make that work, the text field in the app has to gain focus, too.
  ///
  /// While they fill the form, they focus one field after the other. If the app
  /// followed immediately, it would take the focus back from the next field, so
  /// this waits until the focus has settled.
  void _scheduleFocusReport(String id, DomHTMLElement element) {
    if (isIosSafari) {
      // See [HybridTextEditing._handleFocusReceived].
      return;
    }
    _focusReportTimer?.cancel();
    _focusReportTimer = Timer(kTransientBlurSettleDelay, () {
      _focusReportTimer = null;
      final FieldItem? item = _registeredItems?[id];
      // The user has to see where the text goes.
      final bool isEditableByUser = item != null && item.geometry != null && !item.readOnly;
      if (isEditableByUser && domDocument.activeElement == element) {
        EnginePlatformDispatcher.instance.invokeOnPlatformMessage(
          'flutter/textinput',
          const JSONMethodCodec().encodeMethodCall(
            MethodCall('TextInputClient.onAutofillFocusReceived', <dynamic>[id]),
          ),
          _emptyCallback,
        );
      }
    });
  }

  /// Prevents the user from editing a field that is not focused in the app.
  ///
  /// Password managers focus the fields that they fill. Until the app has focused
  /// the text field, or if it does not do so, the user cannot see where the text
  /// goes.
  ///
  /// Autofills either do not fire `beforeinput`, or fire it with the input type
  /// `insertReplacementText`.
  static void _preventUserInput(DomEvent event) {
    final String? inputType = (event['inputType'] as JSString?)?.toDart;
    if (inputType != 'insertReplacementText') {
      event.preventDefault();
    }
  }

  /// Puts each field that is not focused where the user sees it.
  ///
  /// To protect the user from giving away credentials unnoticed, password
  /// managers only fill a field if it has a reasonable size, is inside of the
  /// viewport, and is what `elementFromPoint` returns for its center. A field that
  /// the user cannot see must not pass these checks, so it is placed off screen.
  void _placeRegisteredFields() {
    final Map<String, FieldItem>? registeredItems = _registeredItems;
    if (registeredItems == null) {
      return;
    }
    for (final MapEntry<String, DomHTMLElement>(key: id, value: element) in elements.entries) {
      if (id == focusedElementId && !_isIdle) {
        // Placed by the text editing strategy.
        continue;
      }
      final FieldItem item = registeredItems[id]!;
      item._applyFlagsToDomElement(element);
      element.classList.add(_autofillFieldClass);
      // Without this, a click would move the focus of the browser to the field
      // before the app decides which text field gains focus, if any. The event
      // still bubbles, so the app gets it. This is a no-op if the listener has
      // already been added.
      element.addEventListener('mousedown', preventDefaultListener);

      final DomCSSStyleDeclaration style = element.style;
      final EditableTextGeometry? geometry = item.geometry;
      style.position = 'absolute';
      if (geometry == null) {
        style
          ..top = '${offScreenOffset}px'
          ..left = '${offScreenOffset}px'
          // Browsers may not autofill fields that are too small.
          ..width = '200px'
          ..height = '30px'
          ..transform = ''
          ..pointerEvents = 'none';
      } else {
        style
          ..top = '0'
          ..left = '0'
          // On iOS, a tap or a long press on an input element has native effects
          // that cannot be prevented, like showing the keyboard. There, password
          // managers mostly rely on the autofill service of the system, which does
          // not need the fields to get pointer events.
          ..pointerEvents = isIosSafari ? 'none' : 'auto'
          // Show the cursor that the framework has set on the view.
          ..cursor = 'inherit';
        geometry.applyToDomElement(element);
      }
    }
  }

  /// Reverts what [_placeRegisteredFields] did to the [element].
  void _unplaceField(DomHTMLElement element) {
    element.classList.remove(_autofillFieldClass);
    element.removeEventListener('mousedown', preventDefaultListener);
    element.style
      ..position = ''
      ..top = ''
      ..left = ''
      ..width = ''
      ..height = ''
      ..transform = ''
      ..pointerEvents = ''
      ..cursor = '';
    _styleAutofillElements(
      element,
      shouldHideElement: !_isWebKit,
      shouldDisablePointerEvents: _isWebKit,
    );
  }

  /// Updates the fields after the framework has registered [items] in place of
  /// [previousItems].
  void _updateRegisteredFields(Map<String, FieldItem> previousItems, Map<String, FieldItem> items) {
    for (final MapEntry<String, DomHTMLElement>(key: id, value: element) in elements.entries) {
      if (id == focusedElementId && !_isIdle) {
        // Updated through `setEditingState`.
        continue;
      }
      final FieldItem item = items[id]!;
      final FieldItem? previousItem = previousItems[id];
      if (previousItem == null) {
        // The form is from an earlier registration, in which the fields may have
        // had different hints. For example, a password field may ask for a new
        // password after the user switched from logging in to signing up.
        item.applyToDomElement(element);
      }
      final String text = item.autofillInfo.editingState.text;
      if (text == previousItem?.autofillInfo.editingState.text) {
        // If the element has a different value, then the browser autofilled it
        // without telling us. See [_updateFieldValues].
        continue;
      }
      _lastFrameworkText[id] = text;
      if (EditingState.fromDomElement(element).text != text) {
        item.autofillInfo.editingState.applyTextToDomElement(element);
      }
    }
    _placeRegisteredFields();
  }

  /// Called when the framework unregisters the fields of this form.
  void _handleUnregistered() {
    if (_isIdle) {
      _endIdle();
      // A dormant form stays in the DOM until the autofill context is finalized.
      _styleAutofillElements(formElement!, isOffScreen: true);
      return;
    }
    for (final MapEntry<String, DomHTMLElement>(key: id, value: element) in elements.entries) {
      if (id != focusedElementId) {
        _unplaceField(element);
      }
    }
  }

  /// Removes the form from the DOM.
  void _discard() {
    _endIdle();
    formElement?.remove();
  }

  /// Ends the idle state and returns the element of the field with the given [id],
  /// so that the text editing strategy can use it.
  ///
  /// Password managers keep track of the elements that they have found in the
  /// page. For example, they add listeners to show their menu when a field gains
  /// focus. If the field got a new element at that point, there would be no menu.
  DomHTMLElement? _takeIdleElement(String id) {
    final DomHTMLElement? element = elements[id];
    if (!_isIdle || element == null) {
      return null;
    }
    if (isIosSafari && element == domDocument.activeElement) {
      // [IOSTextEditingStrategy] needs the element to fire a `focus` event.
      return null;
    }
    _endIdle();
    element.style
      ..pointerEvents = ''
      ..width = ''
      ..height = '';
    return element;
  }

  /// Whether [prerender]ing this form results in the same DOM as [other].
  bool _hasSameFields(EngineAutofillForm other) {
    if (viewId != other.viewId || items.length != other.items.length) {
      return false;
    }
    final Iterator<FieldItem> otherItems = other.items.values.iterator;
    for (final FieldItem item in items.values) {
      otherItems.moveNext();
      final FieldItem otherItem = otherItems.current;
      if (item.inputType != otherItem.inputType ||
          item.autofillInfo.uniqueIdentifier != otherItem.autofillInfo.uniqueIdentifier ||
          item.autofillInfo.autofillHint != otherItem.autofillInfo.autofillHint ||
          item.autofillInfo.placeholder != otherItem.autofillInfo.placeholder) {
        return false;
      }
    }
    return true;
  }

  /// Makes the form dormant.
  ///
  /// A dormant form stays in the DOM and does not interact with the framework until it's woken up,
  /// unless the framework has registered its fields. In that case, the fields stay autofillable.
  ///
  /// The form is kept in the DOM to:
  /// 1. Allow the browser to autofill it.
  /// 2. Allow submitting the form later.
  void goDormant() {
    assert(formElement != null);

    dormantForms[formIdentifier] = this;
    _styleAutofillElements(formElement!, isOffScreen: true);
    if (_registeredItems != null) {
      _startIdle();
    }
  }

  /// Creates the form and its fields.
  ///
  /// The [focusedElement] is used for the field described by [focusedAutofill].
  /// Both are null when no field is focused.
  DomHTMLFormElement _createFormElementAndFields([
    DomHTMLElement? focusedElement,
    AutofillInfo? focusedAutofill,
  ]) {
    assert((focusedElement == null) == (focusedAutofill == null));
    assert(this.formElement == null);
    assert(elements.isEmpty);

    final DomHTMLFormElement formElement = createDomHTMLFormElement();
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
      if (focusedElement != null &&
          field.autofillInfo.uniqueIdentifier == focusedAutofill!.uniqueIdentifier) {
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
        field.applyToDomElement(htmlElement);

        // Safari does not respect elements that are invisible (or
        // have no size) and that leads to issues with autofill only partially
        // working (ref: https://github.com/flutter/flutter/issues/71275).
        // Thus, we have to make sure that the elements remain invisible to users,
        // but not to Safari for autofill to work. Since these elements are
        // sized and placed on the DOM, we also have to disable pointer events.
        _styleAutofillElements(
          htmlElement,
          shouldHideElement: !_isWebKit,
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
    final DomHTMLInputElement submitButton = createDomHTMLInputElement()..tabIndex = -1;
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
      // Focused elements are updated directly through `setEditingState`.
      if (key != focusedElementId) {
        // A non-focused field's DOM value and the framework's stored value can
        // diverge in two ways. When the browser autofills the field while the
        // form is dormant, the DOM holds a value the framework has not seen yet,
        // so it must be forwarded and kept. Otherwise the framework is the source
        // of truth, either it just changed (a programmatic update) or it is
        // already in sync. The last framework value per field tells them apart:
        // an autofill is an unchanged framework value next to a changed DOM value.
        final domEditingState = EditingState.fromDomElement(element);
        final String frameworkText = autofill.editingState.text;
        final String lastFrameworkText =
            _lastFrameworkText[autofill.uniqueIdentifier] ?? frameworkText;
        _lastFrameworkText[autofill.uniqueIdentifier] = frameworkText;

        final frameworkUnchanged = frameworkText == lastFrameworkText;
        if (frameworkUnchanged &&
            domEditingState.text.isNotEmpty &&
            domEditingState.text != frameworkText) {
          // The browser autofilled this field. Forward the new value and keep it
          // instead of clearing it.
          if (domEditingState.text != _lastSentAutofillText[autofill.uniqueIdentifier]) {
            _sendAutofillEditingState(autofill.uniqueIdentifier, domEditingState);
          }
          continue;
        }
        // The framework wins: it changed (a programmatic update) or is in sync.
        // Non-focused elements do not have selection, and applying selection on
        // them may cause them to gain focus unexpectedly.
        autofill.editingState.applyTextToDomElement(element);
      }
    }
  }

  /// Listens to `onInput` event on the form fields.
  ///
  /// Registering to the listeners could have been done in the constructor.
  /// On the other hand, overall for text editing there is already a lifecycle
  /// for subscriptions: All the subscriptions of the DOM elements are to the
  /// `subscriptions` property of [DefaultTextEditingStrategy].
  /// [TextEditingStrategy] manages all subscription lifecycle. All
  /// listeners with no exceptions are added during
  /// [TextEditingStrategy.addEventHandlers] method call and all
  /// listeners are removed during [TextEditingStrategy.disable] method call.
  List<DomSubscription> addInputEventListeners() {
    final Iterable<String> keys = elements.keys;
    final subscriptions = <DomSubscription>[];

    void addSubscriptionForKey(String key) {
      final DomHTMLElement element = elements[key]!;
      subscriptions.add(
        DomSubscription(
          element,
          'input',
          createDomEventListener((DomEvent e) {
            if (items[key] == null) {
              throw StateError('AutofillInfo must have a valid uniqueIdentifier.');
            } else if (key != focusedElementId) {
              // `input` events on the focused element are handled elsewhere.
              final AutofillInfo autofillInfo = items[key]!.autofillInfo;
              _handleChange(element, autofillInfo);
            }
          }),
        ),
      );
    }

    keys.forEach(addSubscriptionForKey);
    return subscriptions;
  }

  void _handleChange(DomHTMLElement domElement, AutofillInfo autofillInfo) {
    final newEditingState = EditingState.fromDomElement(domElement);
    _sendAutofillEditingState(autofillInfo.uniqueIdentifier, newEditingState);
  }

  /// Sends the 'TextInputClient.updateEditingStateWithTag' message to the framework.
  void _sendAutofillEditingState(String tag, EditingState editingState) {
    _lastSentAutofillText[tag] = editingState.text;
    EnginePlatformDispatcher.instance.invokeOnPlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateEditingStateWithTag', <dynamic>[
          0,
          <String, dynamic>{tag: editingState.toFlutter()},
        ]),
      ),
      _emptyCallback,
    );
  }
}

/// Holds information about a single field in an autofill group.
class FieldItem {
  FieldItem({
    required this.inputType,
    required this.autofillInfo,
    this.obscureText = false,
    this.readOnly = false,
    this.geometry,
  });

  /// The input type of the field.
  final EngineInputType inputType;

  /// The autofill information for the field.
  final AutofillInfo autofillInfo;

  /// Whether the field hides its text from the user.
  final bool obscureText;

  /// Whether the user cannot edit the field.
  final bool readOnly;

  /// Where the field is, or null if the user cannot see it or if the framework
  /// did not say.
  final EditableTextGeometry? geometry;

  /// Sets the attributes of an element that represents this field while the field
  /// is not focused.
  void applyToDomElement(DomHTMLElement element) {
    autofillInfo.applyToDomElement(element);
    _applyFlagsToDomElement(element);
  }

  void _applyFlagsToDomElement(DomHTMLElement element) {
    if (obscureText && element.isA<DomHTMLInputElement>()) {
      // Browsers and password managers treat the value of any other type as
      // something that is not secret. For example, they may store it unencrypted
      // to suggest it later. The type is not reverted when the user reveals the
      // text, because that does not make it less secret.
      element.setAttribute('type', 'password');
    }
    if (readOnly) {
      element.setAttribute('readonly', 'readonly');
    } else {
      element.removeAttribute('readonly');
    }
  }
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

  @override
  void initializeTextEditing(
    InputConfiguration inputConfig, {
    required OnChangeCallback onChange,
    required OnActionCallback onAction,
  }) {
    assert(!isEnabled);
    _pendingBlurConnectionCloseTimer?.cancel();
    _pendingBlurConnectionCloseTimer = null;

    // The -1 tab index value makes this element not reachable by keyboard.
    domElement = (_takeIdleElement(inputConfig) ?? inputConfig.inputType.createDomElement())
      ..tabIndex = -1;
    applyConfiguration(inputConfig);

    _setStaticStyleAttributes(activeDomElement);
    style?.applyToDomElement(activeDomElement);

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
  }

  /// Returns the element that represents the field while it is not focused, if
  /// there is one.
  DomHTMLElement? _takeIdleElement(InputConfiguration inputConfig) {
    final EngineAutofillForm? group = inputConfig.autofillGroup;
    final String? fieldId = inputConfig.autofill?.uniqueIdentifier;
    if (group == null || fieldId == null) {
      return null;
    }
    for (final form in <EngineAutofillForm>[...dormantForms.values, ...prerenderedForms.values]) {
      if (form.formIdentifier == group.formIdentifier) {
        final DomHTMLElement? element = form._takeIdleElement(fieldId);
        if (!inputConfig.obscureText && inputConfig.autofill!.autofillHint == null) {
          // Undo [FieldItem.applyToDomElement]. In all other cases,
          // [applyConfiguration] sets the type.
          element?.removeAttribute('type');
        }
        return element;
      }
    }
    return null;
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
    if (inputConfiguration.autofillGroup != null) {
      subscriptions.addAll(inputConfiguration.autofillGroup!.addInputEventListeners());
    }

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
      _styleAutofillElements(activeDomElement, isOffScreen: true);
      inputConfiguration.autofillGroup?.goDormant();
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
  }

  void placeElement() {
    moveFocusToActiveDomElement();
  }

  void placeForm() {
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
      lastEditingState = newEditingState;
      _editingDeltaState = newTextEditingDeltaState;
      onChange!(lastEditingState, _editingDeltaState);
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
          textEditing.sendTextConnectionClosedToFrameworkIfAny();
        });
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
    if (inputConfiguration.autofillGroup != null) {
      subscriptions.addAll(inputConfiguration.autofillGroup!.addInputEventListeners());
    }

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
        createDomEventListener((DomEvent _) {
          // Cancel previous timer if exists.
          _schedulePlacement();
        }),
      ),
    );

    _addTapListener();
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
    if (inputConfiguration.autofillGroup != null) {
      subscriptions.addAll(inputConfiguration.autofillGroup!.addInputEventListeners());
    }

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
    if (inputConfiguration.autofillGroup != null) {
      subscriptions.addAll(inputConfiguration.autofillGroup!.addInputEventListeners());
    }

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

/// Responds to the 'TextInput.registerAutofillGroup' message.
class TextInputRegisterAutofillGroup extends TextInputCommand {
  const TextInputRegisterAutofillGroup({required this.groupId, required this.form});

  final String groupId;
  final EngineAutofillForm form;

  @override
  void run(HybridTextEditing textEditing) {
    if (EngineSemantics.instance.semanticsEnabled ||
        EnginePlatformDispatcher.instance.viewManager[form.viewId] == null) {
      // The semantics tree already has an element for each text field.
      _unregisterAutofillGroup(groupId, textEditing);
      return;
    }

    EngineAutofillForm? previousForm = registeredAutofillGroups[groupId];
    if (previousForm != null && !previousForm._hasSameFields(form)) {
      _unregisterAutofillGroup(groupId, textEditing);
      previousForm = null;
    }
    registeredAutofillGroups[groupId] = form;

    final EngineAutofillForm? existingForm = _findForm(groupId, form.formIdentifier, textEditing);
    if (previousForm != null) {
      // Keep the elements. A password manager may be about to fill them.
      //
      // There is no existing form if the autofill context was finalized. Do not
      // add it again until a field is focused. Browsers take a form that
      // reappears as a sign that the login failed, and do not offer to save the
      // credentials.
      existingForm?._updateRegisteredFields(previousForm.items, form.items);
    } else if (existingForm == null) {
      prerenderedForms[groupId] = form..prerender();
    } else if (dormantForms[form.formIdentifier] == existingForm &&
        !existingForm._isIdle &&
        existingForm != _activeForm(textEditing)) {
      existingForm
        .._startIdle()
        .._updateRegisteredFields(const <String, FieldItem>{}, form.items);
    } else {
      existingForm._updateRegisteredFields(const <String, FieldItem>{}, form.items);
    }
  }
}

/// Responds to the 'TextInput.unregisterAutofillGroup' message.
class TextInputUnregisterAutofillGroup extends TextInputCommand {
  const TextInputUnregisterAutofillGroup({required this.groupId});

  final String groupId;

  @override
  void run(HybridTextEditing textEditing) {
    _unregisterAutofillGroup(groupId, textEditing);
  }
}

EngineAutofillForm? _activeForm(HybridTextEditing textEditing) {
  if (!textEditing.isEditing) {
    return null;
  }
  final EngineAutofillForm? form = textEditing.strategy.inputConfiguration.autofillGroup;
  return form?.formElement == null ? null : form;
}

/// Finds the form that currently has the DOM elements of a registered group.
EngineAutofillForm? _findForm(
  String groupId,
  String formIdentifier,
  HybridTextEditing textEditing,
) {
  final EngineAutofillForm? activeForm = _activeForm(textEditing);
  if (activeForm?.formIdentifier == formIdentifier) {
    return activeForm;
  }
  return dormantForms[formIdentifier] ?? prerenderedForms[groupId];
}

void _unregisterAutofillGroup(String groupId, HybridTextEditing textEditing) {
  final EngineAutofillForm? registeredForm = registeredAutofillGroups.remove(groupId);
  if (registeredForm == null) {
    return;
  }
  final EngineAutofillForm? prerenderedForm = prerenderedForms.remove(groupId);
  if (prerenderedForm != null) {
    prerenderedForm._discard();
  } else {
    _findForm(groupId, registeredForm.formIdentifier, textEditing)?._handleUnregistered();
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
    form._discard();
  }
  dormantForms.clear();
}

/// Unregisters all [registeredAutofillGroups].
void unregisterAutofillGroups() {
  for (final String groupId in registeredAutofillGroups.keys.toList()) {
    _unregisterAutofillGroup(groupId, textEditing);
  }
}

/// Removes the form with the given [formIdentifier] from [prerenderedForms] and
/// returns it, so that it can be woken up.
///
/// Returns null if there is no such form.
EngineAutofillForm? _takePrerenderedForm(String formIdentifier) {
  for (final MapEntry<String, EngineAutofillForm>(key: groupId, value: form)
      in prerenderedForms.entries) {
    if (form.formIdentifier == formIdentifier) {
      prerenderedForms.remove(groupId);
      return form.._endIdle();
    }
  }
  return null;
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

      case 'TextInput.registerAutofillGroup':
        final arguments = call.arguments! as Map<String, dynamic>;
        command = TextInputRegisterAutofillGroup(
          groupId: arguments.readString('groupId'),
          form: EngineAutofillForm.fromUnfocusedGroup(arguments['fields']! as List<dynamic>),
        );

      case 'TextInput.unregisterAutofillGroup':
        command = TextInputUnregisterAutofillGroup(groupId: call.arguments! as String);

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

/// The autofill groups that the framework has registered, by the group ID that
/// the framework assigned.
///
/// The values are what the framework said last about the fields. The DOM elements
/// may belong to a different [EngineAutofillForm] with the same
/// [EngineAutofillForm.formIdentifier].
final registeredAutofillGroups = <String, EngineAutofillForm>{};

/// Forms of autofill groups in which no field has been focused yet, by the group
/// ID that the framework assigned.
///
/// These are kept apart from the [dormantForms], because the user has not
/// interacted with them. They must not be submitted by [saveForms] or removed by
/// [cleanForms] when the autofill context of another group is finalized.
///
/// See [EngineAutofillForm.prerender].
final prerenderedForms = <String, EngineAutofillForm>{};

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
