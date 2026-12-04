// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'inline_span.dart';
import 'placeholder_span.dart';
import 'text_span.dart';
import 'text_style.dart';

/// A style for one range of a text.
///
/// A list of decorations is applied to an [InlineSpan] tree with
/// [decorateTextSpan].
///
/// The [range] is in the plain text of the undecorated tree, which is
/// `toPlainText(includeSemanticsLabels: false)`. In that text a
/// [PlaceholderSpan] is one code unit.
@immutable
class TextSpanDecoration {
  /// Creates a decoration that merges [style] onto the text in [range].
  const TextSpanDecoration({required this.range, required this.style});

  /// The range of the undecorated plain text that this decoration applies to.
  ///
  /// A decoration whose range is invalid, not normalized or collapsed does
  /// nothing. The part of a range that is outside of the text is ignored.
  final TextRange range;

  /// The style that is merged onto the style of the text in [range].
  ///
  /// The text keeps the properties that this style does not set.
  final TextStyle style;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is TextSpanDecoration && other.range == range && other.style == style;
  }

  @override
  int get hashCode => Object.hash(range, style);

  @override
  String toString() => '${objectRuntimeType(this, 'TextSpanDecoration')}($range, $style)';
}

/// The result of [decorateTextSpan].
@immutable
class DecoratedTextSpan {
  const DecoratedTextSpan._(this.span);

  /// The decorated tree.
  ///
  /// It is the tree that was given to [decorateTextSpan], by identity, if no
  /// decoration touched it.
  final InlineSpan span;
}

/// Applies [decorations] to [span] and returns the decorated tree.
///
/// Each [TextSpanDecoration.range] is in the plain text of [span]. Where
/// decorations overlap, their styles are merged in the order of the list, so
/// a later decoration wins over an earlier one for a property that both set.
///
/// The plain text of the result is the plain text of [span].
///
/// The structure of the tree is kept. A [TextSpan] whose text is touched by a
/// decoration is turned into a span without text that has one child for each
/// piece of the text, followed by the original children. Styles are therefore
/// inherited exactly as before. A span that no decoration touches, and that
/// has no descendant that a decoration touches, is kept by identity.
///
/// A [TextSpan.recognizer], [TextSpan.mouseCursor], [TextSpan.onEnter] and
/// [TextSpan.onExit] are not inherited by children, so they are copied to each
/// piece. The pieces are plain [TextSpan]s, also if the span that was split
/// is of a subclass of [TextSpan].
///
/// Each piece of a span with a recognizer is a tap target of its own, also
/// for assistive technology: a link that is split in three is announced as
/// three links, for as long as the decoration is there. Text without a
/// recognizer is the same for assistive technology as before.
///
/// A span with a [TextSpan.semanticsLabel] or a
/// [TextSpan.semanticsIdentifier] is never split, because neither can be
/// divided over the pieces: a decoration that covers a part of such a span is
/// applied to all of it.
///
/// A range can start or end between the two code units of a surrogate pair. A
/// span is never split there. That start or end is moved to after the pair.
///
/// A [PlaceholderSpan] is never changed.
DecoratedTextSpan decorateTextSpan(InlineSpan span, List<TextSpanDecoration> decorations) {
  if (decorations.isEmpty) {
    return DecoratedTextSpan._(span);
  }
  final decorator = _Decorator(decorations);
  if (decorator.isEmpty) {
    return DecoratedTextSpan._(span);
  }
  return DecoratedTextSpan._(decorator.visit(span));
}

// Walks a span tree in the order of its plain text, and applies decorations
// to it.
//
// The decorations are swept in the same order: while the walk moves forward
// through the text, [_active] holds the decorations that cover the current
// offset. A piece of text ends where that set changes, so each decoration is
// looked at when it starts and when it ends, and not for every piece.
class _Decorator {
  _Decorator(this._decorations) {
    for (var i = 0; i < _decorations.length; i += 1) {
      final TextRange range = _decorations[i].range;
      if (range.isValid && range.isNormalized && !range.isCollapsed) {
        _byStart.add(i);
      }
    }
    _byEnd = _byStart.toList();
    _byStart.sort((int a, int b) => _start(a).compareTo(_start(b)));
    _byEnd.sort((int a, int b) => _end(a).compareTo(_end(b)));
  }

  final List<TextSpanDecoration> _decorations;

  // The indices of the decorations that do something, sorted by where they
  // start and by where they end.
  final List<int> _byStart = <int>[];
  late final List<int> _byEnd;

  bool get isEmpty => _byStart.isEmpty;

  int _start(int index) => _decorations[index].range.start;
  int _end(int index) => _decorations[index].range.end;

  // The offset in the plain text of the span that is visited next.
  int _offset = 0;

  // The sweep: the indices of the decorations that cover the offset that
  // [_moveTo] was called with last. It is sorted, so that the styles are
  // merged in the order of the list of decorations.
  final SplayTreeSet<int> _active = SplayTreeSet<int>();
  int _nextStart = 0;
  int _nextEnd = 0;

  // The merged style of [_active], until [_active] changes.
  TextStyle? _activeStyle;
  bool _activeStyleIsValid = true;

  // Moves the sweep forward to [offset].
  void _moveTo(int offset) {
    while (_nextEnd < _byEnd.length && _end(_byEnd[_nextEnd]) <= offset) {
      if (_active.remove(_byEnd[_nextEnd])) {
        _activeStyleIsValid = false;
      }
      _nextEnd += 1;
    }
    while (_nextStart < _byStart.length && _start(_byStart[_nextStart]) <= offset) {
      final int index = _byStart[_nextStart];
      // A decoration can be over before the sweep gets to it, if all of it is
      // inside something that is not split.
      if (_end(index) > offset) {
        _active.add(index);
        _activeStyleIsValid = false;
      }
      _nextStart += 1;
    }
  }

  // The first offset after the position of the sweep at which [_active]
  // changes, or [limit] if that comes first.
  int _nextChange(int limit) {
    var result = limit;
    if (_nextStart < _byStart.length) {
      result = math.min(result, _start(_byStart[_nextStart]));
    }
    if (_nextEnd < _byEnd.length) {
      result = math.min(result, _end(_byEnd[_nextEnd]));
    }
    return result;
  }

  TextStyle? _merge(Iterable<int> indices) {
    TextStyle? style;
    for (final index in indices) {
      final TextStyle next = _decorations[index].style;
      style = style?.merge(next) ?? next;
    }
    return style;
  }

  // The style of the decorations that cover the position of the sweep, or
  // null if there is none.
  TextStyle? get _style {
    if (!_activeStyleIsValid) {
      _activeStyle = _merge(_active);
      _activeStyleIsValid = true;
    }
    return _activeStyle;
  }

  static bool _isInsideSurrogatePair(String text, int index) {
    return index > 0 &&
        index < text.length &&
        (text.codeUnitAt(index) & 0xFC00) == 0xDC00 &&
        (text.codeUnitAt(index - 1) & 0xFC00) == 0xD800;
  }

  /// Returns the decorated version of [span], or [span] itself if nothing in
  /// it is touched.
  ///
  /// The spans of a tree have to be visited in the order of the plain text.
  InlineSpan visit(InlineSpan span) {
    if (span is! TextSpan) {
      // A placeholder, or an unknown kind of span, which is treated like one:
      // it is not changed.
      _offset += span is PlaceholderSpan
          ? 1
          : span.toPlainText(includeSemanticsLabels: false).length;
      return span;
    }

    List<InlineSpan>? pieces;
    final String? text = span.text;
    if (text != null && text.isNotEmpty) {
      final int start = _offset;
      final int end = start + text.length;
      pieces = _split(span, text, start, end);
      _offset = end;
    }

    List<InlineSpan>? newChildren;
    final List<InlineSpan>? children = span.children;
    if (children != null) {
      for (var i = 0; i < children.length; i += 1) {
        final InlineSpan child = children[i];
        final InlineSpan result = visit(child);
        if (newChildren == null && !identical(result, child)) {
          // Not sublist: the list of the app may be a List<TextSpan>, and the
          // new list has to be a List<InlineSpan>.
          newChildren = <InlineSpan>[...children.take(i)];
        }
        newChildren?.add(result);
      }
    }

    if (pieces == null && newChildren == null) {
      return span;
    }
    if (pieces == null) {
      // Only the children changed.
      return TextSpan(
        text: span.text,
        children: newChildren,
        style: span.style,
        recognizer: span.recognizer,
        mouseCursor: span.mouseCursor,
        onEnter: span.onEnter,
        onExit: span.onExit,
        semanticsLabel: span.semanticsLabel,
        semanticsIdentifier: span.semanticsIdentifier,
        locale: span.locale,
        spellOut: span.spellOut,
      );
    }
    // The text is now in the pieces. This span keeps what its children
    // inherit from it. What they do not inherit is on each piece.
    return TextSpan(
      style: span.style,
      locale: span.locale,
      spellOut: span.spellOut,
      children: <InlineSpan>[...pieces, ...?(newChildren ?? children)],
    );
  }

  // The pieces of the text of [span], which is at [start] to [end] of the
  // plain text. Returns null if no decoration touches the text.
  List<InlineSpan>? _split(TextSpan span, String text, int start, int end) {
    _moveTo(start);
    if (span.semanticsLabel != null || span.semanticsIdentifier != null) {
      // Not split: one piece with every decoration that overlaps it. Those
      // are the ones that cover its start, and the ones that start inside it.
      final overlapping = SplayTreeSet<int>.of(_active);
      for (int i = _nextStart; i < _byStart.length && _start(_byStart[i]) < end; i += 1) {
        overlapping.add(_byStart[i]);
      }
      final TextStyle? style = _merge(overlapping);
      return style == null ? null : <InlineSpan>[_piece(span, text, style)];
    }
    if (_active.isEmpty && _nextChange(end) == end) {
      return null;
    }
    final pieces = <InlineSpan>[];
    var decorated = false;
    var pieceStart = start;
    while (pieceStart < end) {
      _moveTo(pieceStart);
      final TextStyle? style = _style;
      int pieceEnd = _nextChange(end);
      if (_isInsideSurrogatePair(text, pieceEnd - start)) {
        // A span that ends inside a surrogate pair is drawn as two broken
        // characters, so the piece ends after the pair.
        pieceEnd += 1;
      }
      decorated = decorated || style != null;
      pieces.add(_piece(span, text.substring(pieceStart - start, pieceEnd - start), style));
      pieceStart = pieceEnd;
    }
    // Not decorated: the only decorations in this text were inside one
    // surrogate pair.
    return decorated ? pieces : null;
  }

  // A piece of the text of [span], with what a child does not inherit from
  // its parent.
  static TextSpan _piece(TextSpan span, String text, TextStyle? style) {
    return TextSpan(
      text: text,
      style: style,
      recognizer: span.recognizer,
      mouseCursor: span.mouseCursor,
      onEnter: span.onEnter,
      onExit: span.onExit,
      semanticsLabel: span.semanticsLabel,
      semanticsIdentifier: span.semanticsIdentifier,
    );
  }
}
