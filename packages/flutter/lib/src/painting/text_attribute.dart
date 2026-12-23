// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'inline_span.dart';
/// @docImport 'placeholder_span.dart';
/// @docImport 'text_span.dart';
library;

import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'text_style.dart';

/// An attribute applied to a range of plain text via
/// [InlineSpan.applyAttributes].
///
/// The [range] uses offsets into `InlineSpan.toPlainText(includeSemanticsLabels: false)`,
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
  /// Properties are replaced, not combined, as in [TextStyle.merge]. A later
  /// [TextStyle.decoration] replaces an earlier one, so an underline and a
  /// strikethrough from two attributes do not both show. To show both, one
  /// attribute has to have the combined decoration.
  ///
  /// Against the style that the text already has, the rules of a child
  /// [TextSpan] apply: a [TextStyle.color] does not show on text whose style
  /// has a [TextStyle.foreground].
  ///
  /// If null, no style is applied.
  final TextStyle? style;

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

/// A stretch of text that has one style, as returned by
/// [TextAttributeCursor.consume].
@immutable
class TextAttributeRun {
  /// Creates a run from [start] to [end] with [style].
  const TextAttributeRun(this.start, this.end, this.style);

  /// Where the run starts, relative to the start of the consumed text.
  final int start;

  /// Where the run ends, relative to the start of the consumed text.
  final int end;

  /// The merged [TextAttribute.style] of the attributes that cover the run,
  /// or null if no attribute covers it.
  final TextStyle? style;

  @override
  String toString() => '${objectRuntimeType(this, 'TextAttributeRun')}($start, $end, $style)';
}

/// Walks the plain text of an [InlineSpan] tree in order, and tells each span
/// which attributes apply to its part of the text.
///
/// [InlineSpan.applyAttributes] creates one cursor and passes it to
/// [InlineSpan.applyAttributesVisitor] of each span in the tree. A span moves
/// the cursor over its own content with [skip] or [consume], and passes it on
/// to its children in order.
class TextAttributeCursor {
  /// Creates a cursor at offset 0 for `attributes`.
  TextAttributeCursor(List<TextAttribute> attributes) : _attributes = attributes {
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
    _maxEnd = _byEnd.isEmpty ? 0 : _end(_byEnd.last);
  }

  final List<TextAttribute> _attributes;

  // Indices of the attributes that can apply, sorted by start and by end offset.
  final List<int> _byStart = <int>[];
  late final List<int> _byEnd;

  // The largest end offset. Nothing at or after it can be touched.
  late final int _maxEnd;

  int _start(int index) => _attributes[index].range.start;
  int _end(int index) => _attributes[index].range.end;

  /// The current offset in the plain text of the tree, as in
  /// `InlineSpan.toPlainText(includeSemanticsLabels: false)`.
  int get offset => _offset;
  int _offset = 0;

  /// Whether every attribute ends at or before [offset].
  ///
  /// Nothing from here on can be touched. A span can return itself without
  /// moving the cursor and without visiting its children.
  bool get isDone => _offset >= _maxEnd;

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
      // Leave out attributes that ended inside content that was skipped.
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

  // The styles of [_active] merged in list order, so that a later one wins.
  TextStyle? get _style {
    if (!_activeStyleIsValid) {
      TextStyle? style;
      for (final int index in _active) {
        final TextStyle next = _attributes[index].style!;
        style = style == null ? next : style.mergeOverriding(next);
      }
      _activeStyle = style;
      _activeStyleIsValid = true;
    }
    return _activeStyle;
  }

  /// Moves [offset] forward by `length` without applying attributes.
  ///
  /// Use this for content that is never changed, such as a [PlaceholderSpan].
  void skip(int length) {
    assert(length >= 0);
    _offset += length;
  }

  /// Moves [offset] forward by `length`, and returns the runs of the text that
  /// was passed over.
  ///
  /// The runs are in order and cover all of the text. Their offsets are
  /// relative to the [offset] before the call. Where attributes overlap, their
  /// styles are merged in list order (a later one wins, see
  /// [TextAttribute.style]). Adjacent text whose merged style is equal is in
  /// one run.
  ///
  /// Returns null if no attribute covers any of the text.
  List<TextAttributeRun>? consume(int length) {
    assert(length >= 0);
    final int start = _offset;
    final int end = start + length;
    _offset = end;
    _moveTo(start);
    if (_active.isEmpty && _nextChange(end) == end) {
      return null;
    }
    final runs = <TextAttributeRun>[];
    var attributed = false;
    // The run being built: [runStart, offset) with [runStyle].
    var runStart = start;
    TextStyle? runStyle;
    var offset = start;
    while (offset < end) {
      _moveTo(offset);
      final TextStyle? style = _style;
      // Adjacent text with an equal merged style (for example under an
      // attribute that is fully shadowed by a later one) stays in one run, so
      // the tree only changes where the effective style changes.
      if (offset == start) {
        runStyle = style;
      } else if (style != runStyle) {
        runs.add(TextAttributeRun(runStart - start, offset - start, runStyle));
        runStart = offset;
        runStyle = style;
      }
      attributed = attributed || style != null;
      offset = _nextChange(end);
    }
    runs.add(TextAttributeRun(runStart - start, length, runStyle));
    return attributed ? runs : null;
  }
}
