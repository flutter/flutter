// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'basic.dart';
/// @docImport 'text.dart';
library;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'framework.dart';
import 'indexed_stack.dart';

/// A plugin for the text of a part of an app.
///
/// A plugin is told about each text that it is given, reads its plain text,
/// and returns the attributes that it wants applied to ranges of it. The
/// text widget applies them when it is built, so they are part of the text
/// before it is laid out.
///
/// A plugin is installed for a part of an app with a [TextPluginScope], or
/// given to one text with [RichText.textPlugins].
///
/// A plugin that only applies attributes overrides [buildAttributes] and
/// nothing else. A plugin that keeps state for each text, such as a search
/// that counts its matches, also overrides the lifecycle callbacks:
///
///  1. [didAddText], when the text is built for the first time with this
///     plugin.
///  2. [buildAttributes], right after, and again after [didUpdateText], after
///     [TextDelegate.markNeedsAttributes], and each time the text widget is
///     built again.
///  3. [didUpdateText], when the plain text changed.
///  4. [didRemoveText], when the text is gone or no longer has this plugin.
///
/// The callbacks run while widgets are built. A plugin must not call
/// [State.setState] or notify listeners in them. A plugin that has to tell a
/// widget about a change does so after the frame
/// ([SchedulerBinding.addPostFrameCallback]).
///
/// A plugin is not a widget. It is an object that an app creates and keeps,
/// as it does a controller.
abstract class TextPlugin {
  /// Abstract const constructor. This constructor enables subclasses to
  /// provide const constructors so that they can be used in const expressions.
  const TextPlugin();

  /// A text was added.
  ///
  /// The plugin can read [TextDelegate.text], and can keep the delegate until
  /// [didRemoveText] is called for it. [buildAttributes] is called right
  /// after this.
  void didAddText(TextDelegate delegate) {}

  /// The plain text of a text changed.
  ///
  /// This is not called when only the styles of the text changed.
  /// [buildAttributes] is called right after this.
  void didUpdateText(TextDelegate delegate) {}

  /// A text is gone, or this plugin is no longer given the text.
  void didRemoveText(TextDelegate delegate) {}

  /// The attributes that this plugin wants applied to the text of [delegate].
  ///
  /// The ranges are offsets in [TextDelegate.text]. Where the attributes of
  /// two plugins overlap, the plugin that is later in the list of the text
  /// wins for a style property that both set.
  ///
  /// This must not change the state of the plugin, and it must not call
  /// [TextDelegate.markNeedsAttributes].
  List<TextAttribute> buildAttributes(TextDelegate delegate) => const <TextAttribute>[];

  /// Sorts [delegates] in place into document order: the order in which their
  /// texts are in the render tree.
  ///
  /// A text comes before another if, under their lowest common ancestor, the
  /// branch that holds it is visited first by
  /// [RenderObject.visitChildrenInReadingOrder]. That is the order of the
  /// children, except where a parent shows its children in another order: a
  /// reversed list, a column that lays out upwards, and the kept-alive items
  /// of a lazy list. The positions of the texts on screen are not used.
  ///
  /// A plugin that goes through its texts in order, such as a search that
  /// moves to the next match, sorts them with this. The framework does not
  /// keep the delegates of a plugin in any order.
  ///
  /// Call this from an event handler or after a frame, and not from
  /// [didAddText]: a text is put into the render tree after it was added to
  /// its plugins, and the order is known once the frame has been laid out. A
  /// delegate whose text is not in the render tree is put last.
  ///
  /// This walks the render tree once, and only the branches that hold one of
  /// the [delegates].
  static void sortInDocumentOrder(List<TextDelegate> delegates) {
    if (delegates.length < 2) {
      return;
    }
    // Marks every ancestor of a text, up to its root.
    final delegatesOf = <RenderObject, List<TextDelegate>>{};
    final marked = <RenderObject>{};
    final roots = <RenderObject>[];
    final notInTree = <TextDelegate>[];
    for (final delegate in delegates) {
      final RenderObject? renderObject = delegate._isCurrent ? delegate._host._renderObject : null;
      if (renderObject == null) {
        notInTree.add(delegate);
        continue;
      }
      (delegatesOf[renderObject] ??= <TextDelegate>[]).add(delegate);
      RenderObject? node = renderObject;
      while (node != null && marked.add(node)) {
        if (node.parent == null) {
          roots.add(node);
        }
        node = node.parent;
      }
    }

    // Walks the marked branches from each root, in reading order.
    final sorted = <TextDelegate>[];
    void visit(RenderObject node) {
      sorted.addAll(delegatesOf[node] ?? const <TextDelegate>[]);
      node.visitChildrenInReadingOrder((RenderObject child) {
        if (marked.contains(child)) {
          visit(child);
        }
      });
    }

    roots.forEach(visit);
    sorted.addAll(notInTree);
    assert(sorted.length == delegates.length);
    delegates.setAll(0, sorted);
  }
}

/// One text, towards one [TextPlugin].
///
/// A plugin gets a delegate in [TextPlugin.didAddText]. Each pair of a text
/// and a plugin has its own delegate, and it is good until
/// [TextPlugin.didRemoveText].
///
/// A delegate does not expose the layout of the text, its widget or its
/// render object.
///
/// Only the framework creates a delegate, and this class cannot be extended
/// or implemented. A test of a plugin uses a real text, for example a
/// [RichText] that has the plugin.
final class TextDelegate {
  TextDelegate._(this._host, this._plugin);

  final TextDelegateHost _host;

  // The plugin that this delegate belongs to.
  final TextPlugin _plugin;

  // Whether the text still has the plugin of this delegate.
  bool get _isCurrent => identical(_host._delegates[_plugin], this);

  /// The plain text of the text, as the app wrote it.
  ///
  /// This is `toPlainText(includeSemanticsLabels: false)` of the [InlineSpan]
  /// of the text, without the attributes of any plugin. An inline object that
  /// is not text, such as a widget in the line, is one object replacement
  /// character (U+FFFC).
  String get text => _host._plainText;

  /// Asks the framework to call [TextPlugin.buildAttributes] for this text
  /// again.
  ///
  /// A plugin calls this when its own state changed, such as a search query.
  /// It is not for a change of the text: the framework calls
  /// [TextPlugin.didUpdateText] then, and asks for the attributes by itself.
  ///
  /// The text widget is built again in the next frame, as after a
  /// [State.setState]. Only this text is built again.
  ///
  /// A plugin does not have to call this from [TextPlugin.didAddText] or
  /// [TextPlugin.didUpdateText]. The attributes are asked for right after
  /// those. After [TextPlugin.didRemoveText] this has no effect.
  ///
  /// This must not be called from [TextPlugin.buildAttributes], which must
  /// not change state.
  void markNeedsAttributes() {
    assert(() {
      if (_debugBuildingAttributes) {
        throw FlutterError.fromParts(<DiagnosticsNode>[
          ErrorSummary(
            'TextDelegate.markNeedsAttributes() was called during '
            'TextPlugin.buildAttributes().',
          ),
          ErrorDescription(
            'buildAttributes() must not change state. A plugin that asks for its '
            'attributes again while they are being built would be asked again in '
            'every frame.',
          ),
          ErrorHint(
            'Call markNeedsAttributes() where the state of the plugin changes, for '
            'example in the setter of a search query.',
          ),
        ]);
      }
      return true;
    }());
    if (_isCurrent) {
      _host._markNeedsAttributes();
    }
  }

  /// Scrolls the enclosing viewports so that [range] of [text] is visible.
  ///
  /// The rectangle of the range is computed from the layout of the text, and
  /// every enclosing viewport is asked to reveal it
  /// ([RenderObject.showOnScreen]), as for a text field that gets the focus.
  /// A range that wraps is revealed as the union of its boxes. So a range in
  /// a text that is longer than the screen is revealed, and not the start of
  /// the text.
  ///
  /// The plugin does not get the rectangle. A plugin has no access to the
  /// layout of a text.
  ///
  /// Call this from an event handler, such as the handler of a "next match"
  /// button, and not from [TextPlugin.didAddText], [TextPlugin.didUpdateText]
  /// or [TextPlugin.buildAttributes]: the text has to have a layout. For a
  /// text that is not in the tree any more or has no layout yet, this does
  /// nothing.
  void ensureVisible(
    TextRange range, {
    Duration duration = Duration.zero,
    Curve curve = Curves.ease,
  }) {
    if (_isCurrent) {
      _host._ensureVisible(range, duration, curve);
    }
  }
}

// Whether a plugin is building its attributes right now, for any text.
// [TextDelegate.markNeedsAttributes] must not be called then.
bool _debugBuildingAttributes = false;

/// Keeps the [TextDelegate]s of one text, and applies the attributes of its
/// [TextPlugin]s to its span.
///
/// The element of a [RichText] has one. A text widget outside of the
/// framework that builds an [InlineSpan] can support text plugins with one
/// too:
///
///  * It creates the host once, with its [BuildContext] and a function that
///    returns its render object.
///  * Where it builds its span, it passes the span and its plugins to
///    [attribute], and lays out the span that is returned.
///  * It calls [removeAll] when it is deactivated ([State.deactivate]).
///
/// The context is built again when a plugin calls
/// [TextDelegate.markNeedsAttributes].
class TextDelegateHost {
  /// Creates a host for the text that the widget of [context] builds.
  ///
  /// [renderObject] returns the render object that lays out the text, or
  /// null if there is none yet. [TextPlugin.sortInDocumentOrder] uses it to
  /// find the place of the text in the document, and
  /// [TextDelegate.ensureVisible] uses it to scroll to a range of the text.
  /// A text without it is put last, and is not scrolled to.
  ///
  /// [getBoxesForSelection] returns the boxes of a range of the text, in the
  /// coordinates of that render object. [TextDelegate.ensureVisible] reveals
  /// their union. It can be left out for a [RenderParagraph] and for a
  /// [RenderEditable], which are asked for their boxes.
  TextDelegateHost(
    BuildContext context, {
    RenderObject? Function()? renderObject,
    List<TextBox> Function(TextSelection selection)? getBoxesForSelection,
  }) : _element = context as Element,
       // ignore: prefer_initializing_formals
       _renderObjectGetter = renderObject,
       // ignore: prefer_initializing_formals
       _getBoxesForSelection = getBoxesForSelection;

  final Element _element;
  final RenderObject? Function()? _renderObjectGetter;
  final List<TextBox> Function(TextSelection selection)? _getBoxesForSelection;

  // The render object of the text, if the text has plugins and is in the
  // render tree.
  RenderObject? get _renderObject {
    if (_delegates.isEmpty) {
      return null;
    }
    final RenderObject? renderObject = _renderObjectGetter?.call();
    return renderObject != null && renderObject.attached ? renderObject : null;
  }

  // The delegates, in the order of their plugins.
  Map<TextPlugin, TextDelegate> _delegates = <TextPlugin, TextDelegate>{};

  // The span that the plugins were told about last.
  InlineSpan? _span;
  String? _cachedPlainText;

  String get _plainText =>
      _cachedPlainText ??= _span?.toPlainText(includeSemanticsLabels: false) ?? '';

  // The last result of [attribute].
  InlineSpan? _attributedFrom;
  List<TextAttribute>? _attributes;
  InlineSpan? _attributed;

  // Whether the lifecycle callbacks are running. The attributes are asked
  // for right after, so a request for them is not needed.
  bool _isUpdatingDelegates = false;

  bool _rebuildScheduled = false;

  /// Returns [span] with the attributes of [plugins].
  ///
  /// Tells the plugins about the text first: a plugin that is new for this
  /// text gets [TextPlugin.didAddText], one that is gone gets
  /// [TextPlugin.didRemoveText], and the others get
  /// [TextPlugin.didUpdateText] if the plain text changed. Then each plugin
  /// is asked for its attributes, in the order of the list.
  ///
  /// Call this while the text widget is built. [span] is not changed. If no
  /// plugin has an attribute for the text, [span] itself is returned. If
  /// neither the span nor the attributes changed since the last call, the
  /// instance that was returned then is returned again, so that a render
  /// object that compares its text has nothing to do.
  InlineSpan attribute(InlineSpan span, List<TextPlugin>? plugins) {
    if (plugins == null || plugins.isEmpty) {
      removeAll();
      return span;
    }
    _isUpdatingDelegates = true;
    try {
      _updateDelegates(span, plugins);
    } finally {
      _isUpdatingDelegates = false;
    }
    final List<TextAttribute> attributes;
    assert(() {
      _debugBuildingAttributes = true;
      return true;
    }());
    try {
      attributes = <TextAttribute>[
        for (final TextDelegate delegate in _delegates.values)
          ...delegate._plugin.buildAttributes(delegate),
      ];
    } finally {
      assert(() {
        _debugBuildingAttributes = false;
        return true;
      }());
    }
    final InlineSpan? from = _attributedFrom;
    if (from != null &&
        (identical(from, span) || from == span) &&
        listEquals(_attributes, attributes)) {
      return _attributed!;
    }
    _attributedFrom = span;
    _attributes = attributes;
    return _attributed = TextAttribute.applyAll(span, attributes);
  }

  void _updateDelegates(InlineSpan span, List<TextPlugin> plugins) {
    final InlineSpan? oldSpan = _span;
    var textChanged = false;
    if (!identical(oldSpan, span)) {
      _span = span;
      if (oldSpan == null) {
        _cachedPlainText = null;
      } else if (oldSpan.compareTo(span) == RenderComparison.layout) {
        // Only a layout change can change the plain text. A text that is
        // built again with an equal span is the common case, and its plain
        // text is not computed.
        final String oldText =
            _cachedPlainText ?? oldSpan.toPlainText(includeSemanticsLabels: false);
        _cachedPlainText = null;
        textChanged = oldText != _plainText;
      }
    }

    final Map<TextPlugin, TextDelegate> oldDelegates = _delegates;
    final newDelegates = <TextPlugin, TextDelegate>{};
    final added = <TextDelegate>{};
    for (final plugin in plugins) {
      if (newDelegates.containsKey(plugin)) {
        // The same plugin twice in the list is used once.
        continue;
      }
      final TextDelegate? existing = oldDelegates[plugin];
      if (existing != null) {
        newDelegates[plugin] = existing;
      } else {
        final delegate = TextDelegate._(this, plugin);
        newDelegates[plugin] = delegate;
        added.add(delegate);
      }
    }
    _delegates = newDelegates;
    for (final MapEntry<TextPlugin, TextDelegate> entry in oldDelegates.entries) {
      if (!newDelegates.containsKey(entry.key)) {
        entry.key.didRemoveText(entry.value);
      }
    }
    for (final TextDelegate delegate in newDelegates.values.toList(growable: false)) {
      if (added.contains(delegate)) {
        delegate._plugin.didAddText(delegate);
      } else if (textChanged) {
        delegate._plugin.didUpdateText(delegate);
      }
    }
  }

  /// Tells every plugin that the text is gone.
  ///
  /// Call this when the text widget is deactivated. A text that is built
  /// again after that is added to its plugins again.
  void removeAll() {
    _attributedFrom = null;
    _attributes = null;
    _attributed = null;
    if (_delegates.isEmpty) {
      return;
    }
    final List<TextDelegate> delegates = _delegates.values.toList(growable: false);
    _delegates = <TextPlugin, TextDelegate>{};
    for (final delegate in delegates) {
      delegate._plugin.didRemoveText(delegate);
    }
  }

  void _markNeedsAttributes() {
    if (_isUpdatingDelegates || !_element.mounted) {
      return;
    }
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      _element.markNeedsBuild();
      return;
    }
    // A frame is being produced, and a widget cannot be marked for build
    // while widgets are built. The text is built again in the next frame.
    if (_rebuildScheduled) {
      return;
    }
    _rebuildScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((Duration timeStamp) {
      _rebuildScheduled = false;
      if (_delegates.isNotEmpty && _element.mounted) {
        _element.markNeedsBuild();
      }
    }, debugLabel: 'TextDelegate.markNeedsAttributes');
  }

  void _ensureVisible(TextRange range, Duration duration, Curve curve) {
    final RenderObject? renderObject = _renderObject;
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return;
    }
    final selection = TextSelection(baseOffset: range.start, extentOffset: range.end);
    final List<TextBox> boxes =
        _getBoxesForSelection?.call(selection) ??
        switch (renderObject) {
          final RenderParagraph paragraph => paragraph.getBoxesForSelection(selection),
          final RenderEditable editable => editable.getBoxesForSelection(selection),
          _ => const <TextBox>[],
        };
    Rect? rect;
    for (final box in boxes) {
      rect = rect?.expandToInclude(box.toRect()) ?? box.toRect();
    }
    renderObject.showOnScreen(rect: rect, duration: duration, curve: curve);
  }
}

/// Installs [TextPlugin]s for the text in a part of the widget tree.
///
/// Every [Text] and [RichText] below a scope is given the plugins of the
/// scope. A plugin is told about each of these texts
/// ([TextPlugin.didAddText]), reads its plain text, and returns the
/// attributes that it wants applied to ranges of it
/// ([TextPlugin.buildAttributes]).
///
/// {@tool dartpad}
/// This example installs a plugin that underlines every occurrence of a word
/// in the [Text] widgets below the scope. The widgets themselves are ordinary
/// [Text] widgets.
///
/// ** See code in examples/api/lib/widgets/text_plugin/text_plugin_scope.0.dart **
/// {@end-tool}
///
/// ## Nested scopes
///
/// A scope adds its [plugins] to those of the enclosing scopes. The plugins
/// of a text are ordered as they are installed: those of the outermost scope
/// first, and within a scope in the order of its list. Where two plugins
/// attribute the same range of a text, the later one wins for a style
/// property that both set.
///
/// A text has at most one plugin of a type ([Object.runtimeType]). A plugin of
/// an inner scope replaces a plugin of the same type from an outer scope, for
/// the texts below the inner scope. It is ordered where the inner scope
/// installs it.
///
/// [TextPluginScope.exclude] removes the plugins of some types for a part of
/// the tree, and [TextPluginScope.none] removes all of them. Use
/// [TextPluginScope.none] around text that a plugin should not see or change,
/// such as a toolbar, or the search field of a plugin that searches.
///
/// ## Text that is not visible
///
/// A text that is mounted but marked as not visible is not given to any
/// plugin. A text is not visible when [Visibility.of] is false for it: below
/// a hidden [Visibility], in a child of an [IndexedStack] that is not shown,
/// and in a route that is covered by an opaque route. A plugin gets
/// [TextPlugin.didRemoveText] when the text is hidden and
/// [TextPlugin.didAddText] when it is shown again.
///
/// ## Who owns a plugin
///
/// A scope does not create or dispose its plugins. A plugin that has state is
/// created once, for example in a [State], and not in a `build` method: a new
/// plugin instance removes every text from the old instance and adds it to
/// the new one.
///
/// See also:
///
///  * [TextPlugin], the interface of a plugin.
///  * [TextDelegate], which stands for one text towards one plugin.
///  * [RichText.textPlugins], which gives one text its plugins directly.
class TextPluginScope extends StatelessWidget {
  /// Creates a scope that adds [plugins] to the plugins of the enclosing
  /// scopes, for the text in [child].
  const TextPluginScope({super.key, required List<TextPlugin> this.plugins, required this.child})
    : types = null,
      _removesAll = false;

  /// Creates a scope that removes the plugins of the given [types] from the
  /// plugins of the enclosing scopes, for the text in [child].
  ///
  /// A plugin is removed if its [Object.runtimeType] is equal to one of the
  /// [types]. A plugin whose type is a subclass of one of them is not
  /// removed.
  const TextPluginScope.exclude({super.key, required Set<Type> this.types, required this.child})
    : plugins = null,
      _removesAll = false;

  /// Creates a scope that removes every plugin of the enclosing scopes, for
  /// the text in [child].
  const TextPluginScope.none({super.key, required this.child})
    : plugins = null,
      types = null,
      _removesAll = true;

  /// The plugins that this scope adds, in the order in which their attributes
  /// are applied.
  ///
  /// Null for a scope that was created with [TextPluginScope.exclude] or
  /// [TextPluginScope.none].
  final List<TextPlugin>? plugins;

  /// The types of the plugins that this scope removes.
  ///
  /// Null unless this scope was created with [TextPluginScope.exclude].
  final Set<Type>? types;

  final bool _removesAll;

  /// The widget below this widget in the tree.
  ///
  /// {@macro flutter.widgets.ProxyWidget.child}
  final Widget child;

  /// The plugins that a text at [context] is given, in the order in which
  /// their attributes are applied, or null if there are none.
  ///
  /// The [context] is rebuilt when the plugins change.
  ///
  /// Also returns null if [context] is not visible ([Visibility.of]): a text
  /// that is mounted but hidden is not given to plugins. That is the case
  /// below a hidden [Visibility], in a child of an [IndexedStack] that is not
  /// shown, and in a route that is covered by an opaque route.
  static List<TextPlugin>? maybeOf(BuildContext context) {
    final _TextPluginScopeMarker? marker = context
        .dependOnInheritedWidgetOfExactType<_TextPluginScopeMarker>();
    if (marker == null || marker.plugins.isEmpty) {
      return null;
    }
    // Asked only when there are plugins, so a text outside of any scope does
    // not depend on the visibility of its ancestors.
    if (!Visibility.of(context)) {
      return null;
    }
    return marker.plugins;
  }

  @override
  Widget build(BuildContext context) {
    if (_removesAll) {
      return _TextPluginScopeMarker(plugins: const <TextPlugin>[], child: child);
    }
    final _TextPluginScopeMarker? ancestor = context
        .dependOnInheritedWidgetOfExactType<_TextPluginScopeMarker>();
    // A map keeps the order in which its keys were added, which is the order
    // in which the plugins are applied.
    final byType = <Type, TextPlugin>{};
    if (ancestor != null) {
      for (final TextPlugin plugin in ancestor.plugins) {
        if (!(types?.contains(plugin.runtimeType) ?? false)) {
          byType[plugin.runtimeType] = plugin;
        }
      }
    }
    for (final TextPlugin plugin in plugins ?? const <TextPlugin>[]) {
      // Removed first, so that a plugin that replaces one of the same type
      // from an outer scope is ordered where this scope installs it.
      byType.remove(plugin.runtimeType);
      byType[plugin.runtimeType] = plugin;
    }
    return _TextPluginScopeMarker(
      plugins: List<TextPlugin>.unmodifiable(byType.values),
      child: child,
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(IterableProperty<TextPlugin>('plugins', plugins, defaultValue: null));
    properties.add(IterableProperty<Type>('types', types, defaultValue: null));
    properties.add(FlagProperty('removesAll', value: _removesAll, ifTrue: 'removes all plugins'));
  }
}

// Carries the plugins of the enclosing scopes, in the order in which they are
// applied, with at most one plugin of a type.
class _TextPluginScopeMarker extends InheritedWidget {
  const _TextPluginScopeMarker({required this.plugins, required super.child});

  final List<TextPlugin> plugins;

  @override
  bool updateShouldNotify(_TextPluginScopeMarker oldWidget) {
    return !listEquals(plugins, oldWidget.plugins);
  }
}
