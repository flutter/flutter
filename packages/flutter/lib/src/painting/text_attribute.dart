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

/// An attribute applied to a range of plain text via [applyAll].
///
/// [range] uses offsets into `InlineSpan.toPlainText(includeSemanticsLabels: false)`,
/// where each [PlaceholderSpan] is one code unit.
@immutable
class TextAttribute {
  /// Creates an attribute for [range].
  const TextAttribute({required this.range, this.style});

  /// Range in the original plain text.
  ///
  /// Must be valid and normalized (`0 <= start <= end`). Collapsed ranges do
  /// nothing, and portions past the end of the text are ignored.
  final TextRange range;

  /// Style merged onto the text in [range], keeping unset properties.
  ///
  /// If null, no style is applied.
  final TextStyle? style;

  /// Applies [attributes] to [span] and returns the resulting [InlineSpan] tree.
  ///
  /// [range] offsets are in `span.toPlainText(includeSemanticsLabels: false)`,
  /// and the result has the same plain text. Overlapping attributes merge in
  /// list order (later wins).
  ///
  /// Tree structure and style inheritance are preserved: a touched [TextSpan]
  /// becomes a textless parent whose children are its text pieces followed by
  /// its original children. Untouched spans (with untouched descendants) are
  /// kept by identity; if nothing is touched, [span] is returned unchanged.
  ///
  /// For example, applying a yellow background to `[3, 5)` of:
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
  /// Edge cases:
  /// - [TextSpan.mouseCursor] is copied to each piece (it is not inherited).
  ///   Rebuilt spans and pieces are plain [TextSpan]s, even for subclasses.
  /// - Spans with [TextSpan.recognizer], [TextSpan.onEnter], [TextSpan.onExit],
  ///   [TextSpan.semanticsLabel], or [TextSpan.semanticsIdentifier] are never
  ///   split (to avoid duplicating hit targets or semantics); any overlapping
  ///   attribute applies to the whole span.
  /// - Ranges must not start or end inside a UTF-16 surrogate pair (asserts in
  ///   debug mode; snaps past the pair in release mode).
  /// - [PlaceholderSpan]s are never changed.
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

// Walks a span tree in plain-text order while sweeping [_active] attributes
// across start/end boundaries.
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

  // Indices of active-eligible attributes, sorted by start and by end offset.
  final List<int> _byStart = <int>[];
  late final List<int> _byEnd;

  bool get isEmpty => _byStart.isEmpty;

  int _start(int index) => _attributes[index].range.start;
  int _end(int index) => _attributes[index].range.end;

  int _offset = 0;

  // Attribute indices covering the current sweep offset, ordered by list index.
  final SplayTreeSet<int> _active = SplayTreeSet<int>();
  int _nextStart = 0;
  int _nextEnd = 0;

  TextStyle? _activeStyle;
  bool _activeStyleIsValid = true;

  void _moveTo(int offset) {
    while (_nextEnd < _byEnd.length && _end(_byEnd[_nextEnd]) <= offset) {
      if (_active.remove(_byEnd[_nextEnd])) {
        _activeStyleIsValid = false;
      }
      _nextEnd += 1;
    }
    while (_nextStart < _byStart.length && _start(_byStart[_nextStart]) <= offset) {
      final int index = _byStart[_nextStart];
      // Skip attributes that ended inside an unsplit span or placeholder.
      if (_end(index) > offset) {
        _active.add(index);
        _activeStyleIsValid = false;
      }
      _nextStart += 1;
    }
  }

  // Next offset where [_active] changes, or [limit] if earlier.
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

  TextStyle? get _style {
    if (!_activeStyleIsValid) {
      _activeStyle = _merge(_active);
      _activeStyleIsValid = true;
    }
    return _activeStyle;
  }

  // Spans that act as a single pointer/semantics unit cannot be split.
  //
  // TODO(hannah-hyj): Split and wrap under a parent carrying these properties
  // once TextSpan supports them for children:
  // https://github.com/flutter/flutter/issues/197907 (label, identifier) and
  // https://github.com/flutter/flutter/issues/197960 (recognizer, hover).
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

  InlineSpan visit(InlineSpan span) {
    if (span is! TextSpan) {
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
          // Avoid sublist: children may be a List<TextSpan>.
          newChildren = <InlineSpan>[...children.take(i)];
        }
        newChildren?.add(result);
      }
    }

    if (pieces == null && newChildren == null) {
      return span;
    }
    if (pieces == null) {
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
    // Inherited properties stay on the parent; non-inherited ones move to pieces.
    return TextSpan(
      style: span.style,
      locale: span.locale,
      spellOut: span.spellOut,
      children: <InlineSpan>[...pieces, ...?(newChildren ?? children)],
    );
  }

  // Splits [text] (spanning [start, end)) into attributed pieces, or null if untouched.
  List<InlineSpan>? _split(TextSpan span, String text, int start, int end) {
    _moveTo(start);
    if (_isOneUnit(span)) {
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
        // Release-mode guard (debug asserts in applyAll): snap past the pair so
        // neither this pieceEnd nor the next pieceStart splits a surrogate pair.
        pieceEnd += 1;
      }
      attributed = attributed || style != null;
      pieces.add(_piece(span, text.substring(pieceStart - start, pieceEnd - start), style));
      pieceStart = pieceEnd;
    }
    // All touching attributes fell inside a single surrogate pair.
    return attributed ? pieces : null;
  }

  // Copies non-inherited properties to a piece (one-unit spans have a single
  // piece; split spans have null recognizer/hover/semantics fields).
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
