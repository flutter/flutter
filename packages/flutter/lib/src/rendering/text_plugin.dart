// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'editable.dart';
/// @docImport 'paragraph.dart';
library;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'box.dart';
import 'object.dart';

/// An object that reads the text of text render objects and applies attributes
/// to ranges of it.
///
/// A text render object that uses [TextDelegateHostMixin], such as
/// [RenderParagraph], can be given a list of plugins. It tells each plugin
/// about its text, asks each plugin for [TextAttribute]s, and lays out its
/// text with those attributes applied.
///
/// A plugin does not paint and does not see the layout of the text. It says
/// which ranges of the text get which style, in [buildAttributes].
///
/// The lifecycle of a plugin for one text:
///
///  1. [didAddText], when the text appears.
///  2. [buildAttributes], right after [didAddText] and [didUpdateText], and
///     whenever the plugin asked for it with
///     [TextDelegate.markNeedsAttributes].
///  3. [didUpdateText], when the plain text changed.
///  4. [didRemoveText], when the text is gone or the plugin was removed.
///
/// [didAddText] and [didUpdateText] run before the text is laid out, so that
/// the attributes are part of what is laid out.
///
/// See also:
///
///  * [TextDelegate], which stands for one text towards one plugin.
///  * [TextDelegateHostMixin], which a render object uses to take plugins.
abstract class TextPlugin {
  /// Abstract const constructor. This constructor enables subclasses to provide
  /// const constructors so that they can be used in const expressions.
  const TextPlugin();

  /// Called when a text appears that this plugin is given.
  ///
  /// This runs before the text is laid out. [buildAttributes] is called for
  /// [delegate] right after it.
  ///
  /// A plugin must not notify listeners synchronously from this callback,
  /// because it can run while widgets are being built. A plugin that has
  /// listeners notifies them after the frame, for example in a callback of
  /// [SchedulerBinding.addPostFrameCallback].
  void didAddText(TextDelegate delegate) {}

  /// Called when the plain text of a text changed.
  ///
  /// This is not called when only the styles of the text changed.
  ///
  /// Like [didAddText], this runs before the text is laid out, and
  /// [buildAttributes] is called for [delegate] right after it.
  void didUpdateText(TextDelegate delegate) {}

  /// Called when a text is gone, or when this plugin is no longer given the
  /// text.
  ///
  /// [delegate] is disposed right after this call.
  void didRemoveText(TextDelegate delegate) {}

  /// Returns the attributes that this plugin wants applied to the text of
  /// [delegate].
  ///
  /// Each [TextAttribute.range] is in [TextDelegate.text], whatever other
  /// plugins do to the same text.
  ///
  /// This has to return equal attributes for equal state, and it must not
  /// change state. The result is compared with the result of the last call,
  /// and the text is left alone if they are equal.
  ///
  /// It must not call [TextDelegate.markNeedsAttributes], for any text. That
  /// fails an assertion in debug mode: the plugin would be asked again in
  /// every frame.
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
  /// The order is known once the frame has been laid out. It is not known in
  /// [didAddText], which can run before the text is in the render tree. A
  /// delegate that [didRemoveText] was called for must not be in the list.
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
    for (final delegate in delegates) {
      final RenderObject host = delegate._host;
      (delegatesOf[host] ??= <TextDelegate>[]).add(delegate);
      RenderObject? node = host;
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
    assert(sorted.length == delegates.length);
    delegates.setAll(0, sorted);
  }
}

/// One text, as one [TextPlugin] sees it.
///
/// Each pair of a text and a plugin has its own delegate. Through it the
/// plugin reads the plain text ([text]) and asks for its attributes to
/// be built again ([markNeedsAttributes]).
///
/// A delegate does not expose the layout of the text or its render object.
///
/// A delegate is not a [Listenable]. A plugin learns that the [text] changed
/// from [TextPlugin.didUpdateText].
///
/// A delegate is good from [TextPlugin.didAddText] to
/// [TextPlugin.didRemoveText].
class TextDelegate {
  TextDelegate._(this._host, this._plugin);

  final TextDelegateHostMixin _host;

  // The plugin that this delegate belongs to.
  final TextPlugin _plugin;

  /// The plain text of the text, as the app wrote it.
  ///
  /// This is `toPlainText(includeSemanticsLabels: false)` of the [InlineSpan]
  /// of the text, without the attributes of any plugin. An
  /// inline object that is not text, such as a widget in the line, is one
  /// `U+FFFC` character ([PlaceholderSpan.placeholderCodeUnit]). A
  /// [TextSpan.semanticsLabel] is not used.
  ///
  /// Offsets into this string are UTF-16 offsets, and they are the offsets
  /// that a [TextAttribute.range] is in.
  String get text => _host._plainText;

  /// Asks for [TextPlugin.buildAttributes] to be called for this text again.
  ///
  /// A plugin calls this when its attributes for this text may have changed,
  /// for example when a search query changed. Only this text is asked. If the
  /// new attributes are equal to the old ones, nothing else happens.
  ///
  /// The attributes are asked for at the start of the next frame, before it
  /// is built.
  ///
  /// A plugin does not have to call this from [TextPlugin.didAddText] or
  /// [TextPlugin.didUpdateText]. The attributes are asked for right after
  /// those.
  ///
  /// After [TextPlugin.didRemoveText] this has no effect.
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
    _host._scheduleAttributes();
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
    if (!_host.attached || !_host.hasSize) {
      return;
    }
    _host.showOnScreen(rect: _host._rectForRange(range), duration: duration, curve: curve);
  }
}

// Whether a plugin is building its attributes right now, for any text.
// [TextDelegate.markNeedsAttributes] must not be called then.
bool _debugBuildingAttributes = false;

/// A mixin for a text render object that takes [TextPlugin]s.
///
/// The render object says what its text is ([textSpan]), and
/// takes the attributed text in [applyAttributedTextSpan], which it lays out
/// and paints in place of [textSpan]. It calls [updateTextDelegates] when its
/// [textSpan] changed.
///
/// The mixin keeps one [TextDelegate] for each plugin while the render object
/// is attached, runs the lifecycle of the plugins, asks them for their
/// attributes, and merges those into the text with [TextAttribute.applyAll].
///
/// The plugins of a text are applied in the order of [textPlugins]. Where two
/// of them attribute the same range, the later one wins for a style property
/// that both set.
mixin TextDelegateHostMixin on RenderBox {
  /// The text of this render object, as it was given to it.
  ///
  /// The attributes of plugins are not in it.
  InlineSpan get textSpan;

  /// Takes the text that this render object lays out and paints: [textSpan]
  /// with the attributes of the plugins.
  ///
  /// The plain text of [span] is the plain text of [textSpan]. If no plugin
  /// applies any attribute to the text, [span] is [textSpan] itself.
  ///
  /// An implementation compares [span] with the text it has, and marks itself
  /// as needing paint or layout.
  @protected
  void applyAttributedTextSpan(InlineSpan span);

  /// The boxes of [selection] in the text that is laid out, in the
  /// coordinates of this render object.
  ///
  /// [TextDelegate.ensureVisible] uses them to reveal a range of the text.
  List<TextBox> getBoxesForSelection(TextSelection selection);

  // The rectangle that encloses [range], or null if the range has no boxes.
  Rect? _rectForRange(TextRange range) {
    final List<TextBox> boxes = getBoxesForSelection(
      TextSelection(baseOffset: range.start, extentOffset: range.end),
    );
    Rect? rect;
    for (final box in boxes) {
      rect = rect?.expandToInclude(box.toRect()) ?? box.toRect();
    }
    return rect;
  }

  /// The plugins that are given the text of this render object, in the order
  /// in which their attributes are applied.
  List<TextPlugin>? get textPlugins => _textPlugins;
  List<TextPlugin>? _textPlugins;
  set textPlugins(List<TextPlugin>? value) {
    if (listEquals(_textPlugins, value)) {
      return;
    }
    _textPlugins = value == null || value.isEmpty ? null : List<TextPlugin>.unmodifiable(value);
    if (attached) {
      _syncTextDelegates();
    }
  }

  /// Tells the plugins that [textSpan] changed, and gives this render object
  /// the new text with their attributes.
  ///
  /// The render object calls this from the setter of its text. If this
  /// returns false, no plugin has this text right now, and the caller uses the
  /// new text as it is.
  @protected
  bool updateTextDelegates() {
    if (_delegates.isEmpty) {
      return false;
    }
    _syncTextDelegates();
    return true;
  }

  // The delegates, in the order of their plugins. There are delegates only
  // while this render object is attached.
  Map<TextPlugin, TextDelegate> _delegates = <TextPlugin, TextDelegate>{};

  // The span that the plugins were told about last.
  InlineSpan? _knownSpan;

  String get _plainText => _cachedPlainText ??= textSpan.toPlainText(includeSemanticsLabels: false);
  String? _cachedPlainText;

  // Whether the lifecycle callbacks are running. The attributes are asked
  // for right after, so a request for them is not needed.
  bool _isUpdatingDelegates = false;

  void _syncTextDelegates() {
    final List<TextPlugin>? plugins = _textPlugins;
    if (plugins == null) {
      _removeAllDelegates();
      if (_textHasAttributes) {
        _textHasAttributes = false;
        applyAttributedTextSpan(textSpan);
      }
      return;
    }
    _isUpdatingDelegates = true;
    try {
      _updateDelegates(plugins);
    } finally {
      _isUpdatingDelegates = false;
    }
    _applyAttributes();
  }

  void _updateDelegates(List<TextPlugin> plugins) {
    final InlineSpan span = textSpan;
    final InlineSpan? oldSpan = _knownSpan;
    var textChanged = false;
    if (!identical(oldSpan, span)) {
      _knownSpan = span;
      // Only a layout change can change the plain text. A text that is set
      // again with an equal span is the common case, and its plain text is
      // not built.
      if (oldSpan != null && oldSpan.compareTo(span) == RenderComparison.layout) {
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
        // The same plugin twice in the list.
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

  void _removeAllDelegates() {
    if (_delegates.isEmpty) {
      return;
    }
    final List<TextDelegate> delegates = _delegates.values.toList(growable: false);
    _delegates = <TextPlugin, TextDelegate>{};
    _knownSpan = null;
    _cachedPlainText = null;
    _attributedFrom = null;
    _attributes = null;
    for (final delegate in delegates) {
      delegate._plugin.didRemoveText(delegate);
    }
  }

  // The span and the attributes of the last merge.
  InlineSpan? _attributedFrom;
  List<TextAttribute>? _attributes;

  // Whether the text that the render object has is not [textSpan] itself. It
  // can stay that way while the render object is detached.
  bool _textHasAttributes = false;

  // Asks every plugin for its attributes and gives the render object the
  // attributed text, unless neither the text nor the attributes changed.
  void _applyAttributes() {
    final InlineSpan span = textSpan;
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
    if (identical(_attributedFrom, span) && listEquals(_attributes, attributes)) {
      return;
    }
    _attributedFrom = span;
    _attributes = attributes;
    final InlineSpan attributed = TextAttribute.applyAll(span, attributes);
    _textHasAttributes = !identical(attributed, span);
    applyAttributedTextSpan(attributed);
  }

  bool _attributesScheduled = false;

  void _scheduleAttributes() {
    if (_isUpdatingDelegates || _attributesScheduled) {
      return;
    }
    _attributesScheduled = true;
    void apply() {
      _attributesScheduled = false;
      if (attached && _delegates.isNotEmpty) {
        _applyAttributes();
      }
    }

    // A plugin asks from an event handler, and the code around it may still
    // need the layout of the text: a selection that changes during a drag
    // reads the boxes of the text right after it notifies. So the text is not
    // replaced right away, which would mark it as needing layout. It is
    // replaced at the start of the next frame, before build.
    SchedulerBinding.instance.scheduleFrameCallback((Duration timeStamp) => apply());
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _syncTextDelegates();
  }

  @override
  void detach() {
    _removeAllDelegates();
    super.detach();
  }

  @override
  void dispose() {
    _textPlugins = null;
    _removeAllDelegates();
    super.dispose();
  }
}
