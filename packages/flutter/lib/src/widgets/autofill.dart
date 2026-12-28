// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'editable_text.dart';
/// @docImport 'form.dart';
/// @docImport 'scrollable.dart';
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'framework.dart';
import 'routes.dart';

export 'package:flutter/services.dart' show AutofillHints;

/// Predefined autofill context clean up actions.
enum AutofillContextAction {
  /// Destroys the current autofill context after informing the platform to save
  /// the user input from it.
  ///
  /// Corresponds to calling [TextInput.finishAutofillContext] with
  /// `shouldSave == true`.
  commit,

  /// Destroys the current autofill context without saving the user input.
  ///
  /// Corresponds to calling [TextInput.finishAutofillContext] with
  /// `shouldSave == false`.
  cancel,
}

/// An [AutofillScope] widget that groups [AutofillClient]s together.
///
/// [AutofillClient]s that share the same closest [AutofillGroup] ancestor must
/// be built together, and they will be autofilled together.
///
/// {@macro flutter.services.AutofillScope}
///
/// The [AutofillGroup] widget only knows about [AutofillClient]s registered to
/// it using the [AutofillGroupState.register] API. Typically, [AutofillGroup]
/// will not pick up [AutofillClient]s that are not mounted, for example, an
/// [AutofillClient] within a [Scrollable] that has never been scrolled into the
/// viewport. To workaround this problem, ensure clients in the same
/// [AutofillGroup] are built together.
///
/// The topmost [AutofillGroup] widgets (the ones that are closest to the root
/// widget) can be used to clean up the current autofill context when the
/// current autofill context is no longer relevant.
///
/// {@macro flutter.services.TextInput.finishAutofillContext}
///
/// By default, [onDisposeAction] is set to [AutofillContextAction.commit], in
/// which case when any of the topmost [AutofillGroup]s is being disposed, the
/// platform will be informed to save the user input from the current autofill
/// context, then the current autofill context will be destroyed, to free
/// resources. You can, for example, wrap a route that contains a [Form] full of
/// autofillable input fields in an [AutofillGroup], so the user input of the
/// [Form] can be saved for future autofill by the platform.
///
/// ## Autofill on the web
///
/// On the web, the fields in an [AutofillGroup] are made available to the browser
/// as soon as the group is displayed, if at least one of them has autofill hints
/// (see [EditableText.autofillHints]). This allows the browser to fill in saved
/// credentials when the page loads, and password manager extensions to find the
/// fields, without the user having to focus a field.
///
/// Fields that the user cannot see, for example because they are scrolled out of
/// view or covered by another widget, are not presented as visible to password
/// managers.
///
/// {@tool dartpad}
/// An example form with autofillable fields grouped into different
/// [AutofillGroup]s.
///
/// ** See code in examples/api/lib/widgets/autofill/autofill_group.0.dart **
/// {@end-tool}
///
/// See also:
///
/// * [AutofillContextAction], an enum that contains predefined autofill context
///   clean up actions to be run when a topmost [AutofillGroup] is disposed.
class AutofillGroup extends StatefulWidget {
  /// Creates a scope for autofillable input fields.
  const AutofillGroup({
    super.key,
    required this.child,
    this.onDisposeAction = AutofillContextAction.commit,
  });

  /// Returns the [AutofillGroupState] of the closest [AutofillGroup] widget
  /// which encloses the given context, or null if one cannot be found.
  ///
  /// Calling this method will create a dependency on the closest
  /// [AutofillGroup] in the [context], if there is one.
  ///
  /// {@macro flutter.widgets.AutofillGroupState}
  ///
  /// See also:
  ///
  /// * [AutofillGroup.of], which is similar to this method, but asserts if an
  ///   [AutofillGroup] cannot be found.
  /// * [EditableTextState], where this method is used to retrieve the closest
  ///   [AutofillGroupState].
  static AutofillGroupState? maybeOf(BuildContext context) {
    final _AutofillScope? scope = context.dependOnInheritedWidgetOfExactType<_AutofillScope>();
    return scope?._scope;
  }

  /// Returns the [AutofillGroupState] of the closest [AutofillGroup] widget
  /// which encloses the given context.
  ///
  /// If no instance is found, this method will assert in debug mode and throw
  /// an exception in release mode.
  ///
  /// Calling this method will create a dependency on the closest
  /// [AutofillGroup] in the [context].
  ///
  /// {@macro flutter.widgets.AutofillGroupState}
  ///
  /// See also:
  ///
  /// * [AutofillGroup.maybeOf], which is similar to this method, but returns
  ///   null if an [AutofillGroup] cannot be found.
  /// * [EditableTextState], where this method is used to retrieve the closest
  ///   [AutofillGroupState].
  static AutofillGroupState of(BuildContext context) {
    final AutofillGroupState? groupState = maybeOf(context);
    assert(() {
      if (groupState == null) {
        throw FlutterError(
          'AutofillGroup.of() was called with a context that does not contain an '
          'AutofillGroup widget.\n'
          'No AutofillGroup widget ancestor could be found starting from the '
          'context that was passed to AutofillGroup.of(). This can happen '
          'because you are using a widget that looks for an AutofillGroup '
          'ancestor, but no such ancestor exists.\n'
          'The context used was:\n'
          '  $context',
        );
      }
      return true;
    }());
    return groupState!;
  }

  /// {@macro flutter.widgets.ProxyWidget.child}
  final Widget child;

  /// The [AutofillContextAction] to be run when this [AutofillGroup] is the
  /// topmost [AutofillGroup] and it's being disposed, in order to clean up the
  /// current autofill context.
  ///
  /// {@macro flutter.services.TextInput.finishAutofillContext}
  ///
  /// Defaults to [AutofillContextAction.commit], which prompts the platform to
  /// save the user input and destroy the current autofill context.
  final AutofillContextAction onDisposeAction;

  @override
  AutofillGroupState createState() => AutofillGroupState();
}

/// State associated with an [AutofillGroup] widget.
///
/// {@template flutter.widgets.AutofillGroupState}
/// An [AutofillGroupState] can be used to register an [AutofillClient] when it
/// enters this [AutofillGroup] (for example, when an [EditableText] is mounted or
/// reparented onto the [AutofillGroup]'s subtree), and unregister an
/// [AutofillClient] when it exits (for example, when an [EditableText] gets
/// unmounted or reparented out of the [AutofillGroup]'s subtree).
///
/// The [AutofillGroupState] class also provides an [AutofillGroupState.attach]
/// method that can be called by [TextInputClient]s that support autofill,
/// instead of [TextInput.attach], to create a [TextInputConnection] to interact
/// with the platform's text input system.
/// {@endtemplate}
///
/// Typically obtained using [AutofillGroup.of].
class AutofillGroupState extends State<AutofillGroup> with AutofillScopeMixin {
  final Map<String, AutofillClient> _clients = <String, AutofillClient>{};

  // Whether this AutofillGroup widget is the topmost AutofillGroup (i.e., it
  // has no AutofillGroup ancestor). Each topmost AutofillGroup runs its
  // `AutofillGroup.onDisposeAction` when it gets disposed.
  bool _isTopmostAutofillGroup = false;

  // The following fields are only used on the web, where the browser and password
  // managers need to know the fields of a form before one of them is focused. See
  // [TextInput.registerAutofillScope].
  late final String _scopeId = 'AutofillGroup-${identityHashCode(this)}';
  bool _isInCurrentRoute = true;
  bool _isScopeUpdateScheduled = false;
  bool _didClientsChange = false;
  final Map<String, ValueGetter<AutofillClientGeometry?>> _geometryGetters =
      <String, ValueGetter<AutofillClientGeometry?>>{};
  final Map<String, VoidCallback> _focusCallbacks = <String, VoidCallback>{};

  // What the platform currently knows about the clients that can change without
  // the client being registered again. Null if this scope is not registered.
  Map<String, _AutofillClientState>? _registeredClientStates;

  void _handleClientsChanged() {
    _didClientsChange = true;
    _scheduleScopeUpdate();
  }

  void _scheduleScopeUpdate() {
    if (!kIsWeb || _isScopeUpdateScheduled) {
      return;
    }
    _isScopeUpdateScheduled = true;
    // Wait until all clients in this group had a chance to register.
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _isScopeUpdateScheduled = false;
      if (mounted) {
        _updateScope();
      }
    }, debugLabel: 'AutofillGroup.updateScope');
  }

  void _updateScope() {
    // Without any hint, there is nothing that identifies the fields as something
    // to autofill before the user interacts with them. Text fields enable autofill
    // by default, so this is common.
    final bool hasHints = autofillClients.any(
      (AutofillClient client) =>
          client.textInputConfiguration.autofillConfiguration.autofillHints.isNotEmpty,
    );
    if (!hasHints || !_isInCurrentRoute) {
      TextInput.unregisterAutofillScope(_scopeId);
      _registeredClientStates = null;
      return;
    }

    final clientStates = <String, _AutofillClientState>{
      for (final AutofillClient client in autofillClients)
        client.autofillId: _AutofillClientState(
          client.textInputConfiguration,
          _geometryGetters[client.autofillId]?.call(),
        ),
    };
    if (_didClientsChange || !mapEquals(clientStates, _registeredClientStates)) {
      _didClientsChange = false;
      _registeredClientStates = clientStates;
      TextInput.registerAutofillScope(
        _scopeId,
        this,
        geometries: <String, AutofillClientGeometry>{
          for (final MapEntry<String, _AutofillClientState>(key: autofillId, value: state)
              in clientStates.entries)
            autofillId: ?state.geometry,
        },
        onFocusReceived: (String autofillId) => _focusCallbacks[autofillId]?.call(),
      );
    }

    // Any frame can move or cover the clients. This does not request a frame.
    _scheduleScopeUpdate();
  }

  @override
  AutofillClient? getAutofillClient(String autofillId) => _clients[autofillId];

  @override
  Iterable<AutofillClient> get autofillClients {
    return _clients.values.where(
      (AutofillClient client) => client.textInputConfiguration.autofillConfiguration.enabled,
    );
  }

  /// Adds the [AutofillClient] to this [AutofillGroup].
  ///
  /// Typically, this is called by [TextInputClient]s that support autofill (for
  /// example, [EditableTextState]) in [State.didChangeDependencies], when the
  /// input field should be registered to a new [AutofillGroup].
  ///
  /// See also:
  ///
  /// * [EditableTextState.didChangeDependencies], where this method is called
  ///   to update the current [AutofillScope] when needed.
  ///
  /// The `geometry` callback returns where the input field currently is, or null
  /// if the user cannot see it. It is called after every frame, and only on the
  /// web. If it is omitted, password managers that only fill visible fields do
  /// not fill the input field until it is focused.
  ///
  /// The `onFocusReceived` callback is called when the browser moved the focus to
  /// the input field, for example because a password manager has filled it. The
  /// input field should then request focus. It is only called on the web.
  void register(
    AutofillClient client, {
    ValueGetter<AutofillClientGeometry?>? geometry,
    VoidCallback? onFocusReceived,
  }) {
    _clients.putIfAbsent(client.autofillId, () => client);
    if (geometry != null) {
      _geometryGetters[client.autofillId] = geometry;
    }
    if (onFocusReceived != null) {
      _focusCallbacks[client.autofillId] = onFocusReceived;
    }
    _handleClientsChanged();
  }

  /// Removes an [AutofillClient] with the given `autofillId` from this
  /// [AutofillGroup].
  ///
  /// Typically, this should be called by a text field when it's being disposed,
  /// or before it's registered with a different [AutofillGroup].
  ///
  /// See also:
  ///
  /// * [EditableTextState.didChangeDependencies], where this method is called
  ///   to unregister from the previous [AutofillScope].
  /// * [EditableTextState.dispose], where this method is called to unregister
  ///   from the current [AutofillScope] when the widget is about to be removed
  ///   from the tree.
  void unregister(String autofillId) {
    assert(_clients.containsKey(autofillId));
    _clients.remove(autofillId);
    _geometryGetters.remove(autofillId);
    _focusCallbacks.remove(autofillId);
    _handleClientsChanged();
  }

  @protected
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isTopmostAutofillGroup = AutofillGroup.maybeOf(context) == null;
    if (kIsWeb) {
      // A password manager must not fill a form that is covered by another route.
      final bool isInCurrentRoute = ModalRoute.isCurrentOf(context) ?? true;
      if (isInCurrentRoute != _isInCurrentRoute) {
        _isInCurrentRoute = isInCurrentRoute;
        _scheduleScopeUpdate();
      }
    }
  }

  @protected
  @override
  Widget build(BuildContext context) {
    return _AutofillScope(autofillScopeState: this, child: widget.child);
  }

  @protected
  @override
  void dispose() {
    super.dispose();

    if (kIsWeb) {
      TextInput.unregisterAutofillScope(_scopeId);
    }

    if (!_isTopmostAutofillGroup) {
      return;
    }
    switch (widget.onDisposeAction) {
      case AutofillContextAction.cancel:
        TextInput.finishAutofillContext(shouldSave: false);
      case AutofillContextAction.commit:
        TextInput.finishAutofillContext();
    }
  }
}

class _AutofillScope extends InheritedWidget {
  const _AutofillScope({required super.child, AutofillGroupState? autofillScopeState})
    : _scope = autofillScopeState;

  final AutofillGroupState? _scope;

  AutofillGroup get client => _scope!.widget;

  @override
  bool updateShouldNotify(_AutofillScope old) => _scope != old._scope;
}

// The part of the state of an [AutofillClient] that is sent to the platform, and
// that may change in any frame.
@immutable
class _AutofillClientState {
  _AutofillClientState(TextInputConfiguration configuration, this.geometry)
    : text = configuration.autofillConfiguration.currentEditingValue.text,
      readOnly = configuration.readOnly,
      obscureText = configuration.obscureText;

  final String text;
  final bool readOnly;
  final bool obscureText;
  final AutofillClientGeometry? geometry;

  @override
  bool operator ==(Object other) {
    return other is _AutofillClientState &&
        other.text == text &&
        other.readOnly == readOnly &&
        other.obscureText == obscureText &&
        other.geometry == geometry;
  }

  @override
  int get hashCode => Object.hash(text, readOnly, obscureText, geometry);
}
