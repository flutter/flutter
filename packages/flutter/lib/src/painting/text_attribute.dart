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
  /// Where attributes overlap, a later one wins for a property that both
  /// set. That includes the two pairs of properties of which a style can only
  /// have one: a later [TextStyle.color] replaces an earlier
  /// [TextStyle.foreground], and a later [TextStyle.backgroundColor] replaces
  /// an earlier [TextStyle.background], and the other way around. This is
  /// unlike [TextStyle.merge], which keeps the `Paint`.
  ///
  /// Against the style that the text already has, the rules of a child
  /// [TextSpan] apply: a [TextStyle.color] does not show on text whose style
  /// has a [TextStyle.foreground].
  ///
  /// If null, no style is applied.
  final TextStyle? style;

  /// Applies [attributes] to [span] and returns the resulting [InlineSpan] tree.
  ///
  /// [range] offsets are in `span.toPlainText(includeSemanticsLabels: false)`,
  /// and the result has the same plain text. Overlapping attributes merge in
  /// list order (later wins, see [style]).
  ///
  /// Tree structure and style inheritance are preserved: a touched [TextSpan]
  /// becomes a textless parent whose children are its text pieces followed by
  /// its original children. Untouched spans (with untouched descendants) are
  /// kept by identity; if nothing is touched, [span] is returned unchanged.
  ///
  /// For example, applying `TextRange(start: 3, end: 5)` with
  /// `yellowBackground` to:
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
  ///   [TextSpan.semanticsLabel], or [TextSpan.semanticsIdentifier] are currently
  ///   skipped (left unchanged) because [TextSpan] does not yet support these
  ///   properties on a parent span for its children; see
  ///   https://github.com/flutter/flutter/issues/197907 and
  ///   https://github.com/flutter/flutter/issues/197960.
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
      style = style == null ? next : _mergeLaterWins(style, next);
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

  // TODO(hannah-hyj): Because of a limitation in TextSpan, these spans are
  // currently skipped. Support them (split and keep these properties on a
  // parent TextSpan) once https://github.com/flutter/flutter/issues/197907
  // (label, identifier) and https://github.com/flutter/flutter/issues/197960
  // (recognizer, hover) land.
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
    // Skip interactive/semantic spans until TextSpan supports them on parents (#197907, #197960).
    if (_isOneUnit(span)) {
      return null;
    }
    _moveTo(start);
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
      pieces.add(
        TextSpan(
          text: text.substring(pieceStart - start, pieceEnd - start),
          style: style,
          mouseCursor: span.mouseCursor,
        ),
      );
      pieceStart = pieceEnd;
    }
    // All touching attributes fell inside a single surrogate pair.
    return attributed ? pieces : null;
  }
}

// Merges [next] onto [base] so that [next] wins every property that it sets.
//
// [TextStyle.merge] alone does not do that for two pairs of properties. A
// style has either a color or a Paint for its glyphs ([TextStyle.color] or
// [TextStyle.foreground]), and for its background
// ([TextStyle.backgroundColor] or [TextStyle.background]), and
// [TextStyle.merge] keeps the Paint when either side has one. So a Paint of
// [base] would win over a color of [next]. Here it is dropped first.
TextStyle _mergeLaterWins(TextStyle base, TextStyle next) {
  // A style cannot have both of a pair, so a [next] that has the color has no
  // Paint of its own.
  final bool dropForeground = base.foreground != null && next.color != null;
  final bool dropBackground = base.background != null && next.backgroundColor != null;
  if (!dropForeground && !dropBackground) {
    return base.merge(next);
  }
  // [TextStyle.copyWith] cannot set a property to null, so the style is built
  // again. This has to list every property of [TextStyle].
  return TextStyle(
    inherit: base.inherit,
    color: base.color,
    backgroundColor: base.backgroundColor,
    fontSize: base.fontSize,
    fontWeight: base.fontWeight,
    fontStyle: base.fontStyle,
    letterSpacing: base.letterSpacing,
    wordSpacing: base.wordSpacing,
    textBaseline: base.textBaseline,
    height: base.height,
    leadingDistribution: base.leadingDistribution,
    locale: base.locale,
    foreground: dropForeground ? null : base.foreground,
    background: dropBackground ? null : base.background,
    shadows: base.shadows,
    fontFeatures: base.fontFeatures,
    fontVariations: base.fontVariations,
    decoration: base.decoration,
    decorationColor: base.decorationColor,
    decorationStyle: base.decorationStyle,
    decorationThickness: base.decorationThickness,
    debugLabel: base.debugLabel,
    // These two getters already have the package in them.
    fontFamily: base.fontFamily,
    fontFamilyFallback: base.fontFamilyFallback,
    overflow: base.overflow,
  ).merge(next);
}
