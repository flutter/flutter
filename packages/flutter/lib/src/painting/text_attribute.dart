// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'inline_span.dart';
/// @docImport 'placeholder_span.dart';
/// @docImport 'text_span.dart';
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'text_style.dart';

/// An attribute applied to a range of plain text via
/// [InlineSpan.applyAttributes].
///
/// The [range] uses offsets into `InlineSpan.toPlainText(includeSemanticsLabels: false)`,
/// where each [PlaceholderSpan] is one code unit.
@immutable
final class TextAttribute {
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
  /// The [TextStyle.inherit] of the style is ignored, as it is for the style
  /// of a child [TextSpan]: a style with `inherit: false` does not drop the
  /// properties of an earlier attribute or of the text.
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
