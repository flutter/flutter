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
/// A list of attributes is applied to an [InlineSpan] tree with [applyAll].
///
/// The [range] is in the plain text of the original tree, which is
/// `toPlainText(includeSemanticsLabels: false)`. In that text a
/// [PlaceholderSpan] is one code unit.
@immutable
class TextAttribute {
  /// Creates an attribute that applies to the text in [range].
  const TextAttribute({required this.range, this.style});

  /// The range of the original plain text that this attribute applies to.
  ///
  /// The range has to be valid and normalized: its start is not negative and
  /// is not after its end. An attribute with a collapsed range does nothing.
  /// The part of a range that is outside of the text is ignored.
  final TextRange range;

  /// The style that is merged onto the style of the text in [range].
  ///
  /// The text keeps the properties that this style does not set. If null, no
  /// style is applied.
  final TextStyle? style;

  /// Applies [attributes] to [span] and returns the attributed tree.
  ///
  /// Each [range] is in the plain text of [span]. Where attributes overlap,
  /// their styles are merged in the order of the list, so a later attribute
  /// wins over an earlier one for a property that both set.
  ///
  /// The plain text of the result is the plain text of [span].
  ///
  /// The structure of the tree is kept. A [TextSpan] whose text is touched by
  /// an attribute is turned into a span without text that has one child for
  /// each piece of the text, followed by the original children. Styles are
  /// therefore inherited exactly as before. A span that no attribute touches,
  /// and that has no descendant that an attribute touches, is kept by
  /// identity. If no attribute touches anything, the result is [span] itself.
  ///
  /// For example, applying a yellow background to range `[3, 5)` of:
  ///
  /// ```dart
  /// TextSpan(
  ///   text: 'hello ',
  ///   style: baseStyle,
  ///   children: <InlineSpan>[TextSpan(text: 'world')],
  /// )
  /// ```
  ///
  /// produces:
  ///
  /// ```dart
  /// TextSpan(
  ///   style: baseStyle,
  ///   children: <InlineSpan>[
  ///     TextSpan(text: 'hel'),
  ///     TextSpan(text: 'lo', style: yellowBackground),
  ///     TextSpan(text: ' '),
  ///     TextSpan(text: 'world'), // kept by identity
  ///   ],
  /// )
  /// ```
  ///
  /// A [TextSpan.mouseCursor] is not inherited by children, so it is copied to
  /// each piece. The pieces are plain [TextSpan]s, also if the span that was
  /// split is of a subclass of [TextSpan].
  ///
  /// A span that is one unit for a pointer or for assistive technology is
  /// never split: a span with a [TextSpan.recognizer], a [TextSpan.onEnter], a
  /// [TextSpan.onExit], a [TextSpan.semanticsLabel] or a
  /// [TextSpan.semanticsIdentifier]. Each piece would be a tap target, a hover
  /// region or an announcement of its own. An attribute that covers a part of
  /// such a span is applied to all of it.
  ///
  /// A range must not start or end between the two code units of a surrogate
  /// pair, which is in the middle of a character. In debug mode such a range
  /// fails an assertion. In release mode a span is still never split there:
  /// that start or end is moved to after the pair.
  ///
  /// A [PlaceholderSpan] is never changed.
  static InlineSpan applyAll(InlineSpan span, List<TextAttribute> attributes) {
    assert(() {
      for (final attribute in attributes) {
        if (!attribute.range.isValid || !attribute.range.isNormalized) {
          throw FlutterError.fromParts(<DiagnosticsNode>[
            ErrorSummary('A TextAttribute has a range that is not valid.'),
            ErrorDescription(
              'The range of an attribute has to have a start that is not negative and that is '
              'not after its end. The attribute was: $attribute',
            ),
          ]);
        }
      }
      if (attributes.isEmpty) {
        return true;
      }
      final String text = span.toPlainText(includeSemanticsLabels: false);
      for (final attribute in attributes) {
        for (final offset in <int>[attribute.range.start, attribute.range.end]) {
          if (_AttributeApplier._isInsideSurrogatePair(text, offset)) {
            throw FlutterError.fromParts(<DiagnosticsNode>[
              ErrorSummary(
                'A TextAttribute has a range that starts or ends inside a surrogate pair.',
              ),
              ErrorDescription(
                'The offset $offset is between the two code units of one character. A range '
                'has to start and end between characters. The attribute was: $attribute',
              ),
              ErrorHint(
                'A match of a RegExp can start or end there if the RegExp was not created with '
                '"unicode: true".',
              ),
            ]);
          }
        }
      }
      return true;
    }());
    if (attributes.isEmpty) {
      return span;
    }
    final applier = _AttributeApplier(attributes);
    return applier.isEmpty ? span : applier.visit(span);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is TextAttribute && other.range == range && other.style == style;
  }

  @override
  int get hashCode => Object.hash(range, style);

  @override
  String toString() => '${objectRuntimeType(this, 'TextAttribute')}($range, $style)';
}

// Walks a span tree in the order of its plain text, and applies attributes
// to it.
//
// The attributes are swept in the same order: while the walk moves forward
// through the text, [_active] holds the attributes that cover the current
// offset. A piece of text ends where that set changes, so each attribute is
// looked at when it starts and when it ends, and not for every piece.
class _AttributeApplier {
  _AttributeApplier(this._attributes) {
    for (var i = 0; i < _attributes.length; i += 1) {
      final TextAttribute attribute = _attributes[i];
      final TextRange range = attribute.range;
      if (attribute.style != null && range.isValid && range.isNormalized && !range.isCollapsed) {
        _byStart.add(i);
      }
    }
    _byEnd = _byStart.toList();
    _byStart.sort((int a, int b) => _start(a).compareTo(_start(b)));
    _byEnd.sort((int a, int b) => _end(a).compareTo(_end(b)));
  }

  final List<TextAttribute> _attributes;

  // The indices of the attributes that do something, sorted by where they
  // start and by where they end.
  final List<int> _byStart = <int>[];
  late final List<int> _byEnd;

  bool get isEmpty => _byStart.isEmpty;

  int _start(int index) => _attributes[index].range.start;
  int _end(int index) => _attributes[index].range.end;

  // The offset in the plain text of the span that is visited next.
  int _offset = 0;

  // The sweep: the indices of the attributes that cover the offset that
  // [_moveTo] was called with last. It is sorted, so that the styles are
  // merged in the order of the list of attributes.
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
      // An attribute can be over before the sweep gets to it, if all of it is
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
      final TextStyle next = _attributes[index].style!;
      style = style?.merge(next) ?? next;
    }
    return style;
  }

  // The style of the attributes that cover the position of the sweep, or
  // null if there is none.
  TextStyle? get _style {
    if (!_activeStyleIsValid) {
      _activeStyle = _merge(_active);
      _activeStyleIsValid = true;
    }
    return _activeStyle;
  }

  // Whether the text of [span] is one unit for a pointer or for assistive
  // technology. Each piece of such a span would be a tap target, a hover
  // region or an announcement of its own, so it is not split.
  //
  // TODO(hannah-hyj): Split such a span, and put its pieces under one span
  // that has the recognizer, the hover callbacks, the label and the
  // identifier, once a TextSpan can have those for the text of its children:
  // https://github.com/flutter/flutter/issues/197907 for the label and the
  // identifier, and https://github.com/flutter/flutter/issues/197960 for the
  // recognizer and the hover callbacks.
  static bool _isOneUnit(TextSpan span) {
    return span.recognizer != null ||
        span.onEnter != null ||
        span.onExit != null ||
        span.semanticsLabel != null ||
        span.semanticsIdentifier != null;
  }

  static bool _isInsideSurrogatePair(String text, int index) {
    return index > 0 &&
        index < text.length &&
        (text.codeUnitAt(index) & 0xFC00) == 0xDC00 &&
        (text.codeUnitAt(index - 1) & 0xFC00) == 0xD800;
  }

  /// Returns the attributed version of [span], or [span] itself if nothing in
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
  // plain text. Returns null if no attribute touches the text.
  List<InlineSpan>? _split(TextSpan span, String text, int start, int end) {
    _moveTo(start);
    if (_isOneUnit(span)) {
      // Not split: one piece with every attribute that overlaps it. Those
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
    var attributed = false;
    var pieceStart = start;
    while (pieceStart < end) {
      _moveTo(pieceStart);
      final TextStyle? style = _style;
      int pieceEnd = _nextChange(end);
      if (_isInsideSurrogatePair(text, pieceEnd - start)) {
        // A span that ends inside a surrogate pair is drawn as two broken
        // characters, so the piece ends after the pair. Pushing pieceEnd past
        // the pair also guarantees the next pieceStart never lands inside one.
        // This is reached in release mode only: applyAll asserts that no range
        // starts or ends inside a surrogate pair.
        pieceEnd += 1;
      }
      attributed = attributed || style != null;
      pieces.add(_piece(span, text.substring(pieceStart - start, pieceEnd - start), style));
      pieceStart = pieceEnd;
    }
    // Not attributed: the only attributes in this text were inside one
    // surrogate pair.
    return attributed ? pieces : null;
  }

  // A piece of the text of [span], with what a child does not inherit from
  // its parent.
  //
  // For a split span, recognizer, onEnter, onExit, semanticsLabel and
  // semanticsIdentifier are all null. For a one-unit span there is only one
  // piece, so it keeps those five on the piece rather than duplicating them.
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
