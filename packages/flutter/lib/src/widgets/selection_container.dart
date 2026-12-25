// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'package:flutter/material.dart';
///
/// @docImport 'selectable_region.dart';
library;

import 'package:flutter/rendering.dart';

import 'framework.dart';

/// A container that handles [SelectionEvent]s for the [Selectable]s in
/// the subtree.
///
/// This widget is useful when one wants to customize selection behaviors for
/// a group of [Selectable]s
///
/// The state of this container is a single selectable and will register
/// itself to the [registrar] if provided. Otherwise, it will register to the
/// [SelectionRegistrar] from the context. Consider using a [SelectionArea]
/// widget to provide a root registrar.
///
/// The containers handle the [SelectionEvent]s from the registered
/// [SelectionRegistrar] and delegate the events to the [delegate].
///
/// This widget uses [SelectionRegistrarScope] to host the [delegate] as the
/// [SelectionRegistrar] for the subtree to collect the [Selectable]s, and
/// [SelectionEvent]s received by this container are sent to the [delegate] using
/// the [SelectionHandler] API of the delegate.
///
/// {@tool dartpad}
/// This sample demonstrates how to create a [SelectionContainer] that only
/// allows selecting everything or nothing with no partial selection.
///
/// ** See code in examples/api/lib/widgets/selection_container/selection_container.0.dart **
/// {@end-tool}
///
/// See also:
///  * [SelectableRegion], which provides an overview of the selection system.
///  * [SelectionContainer.disabled], which disable selection for a
///    subtree.
class SelectionContainer extends StatefulWidget {
  /// Creates a selection container to collect the [Selectable]s in the subtree.
  ///
  /// If [registrar] is not provided, this selection container gets the
  /// [SelectionRegistrar] from the context instead.
  const SelectionContainer({
    super.key,
    this.registrar,
    required SelectionContainerDelegate this.delegate,
    required this.child,
  });

  /// Creates a selection container that disables selection for the
  /// subtree.
  ///
  /// {@tool dartpad}
  /// This sample demonstrates how to disable selection for a Text under a
  /// SelectionArea.
  ///
  /// ** See code in examples/api/lib/widgets/selection_container/selection_container_disabled.0.dart **
  /// {@end-tool}
  const SelectionContainer.disabled({super.key, required this.child})
    : registrar = null,
      delegate = null;

  /// The [SelectionRegistrar] this container is registered to.
  ///
  /// If null, this widget gets the [SelectionRegistrar] from the current
  /// context.
  final SelectionRegistrar? registrar;

  /// {@macro flutter.widgets.ProxyWidget.child}
  final Widget child;

  /// The delegate for [SelectionEvent]s sent to this selection container.
  ///
  /// The [Selectable]s in the subtree are added or removed from this delegate
  /// using [SelectionRegistrar] API.
  ///
  /// This delegate is responsible for updating the selections for the selectables
  /// under this widget.
  final SelectionContainerDelegate? delegate;

  /// Gets the immediate ancestor [SelectionRegistrar] of the [BuildContext].
  ///
  /// If this returns null, either there is no [SelectionContainer] above
  /// the [BuildContext] or the immediate [SelectionContainer] is not
  /// enabled.
  static SelectionRegistrar? maybeOf(BuildContext context) {
    final SelectionRegistrarScope? scope = context
        .dependOnInheritedWidgetOfExactType<SelectionRegistrarScope>();
    return scope?.registrar;
  }

  bool get _disabled => delegate == null;

  @override
  State<SelectionContainer> createState() => _SelectionContainerState();
}

class _SelectionContainerState extends State<SelectionContainer>
    with Selectable, SelectionRegistrant {
  final Set<VoidCallback> _listeners = <VoidCallback>{};

  static const SelectionGeometry _disabledGeometry = SelectionGeometry(
    status: SelectionStatus.none,
    hasContent: true,
  );

  @override
  void initState() {
    super.initState();
    if (!widget._disabled) {
      widget.delegate!._selectionContainerContext = context;
      if (widget.registrar != null) {
        registrar = widget.registrar;
      }
    }
  }

  @override
  void activate() {
    super.activate();
    // A GlobalKey can move pending work to an already visible entry.
    final SelectionContainerDelegate? delegate = widget.delegate;
    if (delegate != null) {
      SelectionOverlayEntry.cancel(delegate)?.call();
    }
  }

  @override
  void didUpdateWidget(SelectionContainer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.delegate != widget.delegate) {
      if (!oldWidget._disabled) {
        SelectionOverlayEntry.cancel(oldWidget.delegate!);
        oldWidget.delegate!._selectionContainerContext = null;
        _listeners.forEach(oldWidget.delegate!.removeListener);
      }
      if (!widget._disabled) {
        widget.delegate!._selectionContainerContext = context;
        _listeners.forEach(widget.delegate!.addListener);
      }
      if (oldWidget.delegate?.value != widget.delegate?.value) {
        // Avoid concurrent modification.
        for (final VoidCallback listener in _listeners.toList(growable: false)) {
          listener();
        }
      }
    }
    if (widget._disabled) {
      registrar = null;
    } else if (widget.registrar != null) {
      registrar = widget.registrar;
    }
    assert(!widget._disabled || registrar == null);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.registrar == null && !widget._disabled) {
      registrar = SelectionContainer.maybeOf(context);
    }
    assert(!widget._disabled || registrar == null);
  }

  @override
  void addListener(VoidCallback listener) {
    assert(!widget._disabled);
    widget.delegate!.addListener(listener);
    _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    widget.delegate?.removeListener(listener);
    _listeners.remove(listener);
  }

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    assert(!widget._disabled);
    widget.delegate!.pushHandleLayers(startHandle, endHandle);
  }

  @override
  SelectedContent? getSelectedContent() {
    assert(!widget._disabled);
    return widget.delegate!.getSelectedContent();
  }

  @override
  SelectedContentRange? getSelection() {
    assert(!widget._disabled);
    return widget.delegate!.getSelection();
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    assert(!widget._disabled);
    return widget.delegate!.dispatchSelectionEvent(event);
  }

  @override
  SelectionGeometry get value {
    if (widget._disabled) {
      return _disabledGeometry;
    }
    return widget.delegate!.value;
  }

  @override
  Matrix4 getTransformTo(RenderObject? ancestor) {
    assert(!widget._disabled);
    return context.findRenderObject()!.getTransformTo(ancestor);
  }

  @override
  int get contentLength => widget.delegate!.contentLength;

  @override
  Size get size => (context.findRenderObject()! as RenderBox).size;

  @override
  List<Rect> get boundingBoxes => <Rect>[(context.findRenderObject()! as RenderBox).paintBounds];

  @override
  void dispose() {
    if (!widget._disabled) {
      SelectionOverlayEntry.cancel(widget.delegate!);
      widget.delegate!._selectionContainerContext = null;
      _listeners.forEach(widget.delegate!.removeListener);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget._disabled) {
      return SelectionRegistrarScope._disabled(child: widget.child);
    }
    return SelectionRegistrarScope(registrar: widget.delegate!, child: widget.child);
  }
}

/// An inherited widget to host a [SelectionRegistrar] for the subtree.
///
/// Use [SelectionContainer.maybeOf] to get the SelectionRegistrar from
/// a context.
///
/// This widget is automatically created as part of [SelectionContainer] and
/// is generally not used directly, except for disabling selection for a part
/// of subtree. In that case, one can wrap the subtree with
/// [SelectionContainer.disabled].
class SelectionRegistrarScope extends InheritedWidget {
  /// Creates a selection registrar scope that host the [registrar].
  const SelectionRegistrarScope({
    super.key,
    required SelectionRegistrar this.registrar,
    required super.child,
  });

  /// Creates a selection registrar scope that disables selection for the
  /// subtree.
  const SelectionRegistrarScope._disabled({required super.child}) : registrar = null;

  /// The [SelectionRegistrar] hosted by this widget.
  final SelectionRegistrar? registrar;

  @override
  bool updateShouldNotify(SelectionRegistrarScope oldWidget) {
    return oldWidget.registrar != registrar;
  }
}

/// A delegate to handle [SelectionEvent]s for a [SelectionContainer].
///
/// This delegate needs to implement [SelectionRegistrar] to register
/// [Selectable]s in the [SelectionContainer] subtree.
abstract class SelectionContainerDelegate implements SelectionHandler, SelectionRegistrar {
  BuildContext? _selectionContainerContext;
  _SelectionOverlayEntryState? _waitingOn;

  /// Gets the paint transform from the [Selectable] child to
  /// [SelectionContainer] of this delegate.
  ///
  /// Returns a matrix that maps the [Selectable] paint coordinate system to the
  /// coordinate system of [SelectionContainer].
  ///
  /// Can only be called after [SelectionContainer] is laid out.
  Matrix4 getTransformFrom(Selectable child) {
    assert(
      _selectionContainerContext?.findRenderObject() != null,
      'getTransformFrom cannot be called before SelectionContainer is laid out.',
    );
    return child.getTransformTo(_selectionContainerContext!.findRenderObject()! as RenderBox);
  }

  /// Gets the paint transform from the [SelectionContainer] of this delegate to
  /// the `ancestor`.
  ///
  /// Returns a matrix that maps the [SelectionContainer] paint coordinate
  /// system to the coordinate system of `ancestor`.
  ///
  /// If `ancestor` is null, this method returns a matrix that maps from the
  /// local paint coordinate system to the coordinate system of the
  /// [PipelineOwner.rootNode].
  ///
  /// Can only be called after [SelectionContainer] is laid out.
  Matrix4 getTransformTo(RenderObject? ancestor) {
    assert(
      _selectionContainerContext?.findRenderObject() != null,
      'getTransformTo cannot be called before SelectionContainer is laid out.',
    );
    final box = _selectionContainerContext!.findRenderObject()! as RenderBox;
    return box.getTransformTo(ancestor);
  }

  /// Whether the [SelectionContainer] has undergone layout and has a size.
  ///
  /// See also:
  ///
  ///  * [RenderBox.hasSize], which is used internally by this method.
  bool get hasSize {
    assert(
      _selectionContainerContext?.findRenderObject() != null,
      'The _selectionContainerContext must have a renderObject, such as after the first build has completed.',
    );
    final box = _selectionContainerContext!.findRenderObject()! as RenderBox;
    return box.hasSize;
  }

  /// Gets the size of the [SelectionContainer] of this delegate.
  ///
  /// Can only be called after [SelectionContainer] is laid out.
  Size get containerSize {
    assert(hasSize, 'containerSize cannot be called before SelectionContainer is laid out.');
    final box = _selectionContainerContext!.findRenderObject()! as RenderBox;
    return box.size;
  }
}

/// Coordinates selection when an overlay skips layout of a retained entry.
///
/// A selection container inside the entry must wait for layout before sorting
/// its children. A container outside the entry must also exclude children that
/// still have geometry from a previous frame. Only the latter needs a proxy
/// registrar, so descendants keep their registrar when visibility changes.
class SelectionOverlayEntry extends StatefulWidget {
  /// Creates the selection boundary for one overlay entry.
  const SelectionOverlayEntry({super.key, required this.onstage, required this.child});

  /// Whether this entry participates in its immediate overlay's layout.
  final bool onstage;

  /// {@macro flutter.widgets.ProxyWidget.child}
  final Widget child;

  @override
  State<SelectionOverlayEntry> createState() => _SelectionOverlayEntryState();

  /// Defers a pending update until the entry participates in layout again.
  ///
  /// Look up the entry without subscribing each text widget to visibility
  /// changes. Only delegates with pending work need to be rescheduled.
  static bool defer(SelectionContainerDelegate delegate, VoidCallback schedule) {
    final _SelectionEntryScope? scope = delegate._selectionContainerContext
        ?.getInheritedWidgetOfExactType<_SelectionEntryScope>();
    if (scope == null || scope.onstage) {
      return false;
    }
    final _SelectionOverlayEntryState owner = scope.owner;
    (owner._pending ??= Map<SelectionContainerDelegate, VoidCallback>.identity())[delegate] =
        schedule;
    delegate._waitingOn = owner;
    return true;
  }

  /// Removes a pending update and returns the callback for reparenting.
  static VoidCallback? cancel(SelectionContainerDelegate delegate) {
    final _SelectionOverlayEntryState? owner = delegate._waitingOn;
    delegate._waitingOn = null;
    return owner?._pending?.remove(delegate);
  }
}

class _SelectionEntryScope extends InheritedWidget {
  const _SelectionEntryScope({required this.owner, required this.onstage, required super.child});

  final _SelectionOverlayEntryState owner;
  final bool onstage;

  @override
  bool updateShouldNotify(_SelectionEntryScope oldWidget) => onstage != oldWidget.onstage;
}

class _SelectionOverlayEntryState extends State<SelectionOverlayEntry>
    implements SelectionRegistrar {
  Map<SelectionContainerDelegate, VoidCallback>? _pending;

  // Keep the children registered here while detached from the outer region.
  // This also tracks changes to the children while the entry is covered.
  Set<Selectable>? _children;
  SelectionRegistrar? _parent;

  @override
  void add(Selectable child) {
    if ((_children ??= <Selectable>{}).add(child)) {
      _parent?.add(child);
    }
  }

  @override
  void remove(Selectable child) {
    if (_children?.remove(child) ?? false) {
      _parent?.remove(child);
    }
  }

  void _updateParent(SelectionRegistrar? parent) {
    if (parent != _parent) {
      if (_parent != null) {
        _children?.forEach(_parent!.remove);
      }
      _parent = parent;
      if (parent != null) {
        _children?.forEach(parent.add);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // A nested overlay can itself be in a covered entry.
    final bool onstage =
        widget.onstage &&
        (context.dependOnInheritedWidgetOfExactType<_SelectionEntryScope>()?.onstage ?? true);
    final SelectionRegistrar? ambient = SelectionContainer.maybeOf(context);
    _updateParent(onstage ? ambient : null);
    if (onstage && _pending != null) {
      // Schedule the usual post-frame updates, after the entry has a size.
      final Map<SelectionContainerDelegate, VoidCallback> pending = _pending!;
      _pending = null;
      pending.forEach((SelectionContainerDelegate delegate, VoidCallback schedule) {
        delegate._waitingOn = null;
        schedule();
      });
    }
    return _SelectionEntryScope(
      owner: this,
      onstage: onstage,
      child: ambient == null
          ? SelectionRegistrarScope._disabled(child: widget.child)
          : SelectionRegistrarScope(registrar: this, child: widget.child),
    );
  }
}
