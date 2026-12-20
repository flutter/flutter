// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';

import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../dom.dart';
import '../platform_dispatcher.dart';
import '../text_editing/input_type.dart';
import '../text_editing/text_editing.dart';
import 'semantics.dart';

/// Text editing used by accessibility mode.
///
/// [SemanticsTextEditingStrategy] assumes the caller will own the creation,
/// insertion and disposal of the DOM element. Due to this
/// [initializeElementPlacement], [initializeTextEditing] and
/// [disable] strategies are handled differently.
///
/// This class is still responsible for hooking up the DOM element with the
/// [HybridTextEditing] instance so that changes are communicated to Flutter.
class SemanticsTextEditingStrategy extends DefaultTextEditingStrategy {
  /// Creates a [SemanticsTextEditingStrategy] that eagerly instantiates
  /// [domElement] so the caller can insert it before calling
  /// [SemanticsTextEditingStrategy.enable].
  SemanticsTextEditingStrategy(super.owner);

  /// Initializes the [SemanticsTextEditingStrategy] singleton.
  ///
  /// This method must be called prior to accessing [instance].
  static SemanticsTextEditingStrategy ensureInitialized(HybridTextEditing owner) {
    if (_instance != null && _instance?.owner == owner) {
      return _instance!;
    }
    return _instance = SemanticsTextEditingStrategy(owner);
  }

  /// The [SemanticsTextEditingStrategy] singleton.
  static SemanticsTextEditingStrategy get instance => _instance!;
  static SemanticsTextEditingStrategy? _instance;

  /// The text field whose DOM element is currently used for editing.
  ///
  /// If this field is null, no editing takes place.
  SemanticTextField? activeTextField;

  /// Current input configuration supplied by the "flutter/textinput" channel.
  InputConfiguration? inputConfig;

  /// Whether an autofill form has been woken up for the active field.
  ///
  /// Tracked locally because the base strategy's `_appendedToForm` is private
  /// to its library, and [SemanticsTextEditingStrategy] fully overrides
  /// [disable] (it never calls `super.disable()`).
  bool _formIsActive = false;

  /// The semantics implementation does not operate on DOM nodes, but only
  /// remembers the config and callbacks. This is because the DOM nodes are
  /// supplied in the semantics update and enabled by [activate].
  @override
  void enable(
    InputConfiguration inputConfig, {
    required OnChangeCallback onChange,
    required OnActionCallback onAction,
  }) {
    this.inputConfig = inputConfig;
    this.onChange = onChange;
    this.onAction = onAction;
  }

  /// Attaches the DOM element owned by [textField] to the text editing
  /// strategy.
  ///
  /// Does nothing while no text input connection is open, that is before
  /// [enable] or after [disable]. A field can stay focused in the semantics
  /// tree after the framework closes its connection, for example after
  /// `TextInput.hide`, and [SemanticTextField.update] calls this on every
  /// semantics update while the field has focus.
  void activate(SemanticTextField textField) {
    final InputConfiguration? inputConfig = this.inputConfig;
    final OnChangeCallback? onChange = this.onChange;
    final OnActionCallback? onAction = this.onAction;
    if (inputConfig == null || onChange == null || onAction == null) {
      return;
    }

    if (activeTextField == textField) {
      // The specified field is already active. Skip.
      return;
    } else if (activeTextField != null) {
      // Another text field is currently active. Detach it before switching.
      deactivate(activeTextField!);
    }

    _cancelPendingPress();
    activeTextField = textField;
    domElement = textField.editableElement;
    // Enable before syncing the style.
    // [DefaultTextEditingStrategy.updateElementStyle] only writes to the element
    // once editing is enabled, so syncing first drops the style silently.
    super.enable(inputConfig, onChange: onChange, onAction: onAction);
    _syncStyle();
  }

  /// Detaches the DOM element owned by [textField] from this text editing
  /// strategy.
  ///
  /// Typically at this point the element loses focus (blurs) and stops being
  /// used for editing. This only ends the element's part in editing. The text
  /// input connection, and the state it owns such as the editing state and the
  /// style, stays until [disable], so a replacement element for the same field
  /// is restored by [activate]. The framework does not resend that state while
  /// its connection is open, for example when the focused field's semantics
  /// node leaves the tree for one update and comes back with a new element.
  /// See https://github.com/flutter/flutter/issues/194636.
  void deactivate(SemanticTextField textField) {
    if (activeTextField == textField) {
      _detachElement();
    }
  }

  /// Ends the text input connection, detaching the active element if any and
  /// dropping the state the connection owns.
  @override
  void disable() {
    _cancelPendingPress();
    _detachElement();
    lastEditingState = null;
    _queuedStyle = null;
    inputConfig = null;
    onChange = null;
    onAction = null;
  }

  void _detachElement() {
    // We don't want to remove the DOM element because the caller is responsible
    // for that. However we still want to stop editing, cleanup the handlers.
    if (!isEnabled) {
      return;
    }

    isEnabled = false;
    style = null;
    geometry = null;

    for (var i = 0; i < subscriptions.length; i++) {
      subscriptions[i].cancel();
    }
    subscriptions.clear();
    removeCompositionEventHandlers(activeDomElement);

    // The focused field is linked to the autofill form by the `form`
    // attribute. On blur, detach it and leave a synthetic placeholder holding
    // its value, then keep the form dormant in the DOM so the autofill context
    // can still be submitted (credential save via
    // `TextInput.finishAutofillContext`) and the group stays complete when
    // another field is focused.
    if (_formIsActive && inputConfiguration.autofillGroup != null) {
      final EngineAutofillForm group = inputConfiguration.autofillGroup!;
      if (inputConfiguration.autofill != null) {
        group.demoteFocusedToSynthetic(activeDomElement, inputConfiguration.autofill!);
      }
      if (group.formElement != null) {
        group.goDormant();
      }
      _formIsActive = false;
    }

    EnginePlatformDispatcher.instance.viewManager.safeBlur(activeDomElement);
    domElement = null;
    activeTextField = null;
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
    addCompositionEventHandlers(activeDomElement);
    preventDefaultForMouseEvents();

    final DomElement host = activeTextField!.semanticsObject.owner.semanticsHost;
    subscriptions.add(DomSubscription(host, 'mousedown', createDomEventListener(_handleMouseDown)));
  }

  // A mouse down on static text can move browser focus to the Flutter view
  // while the framework keeps the field focused (e.g. TextFieldTapRegion).
  void _handleMouseDown(DomEvent event) {
    _cancelPendingPress();
    final target = event.target! as DomElement;
    final SemanticTextField field = activeTextField!;
    final DomElement host = field.semanticsObject.owner.semanticsHost;
    if ((event as DomMouseEvent).button != 0 ||
        !activeDomElement.matches(':focus') ||
        target.tagName != 'FLT-SEMANTICS' ||
        host.contains(target.closest('[tabindex], a[href]'))) {
      return;
    }

    // Full-page Flutter disables native selection. In an embedded view,
    // canceling mouse down would also prevent dragging to select text.
    if (domWindow.getComputedStyle(target).getPropertyValue('user-select') == 'none') {
      event.preventDefault();
      return;
    }

    final DomElement? view = activeDomElementView?.dom.rootElement;

    // Blur detaches the editor's subscriptions. Observe the end of this
    // press separately, including a release outside the original label.
    final DomEventListener listener = createDomEventListener((DomEvent end) {
      _cancelPendingPress();
      // Selection.isCollapsed can be true for a range in a shadow tree.
      if (end.type == 'mouseup' &&
          (end as DomMouseEvent).button == 0 &&
          end.target == target &&
          view?.matches(':focus') == true &&
          field.semanticsObject.hasFocus &&
          field.editableElement.isConnected == true &&
          domWindow.getSelection()?.type != 'Range') {
        activate(field);
        field.editableElement.focusWithoutScroll();
      }
    });
    // Check the target inside the host, before shadow DOM retargeting.
    // Let a release elsewhere bubble to the window for cleanup.
    host.addEventListener('mouseup', listener, true.toJS);
    domWindow.addEventListener('mouseup', listener);
    domWindow.addEventListener('blur', listener);
    const cancelEvents = <String>['mousedown', 'pointercancel', 'keydown'];
    for (final type in cancelEvents) {
      domWindow.addEventListener(type, listener, true.toJS);
    }
    _removePressListeners = () {
      host.removeEventListener('mouseup', listener, true.toJS);
      domWindow.removeEventListener('mouseup', listener);
      domWindow.removeEventListener('blur', listener);
      for (final type in cancelEvents) {
        domWindow.removeEventListener(type, listener, true.toJS);
      }
    };
  }

  void Function()? _removePressListeners;

  void _cancelPendingPress() {
    _removePressListeners?.call();
    _removePressListeners = null;
  }

  @override
  void initializeTextEditing(
    InputConfiguration inputConfig, {
    OnChangeCallback? onChange,
    OnActionCallback? onAction,
  }) {
    isEnabled = true;
    final EngineAutofillForm? autofillGroup = inputConfig.autofillGroup;
    inputConfiguration = autofillGroup == null
        ? inputConfig
        : inputConfig.copyWith(
            autofillGroup: autofillGroup.copyWith(associateFocusedElementByAttribute: true),
          );
    applyConfiguration(inputConfiguration);

    // Build the autofill form here, before [addEventHandlers] runs (it runs
    // later in the same [enable] call). [addEventHandlers] subscribes to the
    // `input` events of the synthetic group fields, so those fields must exist
    // by then or non-focused fields would never propagate autofilled values.
    //
    // Note [placeElement]/[placeForm] are never reached via the normal
    // placement path in semantics mode ([initializeElementPlacement] is a
    // no-op), so the form must be set up explicitly here.
    if (hasAutofillGroup) {
      placeForm();
    }
  }

  @override
  void placeElement() {
    // If this text editing element is a part of an autofill group.
    if (hasAutofillGroup) {
      placeForm();
    }
    activeDomElement.focusWithoutScroll();
  }

  @override
  void initializeElementPlacement() {
    // Element placement is done by [SemanticTextField].
  }

  @override
  void placeForm() {
    // Safari autofills grouped credential fields by heuristic without needing a
    // form. The attribute-linked form regresses that: a non-focused field's real
    // input is left outside the form and stops being filled
    // (flutter/flutter#180652). Skip the form on Safari and let its native
    // heuristic fill the whole group. `_formIsActive` stays false, so [disable]
    // skips the demote/dormant cleanup too.
    //
    // Other WebKit browsers (Chrome, Firefox on iOS) do not fill by heuristic
    // and need the form path, so they are not skipped here.
    if (ui_web.browser.isSafari) {
      return;
    }

    // The focused element is the real semantics-owned `<input>`. It must not be
    // moved into the form (that regressed a11y tab traversal, see
    // flutter/flutter#180652). Link it to the form via the `form` attribute
    // instead. See [EngineAutofillForm.wakeUp].
    inputConfiguration.autofillGroup!.wakeUp(activeDomElement, inputConfiguration.autofill!);
    _formIsActive = true;
  }

  @override
  void updateElementPlacement(EditableTextGeometry textGeometry) {
    // Element placement is done by [SemanticTextField].
  }

  EditableTextStyle? _queuedStyle;

  @override
  void updateElementStyle(EditableTextStyle textStyle) {
    _queuedStyle = textStyle;
    _syncStyle();
  }

  /// Apply style to the element, if both style and element are available.
  ///
  /// Because style is supplied by the "flutter/textinput" channel and the DOM
  /// element is supplied by the semantics tree, the existence of both at the
  /// same time is not guaranteed.
  void _syncStyle() {
    if (_queuedStyle == null || domElement == null) {
      return;
    }
    super.updateElementStyle(_queuedStyle!);
  }
}

/// Manages semantics objects that represent editable text fields.
///
/// This role is implemented via a content-editable HTML element. This role does
/// not proactively switch modes depending on the current
/// [EngineSemanticsOwner.gestureMode]. However, in Chrome on Android it ignores
/// browser gestures when in pointer mode. In Safari on iOS pointer events are
/// used to detect text box invocation. This is because Safari issues touch
/// events even when VoiceOver is enabled.
class SemanticTextField extends SemanticRole {
  SemanticTextField(SemanticsObject semanticsObject)
    : super.blank(EngineSemanticsRole.textField, semanticsObject) {
    _initializeEditableElement();
  }

  @override
  SemanticPointerEvents inferPointerEvents() => SemanticPointerEvents.all;

  /// The element used for editing, e.g. `<input>`, `<textarea>`, which is
  /// different from the host [element].
  late final DomHTMLElement editableElement;

  @override
  void updateValidationResult() {
    SemanticRole.updateAriaInvalid(editableElement, semanticsObject.validationResult);
  }

  @override
  bool focusAsRouteDefault() {
    editableElement.focusWithoutScroll();
    return true;
  }

  DomHTMLInputElement _createSingleLineField() {
    return createDomHTMLInputElement();
  }

  DomHTMLTextAreaElement _createMultiLineField() {
    final DomHTMLTextAreaElement textArea = createMultilineTextArea();

    if (semanticsObject.flags.isObscured) {
      // -webkit-text-security is not standard, but it's the best we can do.
      // Another option would be to create a single-line <input type="password">
      // but that may have layout quirks, since it cannot represent multi-line
      // text. Worst case with -webkit-text-security is the browser does not
      // support it and it does not obscure text. However, that's not a huge
      // problem because semantic DOM is already invisible.
      textArea.style.setProperty('-webkit-text-security', 'circle');
    }

    return textArea;
  }

  void _initializeEditableElement() {
    editableElement = semanticsObject.flags.isMultiline
        ? _createMultiLineField()
        : _createSingleLineField();
    _updateEnabledState();

    // On iOS, even though the semantic text field is transparent, the cursor
    // and text highlighting are still visible. The cursor and text selection
    // are made invisible by CSS in [StyleManager.attachGlobalStyles].
    // But there's one more case where iOS highlights text. That's when there's
    // and autocorrect suggestion. To disable that, we have to do the following:
    editableElement
      ..spellcheck = false
      ..setAttribute('autocorrect', 'off')
      ..setAttribute('autocomplete', 'off')
      ..setAttribute('data-semantics-role', 'text-field');

    editableElement.style
      ..position = 'absolute'
      // `top` and `left` are intentionally set to zero here.
      //
      // The text field would live inside a `<flt-semantics>` which should
      // already be positioned using semantics.rect.
      //
      // See also:
      //
      // * [SemanticsObject.recomputePositionAndSize], which sets the position
      //   and size of the parent `<flt-semantics>` element.
      ..top = '0'
      ..left = '0'
      ..width = '${semanticsObject.rect!.width}px'
      ..height = '${semanticsObject.rect!.height}px';

    // No framework style has arrived yet, so the element falls back to the
    // browser default, which is under the threshold. Seed the floor so a focus
    // landing before the first style cannot zoom the page.
    applyIosMinimumFontSize(editableElement, null);

    append(editableElement);

    editableElement.addEventListener(
      'focus',
      createDomEventListener((DomEvent event) {
        // IMPORTANT: because this event listener can be triggered by either or
        // both a "focus" and a "click" DOM events, this code must be idempotent.
        EnginePlatformDispatcher.instance.invokeOnSemanticsAction(
          viewId,
          semanticsObject.id,
          ui.SemanticsAction.focus,
          null,
        );
      }),
    );
    editableElement.addEventListener(
      'click',
      createDomEventListener((DomEvent event) {
        editableElement.focusWithoutScroll();
      }),
    );
    editableElement.addEventListener(
      'blur',
      createDomEventListener((DomEvent event) {
        if (semanticsObject.owner.phase != SemanticsUpdatePhase.idle && semanticsObject.hasFocus) {
          return;
        }
        SemanticsTextEditingStrategy._instance?.deactivate(this);
      }),
    );
  }

  @override
  void update() {
    super.update();

    _updateEnabledState();
    editableElement.style
      ..width = '${semanticsObject.rect!.width}px'
      ..height = '${semanticsObject.rect!.height}px';

    if (semanticsObject.hasFocus) {
      if (domDocument.activeElement != editableElement && semanticsObject.isEnabled) {
        semanticsObject.owner.addOneTimePostUpdateCallback(() {
          editableElement.focusWithoutScroll();
        });
      }
      SemanticsTextEditingStrategy._instance?.activate(this);
    }

    if (semanticsObject.hasLabel) {
      if (semanticsObject.isLabelDirty) {
        editableElement.setAttribute('aria-label', semanticsObject.label!);
      }
    } else {
      editableElement.removeAttribute('aria-label');
    }

    if (semanticsObject.isRequirable) {
      editableElement.setAttribute('aria-required', semanticsObject.isRequired);
    } else {
      editableElement.removeAttribute('aria-required');
    }

    // Apply hint as aria-description on the editable element so screen readers
    // announce it along with the input field. This enables form validation
    // errors to be announced when the error text is passed via the hint property.
    _updateHintDescription();

    _updateInputType();

    _updateValue();
  }

  /// Copies the framework's value into [editableElement] while this field is
  /// not being edited.
  ///
  /// Without this, a field that has never been focused, such as a disabled
  /// field, exposes an empty value to assistive technologies.
  ///
  /// While this field is the active editing element, the text editing strategy
  /// owns the element's value and selection, so they are left alone. Obscured
  /// fields are skipped because their semantics value is masked, and fields
  /// owned by an autofill group are skipped because the group manages their
  /// value.
  void _updateValue() {
    if (!semanticsObject.isValueDirty) {
      return;
    }
    if (SemanticsTextEditingStrategy._instance?.activeTextField == this) {
      return;
    }
    if (semanticsObject.flags.isObscured || _isAutofillOwned) {
      return;
    }
    final String value = semanticsObject.value ?? '';
    if (editableElement.isA<DomHTMLInputElement>()) {
      final input = editableElement as DomHTMLInputElement;
      if (input.value != value) {
        input.value = value;
      }
    } else if (editableElement.isA<DomHTMLTextAreaElement>()) {
      final textArea = editableElement as DomHTMLTextAreaElement;
      if (textArea.value != value) {
        textArea.value = value;
      }
    }
  }

  void _updateHintDescription() {
    final String? hint = semanticsObject.hint;
    if (hint != null && hint.trim().isNotEmpty) {
      editableElement.setAttribute('aria-description', hint);
    } else {
      editableElement.removeAttribute('aria-description');
    }
  }

  void _updateEnabledState() {
    (editableElement as DomElementWithDisabledProperty).disabled = !semanticsObject.isEnabled;
  }

  /// Whether an autofill group owns the autofill-related attributes of this
  /// field.
  ///
  /// When the field participates in an autofill group, [AutofillInfo.applyToDomElement]
  /// sets the element's `name` (and `id`/`autocomplete`) to the autofill hint.
  /// A plain semantic input never has a `name`, so a non-empty `name` is a
  /// reliable, order-independent signal that [_updateInputType] must not
  /// overwrite `autocomplete`, otherwise grouped autofill silently breaks on
  /// the next semantics update (flutter/flutter#180652).
  bool get _isAutofillOwned => editableElement.getAttribute('name')?.isNotEmpty ?? false;

  void _updateInputType() {
    if (semanticsObject.flags.isMultiline) {
      // text area can't be annotated with input type
      return;
    }
    final input = editableElement as DomHTMLInputElement;
    if (semanticsObject.flags.isObscured) {
      input.type = 'password';
    } else {
      // While this field is the active editor, [SemanticsTextEditingStrategy]
      // owns `inputmode` and `autocapitalize` via [applyConfiguration] (e.g.
      // `numeric`, `decimal`, or `none`, which `SemanticsInputType` does not
      // distinguish, and `TextCapitalization`). Do not strip or overwrite them
      // during a semantics update.
      final isActiveEditor = SemanticsTextEditingStrategy._instance?.activeTextField == this;
      if (!isActiveEditor) {
        input.removeAttribute('inputmode');
        input.removeAttribute('autocapitalize');
      }
      if (!_isAutofillOwned) {
        input.autocomplete = 'off';
      }
      input.type = 'text';

      switch (semanticsObject.inputType) {
        case ui.SemanticsInputType.search:
          input.type = 'search';
        case ui.SemanticsInputType.url:
          input.type = 'url';
        case ui.SemanticsInputType.phone:
          input.type = 'tel';
        case ui.SemanticsInputType.email:
          // For email inputs, prefer type="text" with inputmode="email" so that
          // browsers keep selection APIs enabled while still providing email
          // keyboards and hints. This avoids InvalidStateError and enables
          // proper selection/cursor operations.
          if (!isActiveEditor) {
            input.setAttribute('inputmode', 'email');
            input.setAttribute('autocapitalize', 'none');
          }
          if (!_isAutofillOwned) {
            input.autocomplete = 'email';
          }
        default:
      }
    }
  }

  @override
  void dispose() {
    super.dispose();
    SemanticsTextEditingStrategy._instance?.deactivate(this);
  }
}
