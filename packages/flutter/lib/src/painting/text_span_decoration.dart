// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:collection';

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

class _Decorator {
  _Decorator(List<TextSpanDecoration> decorations) : _decorations = decorations {
    // The indices of the decorations that do something.
    final byStart = <int>[];
    final cuts = <int>{};
    for (var i = 0; i < decorations.length; i += 1) {
      final TextRange range = decorations[i].range;
      if (!range.isValid || !range.isNormalized || range.isCollapsed) {
        continue;
      }
      byStart.add(i);
      cuts.add(range.start);
      cuts.add(range.end);
    }
    _cuts = cuts.toList()..sort();
    if (byStart.isEmpty) {
      _active = const <List<int>>[];
      return;
    }
    final List<int> byEnd = byStart.toList();
    byStart.sort(
      (int a, int b) => decorations[a].range.start.compareTo(decorations[b].range.start),
    );
    byEnd.sort((int a, int b) => decorations[a].range.end.compareTo(decorations[b].range.end));

    // One sweep over the cuts. `active` holds the decorations that cover the
    // interval that starts at the current cut, in the order of the list.
    final active = SplayTreeSet<int>();
    var nextStart = 0;
    var nextEnd = 0;
    _active = List<List<int>>.generate(_cuts.length - 1, (int interval) {
      final int offset = _cuts[interval];
      while (nextEnd < byEnd.length && decorations[byEnd[nextEnd]].range.end <= offset) {
        active.remove(byEnd[nextEnd]);
        nextEnd += 1;
      }
      while (nextStart < byStart.length && decorations[byStart[nextStart]].range.start <= offset) {
        active.add(byStart[nextStart]);
        nextStart += 1;
      }
      return active.isEmpty ? const <int>[] : active.toList(growable: false);
    }, growable: false);
    _styles = List<TextStyle?>.filled(_active.length, null);
  }

  final List<TextSpanDecoration> _decorations;

  // The offsets at which a decoration starts or ends, sorted, without
  // duplicates.
  late final List<int> _cuts;

  // For the interval between _cuts[i] and _cuts[i + 1]: the indices of the
  // decorations that cover it, sorted.
  late final List<List<int>> _active;

  // The merged style of each interval. Computed when it is first needed.
  late final List<TextStyle?> _styles;

  bool get isEmpty => _active.isEmpty;

  // The offset in the plain text of the span that is visited next.
  int _offset = 0;

  // The index of the first cut that is greater than [offset].
  int _firstCutAfter(int offset) {
    var min = 0;
    int max = _cuts.length;
    while (min < max) {
      final int mid = min + ((max - min) >> 1);
      if (_cuts[mid] <= offset) {
        min = mid + 1;
      } else {
        max = mid;
      }
    }
    return min;
  }

  bool _isDecorated(int interval) {
    return interval >= 0 && interval < _active.length && _active[interval].isNotEmpty;
  }

  TextStyle? _merge(Iterable<int> decorations) {
    TextStyle? style;
    for (final index in decorations) {
      final TextStyle next = _decorations[index].style;
      style = style?.merge(next) ?? next;
    }
    return style;
  }

  // The style of the decorations that cover an interval, or null if there is
  // none.
  TextStyle? _styleOf(int interval) {
    if (!_isDecorated(interval)) {
      return null;
    }
    return _styles[interval] ??= _merge(_active[interval]);
  }

  // The style of all decorations that overlap a range that ends at `end`,
  // where `firstInterval` is the interval that contains the start of the
  // range.
  TextStyle? _styleOfRange(int firstInterval, int end) {
    final overlapping = SplayTreeSet<int>();
    for (
      var interval = firstInterval < 0 ? 0 : firstInterval;
      interval < _active.length && _cuts[interval] < end;
      interval += 1
    ) {
      overlapping.addAll(_active[interval]);
    }
    return _merge(overlapping);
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
    // The interval that contains the start of the next piece is always
    // `cutIndex - 1`.
    int cutIndex = _firstCutAfter(start);
    if (span.semanticsLabel != null || span.semanticsIdentifier != null) {
      // Not split: one piece with every decoration that overlaps it.
      final TextStyle? style = _styleOfRange(cutIndex - 1, end);
      return style == null ? null : <InlineSpan>[_piece(span, text, style)];
    }
    if ((cutIndex == _cuts.length || _cuts[cutIndex] >= end) && !_isDecorated(cutIndex - 1)) {
      return null;
    }
    final pieces = <InlineSpan>[];
    var decorated = false;
    var pieceStart = start;
    while (pieceStart < end) {
      final TextStyle? style = _styleOf(cutIndex - 1);
      var pieceEnd = end;
      if (cutIndex < _cuts.length && _cuts[cutIndex] < end) {
        pieceEnd = _cuts[cutIndex];
        cutIndex += 1;
        if (_isInsideSurrogatePair(text, pieceEnd - start)) {
          // A span that ends inside a surrogate pair is drawn as two broken
          // characters, so the cut moves to after the pair.
          pieceEnd += 1;
          while (cutIndex < _cuts.length && _cuts[cutIndex] <= pieceEnd) {
            cutIndex += 1;
          }
        }
      }
      decorated = decorated || style != null;
      pieces.add(_piece(span, text.substring(pieceStart - start, pieceEnd - start), style));
      pieceStart = pieceEnd;
    }
    // Not decorated: the only decorations in this text were inside one
    // surrogate pair.
    return decorated ? pieces : null;
  }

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
