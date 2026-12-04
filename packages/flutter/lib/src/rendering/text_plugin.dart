// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'editable.dart';
/// @docImport 'paragraph.dart';
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'box.dart';
import 'object.dart';

/// An object that reads the text of text render objects and decorates ranges
/// of it.
///
/// A text render object that uses [TextDelegateHostMixin], such as
/// [RenderParagraph], can be given a list of plugins. It tells each plugin
/// about its text, asks each plugin for [TextSpanDecoration]s, and lays out
/// its text with those decorations applied.
///
/// A plugin does not paint and does not see the layout of the text. It says
/// which ranges of the text get which style, in [buildDecorations].
///
/// The lifecycle of a plugin for one text:
///
///  1. [didAddText], when the text appears.
///  2. [buildDecorations], right after [didAddText] and [didUpdateText], and
///     whenever the plugin asked for it with
///     [TextDelegate.markNeedsDecoration].
///  3. [didUpdateText], when the plain text changed.
///  4. [didRemoveText], when the text is gone or the plugin was removed.
///
/// [didAddText] and [didUpdateText] run before the text is laid out, so that
/// the decorations are part of what is laid out.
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
  /// This runs before the text is laid out. [buildDecorations] is called for
  /// [delegate] right after it.
  ///
  /// A plugin must not notify listeners synchronously from this callback,
  /// because it can run while widgets are being built. Use
  /// [deferToEndOfFrame].
  void didAddText(TextDelegate delegate) {}

  /// Called when the plain text of a text changed.
  ///
  /// This is not called when only the styles of the text changed.
  ///
  /// Like [didAddText], this runs before the text is laid out, and
  /// [buildDecorations] is called for [delegate] right after it.
  void didUpdateText(TextDelegate delegate) {}

  /// Called when a text is gone, or when this plugin is no longer given the
  /// text.
  ///
  /// [delegate] is disposed right after this call.
  void didRemoveText(TextDelegate delegate) {}

  /// Returns what this plugin wants done to the text of [delegate].
  ///
  /// Each [TextSpanDecoration.range] is in [TextDelegate.text], whatever other
  /// plugins do to the same text.
  ///
  /// This has to return equal decorations for equal state, and it must not
  /// change state. The result is compared with the result of the last call,
  /// and the text is left alone if they are equal.
  List<TextSpanDecoration> buildDecorations(TextDelegate delegate) => const <TextSpanDecoration>[];

  /// Runs [callback] now if no frame is being produced, and otherwise at the
  /// end of the current frame.
  ///
  /// [didAddText] and [didUpdateText] can run while widgets are being built. A
  /// plugin that is a [ChangeNotifier] cannot notify its listeners from them,
  /// because a listener that rebuilds a widget would do so during build. It
  /// notifies through this method.
  static void deferToEndOfFrame(VoidCallback callback) {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback(
        (Duration timeStamp) => callback(),
        debugLabel: 'TextPlugin.deferToEndOfFrame',
      );
    } else {
      callback();
    }
  }
}

/// One text, as one [TextPlugin] sees it.
///
/// Each pair of a text and a plugin has its own delegate. Through it the
/// plugin reads the text ([text], [textSpan]) and asks to decorate it again
/// ([markNeedsDecoration]).
///
/// A delegate does not expose the layout of the text or its render object.
///
/// The listeners of a delegate are notified when its [text] changed, right
/// before [TextPlugin.didUpdateText].
class TextDelegate extends ChangeNotifier {
  TextDelegate._(this._host, this.plugin) {
    if (kFlutterMemoryAllocationsEnabled) {
      ChangeNotifier.maybeDispatchObjectCreation(this);
    }
  }

  final TextDelegateHostMixin _host;

  /// The plugin that this delegate belongs to.
  final TextPlugin plugin;

  bool _isDisposed = false;

  /// The plain text of the text, as the app wrote it.
  ///
  /// This is `toPlainText(includeSemanticsLabels: false)` of [textSpan]. An
  /// inline object that is not text, such as a widget in the line, is one
  /// `U+FFFC` character. A [TextSpan.semanticsLabel] is not used.
  ///
  /// Offsets into this string are UTF-16 offsets, and they are the offsets
  /// that a [TextSpanDecoration.range] is in.
  String get text => _host._plainText;

  /// The [InlineSpan] tree of the text, as the app made it.
  ///
  /// The decorations of plugins are not in it.
  InlineSpan get textSpan => _host.textSpan;

  /// The ranges of [text] that are inline objects and not text.
  List<TextRange> get placeholderRanges {
    final String plainText = text;
    final ranges = <TextRange>[];
    var index = 0;
    while (index < plainText.length) {
      if (plainText.codeUnitAt(index) == PlaceholderSpan.placeholderCodeUnit) {
        final start = index;
        while (index < plainText.length &&
            plainText.codeUnitAt(index) == PlaceholderSpan.placeholderCodeUnit) {
          index += 1;
        }
        ranges.add(TextRange(start: start, end: index));
      } else {
        index += 1;
      }
    }
    return ranges;
  }

  /// The directionality of the text.
  TextDirection get textDirection => _host.textDirection;

  /// Whether the user can edit the text.
  bool get isEditable => _host.isTextEditable;

  /// Whether the text is in the render tree.
  ///
  /// This is false after [TextPlugin.didRemoveText].
  bool get attached => !_isDisposed && _host.attached;

  /// Asks for [TextPlugin.buildDecorations] to be called for this text again.
  ///
  /// A plugin calls this when its decorations for this text may have changed,
  /// for example when a search query changed. Only this text is asked. If the
  /// new decorations are equal to the old ones, nothing else happens.
  ///
  /// The decorations are asked for before the next frame is built. A call
  /// that is made while a frame runs its animations is answered in that frame.
  ///
  /// A plugin does not have to call this from [TextPlugin.didAddText] or
  /// [TextPlugin.didUpdateText]. The decorations are asked for right after
  /// those.
  void markNeedsDecoration() {
    if (!_isDisposed) {
      _host._scheduleDecorations();
    }
  }

  void _notifyTextChanged() => notifyListeners();

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}

/// A mixin for a text render object that takes [TextPlugin]s.
///
/// The render object says what its text is ([textSpan], [textDirection]), and
/// takes the decorated text in [applyDecoratedTextSpan], which it lays out and
/// paints in place of [textSpan]. It calls [updateTextDelegates] when its
/// [textSpan] changed.
///
/// The mixin keeps one [TextDelegate] for each plugin while the render object
/// is attached, runs the lifecycle of the plugins, asks them for their
/// decorations, and merges those into the text with
/// [TextSpanDecoration.applyAll].
///
/// The plugins of a text are applied in the order of [textPlugins]. Where two
/// of them decorate the same range, the later one wins for a style property
/// that both set.
mixin TextDelegateHostMixin on RenderBox {
  /// The text of this render object, as it was given to it.
  ///
  /// The decorations of plugins are not in it.
  InlineSpan get textSpan;

  /// The directionality of the text.
  TextDirection get textDirection;

  /// Whether the user can edit the text.
  bool get isTextEditable => false;

  /// Takes the text that this render object lays out and paints: [textSpan]
  /// with the decorations of the plugins.
  ///
  /// The plain text of [span] is the plain text of [textSpan]. If no plugin
  /// decorates the text, [span] is [textSpan] itself.
  ///
  /// An implementation compares [span] with the text it has, and marks itself
  /// as needing paint or layout.
  @protected
  void applyDecoratedTextSpan(InlineSpan span);

  /// The plugins that are given the text of this render object, in the order
  /// in which their decorations are applied.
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
  /// the new text with their decorations.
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

  // Whether the lifecycle callbacks are running. The decorations are asked
  // for right after, so a request for them is not needed.
  bool _isUpdatingDelegates = false;

  void _syncTextDelegates() {
    final List<TextPlugin>? plugins = _textPlugins;
    if (plugins == null) {
      _removeAllDelegates();
      if (_textIsDecorated) {
        _textIsDecorated = false;
        applyDecoratedTextSpan(textSpan);
      }
      return;
    }
    _isUpdatingDelegates = true;
    try {
      _updateDelegates(plugins);
    } finally {
      _isUpdatingDelegates = false;
    }
    _applyDecorations();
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
        entry.value.dispose();
      }
    }
    for (final TextDelegate delegate in newDelegates.values.toList(growable: false)) {
      if (added.contains(delegate)) {
        delegate.plugin.didAddText(delegate);
      } else if (textChanged) {
        delegate._notifyTextChanged();
        delegate.plugin.didUpdateText(delegate);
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
    _decoratedFrom = null;
    _decorations = null;
    for (final delegate in delegates) {
      delegate.plugin.didRemoveText(delegate);
      delegate.dispose();
    }
  }

  // The span and the decorations of the last merge.
  InlineSpan? _decoratedFrom;
  List<TextSpanDecoration>? _decorations;

  // Whether the text that the render object has is not [textSpan] itself. It
  // can stay that way while the render object is detached.
  bool _textIsDecorated = false;

  // Asks every plugin for its decorations and gives the render object the
  // decorated text, unless neither the text nor the decorations changed.
  void _applyDecorations() {
    final InlineSpan span = textSpan;
    final decorations = <TextSpanDecoration>[
      for (final TextDelegate delegate in _delegates.values)
        ...delegate.plugin.buildDecorations(delegate),
    ];
    if (identical(_decoratedFrom, span) && listEquals(_decorations, decorations)) {
      return;
    }
    _decoratedFrom = span;
    _decorations = decorations;
    final InlineSpan decorated = TextSpanDecoration.applyAll(span, decorations);
    _textIsDecorated = !identical(decorated, span);
    applyDecoratedTextSpan(decorated);
  }

  bool _decorationsScheduled = false;

  void _scheduleDecorations() {
    if (_isUpdatingDelegates || _decorationsScheduled) {
      return;
    }
    _decorationsScheduled = true;
    void apply() {
      _decorationsScheduled = false;
      if (attached && _delegates.isNotEmpty) {
        _applyDecorations();
      }
    }

    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.transientCallbacks) {
      // An animation asks during the animation phase of a frame. Build and
      // layout of this frame have not started, so the text is replaced in this
      // frame, once the animation phase is over. A frame callback that is
      // scheduled now would run in the next frame, and the decoration would
      // be one frame behind the animation.
      scheduleMicrotask(apply);
      return;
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
