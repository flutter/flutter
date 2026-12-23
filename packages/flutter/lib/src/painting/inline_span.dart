// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'dart:ui';
///
/// @docImport 'package:flutter/material.dart';
///
/// @docImport 'placeholder_span.dart';
library;

import 'dart:ui' as ui show ParagraphBuilder, StringAttribute;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';

import 'basic_types.dart';
import 'text_attribute.dart';
import 'text_painter.dart';
import 'text_scaler.dart';
import 'text_span.dart';
import 'text_style.dart';

// Examples can assume:
// late InlineSpan myInlineSpan;
// late TextStyle baseStyle;
// late TextStyle yellowBackground;

/// Mutable wrapper of an integer that can be passed by reference to track a
/// value across a recursive stack.
class Accumulator {
  /// [Accumulator] may be initialized with a specified value, otherwise, it will
  /// initialize to zero.
  Accumulator([this._value = 0]);

  /// The integer stored in this [Accumulator].
  int get value => _value;
  int _value;

  /// Increases the [value] by the `addend`.
  void increment(int addend) {
    assert(addend >= 0);
    _value += addend;
  }
}

/// Called on each span as [InlineSpan.visitChildren] walks the [InlineSpan] tree.
///
/// Returns true when the walk should continue, and false to stop visiting further
/// [InlineSpan]s.
typedef InlineSpanVisitor = bool Function(InlineSpan span);

/// The textual and semantic label information for an [InlineSpan].
///
/// For [PlaceholderSpan]s, [InlineSpanSemanticsInformation.placeholder] is used by default.
///
/// See also:
///
///  * [InlineSpan.getSemanticsInformation]
@immutable
class InlineSpanSemanticsInformation {
  /// Constructs an object that holds the text and semantics label values of an
  /// [InlineSpan].
  ///
  /// Use [InlineSpanSemanticsInformation.placeholder] instead of directly setting
  /// [isPlaceholder].
  const InlineSpanSemanticsInformation(
    this.text, {
    this.isPlaceholder = false,
    this.semanticsLabel,
    this.semanticsIdentifier,
    this.stringAttributes = const <ui.StringAttribute>[],
    this.recognizer,
  }) : assert(!isPlaceholder || (text == '\uFFFC' && semanticsLabel == null && recognizer == null)),
       requiresOwnNode = isPlaceholder || recognizer != null || semanticsIdentifier != null;

  /// The text info for a [PlaceholderSpan].
  static const InlineSpanSemanticsInformation placeholder = InlineSpanSemanticsInformation(
    '\uFFFC',
    isPlaceholder: true,
  );

  /// The text value, if any. For [PlaceholderSpan]s, this will be the unicode
  /// placeholder value.
  final String text;

  /// The semanticsLabel, if any.
  final String? semanticsLabel;

  /// The semanticsIdentifier, if any.
  final String? semanticsIdentifier;

  /// The gesture recognizer, if any, for this span.
  final GestureRecognizer? recognizer;

  /// Whether this is for a placeholder span.
  final bool isPlaceholder;

  /// True if this configuration should get its own semantics node.
  ///
  /// This will be the case if the [recognizer] is not null, or if
  /// [isPlaceholder] is true, or if [semanticsIdentifier] has a value.
  final bool requiresOwnNode;

  /// The string attributes attached to this semantics information
  final List<ui.StringAttribute> stringAttributes;

  @override
  bool operator ==(Object other) {
    return other is InlineSpanSemanticsInformation &&
        other.text == text &&
        other.semanticsLabel == semanticsLabel &&
        other.semanticsIdentifier == semanticsIdentifier &&
        other.recognizer == recognizer &&
        other.isPlaceholder == isPlaceholder &&
        listEquals<ui.StringAttribute>(other.stringAttributes, stringAttributes);
  }

  @override
  int get hashCode =>
      Object.hash(text, semanticsLabel, semanticsIdentifier, recognizer, isPlaceholder);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'InlineSpanSemanticsInformation')}{text: $text, semanticsLabel: $semanticsLabel, semanticsIdentifier: $semanticsIdentifier, recognizer: $recognizer}';
}

/// Combines _semanticsInfo entries where permissible.
///
/// Consecutive inline spans can be combined if their
/// [InlineSpanSemanticsInformation.requiresOwnNode] return false.
List<InlineSpanSemanticsInformation> combineSemanticsInfo(
  List<InlineSpanSemanticsInformation> infoList,
) {
  final combined = <InlineSpanSemanticsInformation>[];
  var workingText = '';
  var workingLabel = '';
  var workingAttributes = <ui.StringAttribute>[];
  for (final info in infoList) {
    if (info.requiresOwnNode) {
      combined.add(
        InlineSpanSemanticsInformation(
          workingText,
          semanticsLabel: workingLabel,
          stringAttributes: workingAttributes,
        ),
      );
      workingText = '';
      workingLabel = '';
      workingAttributes = <ui.StringAttribute>[];
      combined.add(info);
    } else {
      workingText += info.text;
      final String effectiveLabel = info.semanticsLabel ?? info.text;
      for (final ui.StringAttribute infoAttribute in info.stringAttributes) {
        workingAttributes.add(
          infoAttribute.copy(
            range: TextRange(
              start: infoAttribute.range.start + workingLabel.length,
              end: infoAttribute.range.end + workingLabel.length,
            ),
          ),
        );
      }
      workingLabel += effectiveLabel;
    }
  }
  combined.add(
    InlineSpanSemanticsInformation(
      workingText,
      semanticsLabel: workingLabel,
      stringAttributes: workingAttributes,
    ),
  );
  return combined;
}

/// An immutable span of inline content which forms part of a paragraph.
///
///  * The subclass [TextSpan] specifies text and may contain child [InlineSpan]s.
///  * The subclass [PlaceholderSpan] represents a placeholder that may be
///    filled with non-text content. [PlaceholderSpan] itself defines a
///    [PlaceholderAlignment] and a [TextBaseline]. To be useful,
///    [PlaceholderSpan] must be extended to define content. An instance of
///    this is the [WidgetSpan] class in the widgets library.
///  * The subclass [WidgetSpan] specifies embedded inline widgets.
///
/// {@tool snippet}
///
/// This example shows a tree of [InlineSpan]s that make a query asking for a
/// name with a [TextField] embedded inline.
///
/// ```dart
/// Text.rich(
///   TextSpan(
///     text: 'My name is ',
///     style: const TextStyle(color: Colors.black),
///     children: <InlineSpan>[
///       WidgetSpan(
///         alignment: PlaceholderAlignment.baseline,
///         baseline: TextBaseline.alphabetic,
///         child: ConstrainedBox(
///           constraints: const BoxConstraints(maxWidth: 100),
///           child: const TextField(),
///         )
///       ),
///       const TextSpan(
///         text: '.',
///       ),
///     ],
///   ),
/// )
/// ```
/// {@end-tool}
///
/// See also:
///
///  * [Text], a widget for showing uniformly-styled text.
///  * [RichText], a widget for finer control of text rendering.
///  * [TextPainter], a class for painting [InlineSpan] objects on a [Canvas].
@immutable
abstract class InlineSpan extends DiagnosticableTree {
  /// Creates an [InlineSpan] with the given values.
  const InlineSpan({this.style});

  /// The [TextStyle] to apply to this span.
  ///
  /// The [style] is also applied to any child spans when this is an instance
  /// of [TextSpan].
  final TextStyle? style;

  /// Apply the properties of this object to the given [ParagraphBuilder], from
  /// which a [Paragraph] can be obtained.
  ///
  /// The `textScaler` parameter specifies a [TextScaler] that the text and
  /// placeholders will be scaled by. The scaling is performed before layout,
  /// so the text will be laid out with the scaled glyphs and placeholders.
  ///
  /// The `dimensions` parameter specifies the sizes of the placeholders.
  /// Each [PlaceholderSpan] must be paired with a [PlaceholderDimensions]
  /// in the same order as defined in the [InlineSpan] tree.
  ///
  /// [Paragraph] objects can be drawn on [Canvas] objects.
  void build(
    ui.ParagraphBuilder builder, {
    TextScaler textScaler = TextScaler.noScaling,
    List<PlaceholderDimensions>? dimensions,
  });

  /// Walks this [InlineSpan] and any descendants in pre-order and calls `visitor`
  /// for each span that has content.
  ///
  /// When `visitor` returns true, the walk will continue. When `visitor` returns
  /// false, then the walk will end.
  ///
  /// See also:
  ///
  ///  * [visitDirectChildren], which preforms `build`-order traversal on the
  ///    immediate children of this [InlineSpan], regardless of whether they
  ///    have content.
  bool visitChildren(InlineSpanVisitor visitor);

  /// Calls `visitor` for each immediate child of this [InlineSpan].
  ///
  /// The immediate children are visited in the same order they are added to
  /// a [ui.ParagraphBuilder] in the [build] method, which is also the logical
  /// order of the child [InlineSpan]s in the text.
  ///
  /// The traversal stops when all immediate children are visited, or when the
  /// `visitor` callback returns `false` on an immediate child. This method
  /// itself returns a `bool` indicating whether the visitor callback returned
  /// `true` on all immediate children.
  ///
  /// See also:
  ///
  ///  * [visitChildren], which performs preorder traversal on this [InlineSpan]
  ///    if it has content, and all its descendants with content.
  bool visitDirectChildren(InlineSpanVisitor visitor);

  /// Returns the [InlineSpan] that contains the given position in the text.
  InlineSpan? getSpanForPosition(TextPosition position) {
    assert(debugAssertIsValid());
    final offset = Accumulator();
    InlineSpan? result;
    visitChildren((InlineSpan span) {
      result = span.getSpanForPositionVisitor(position, offset);
      return result == null;
    });
    return result;
  }

  /// Performs the check at each [InlineSpan] for if the `position` falls within the range
  /// of the span and returns the span if it does.
  ///
  /// The `offset` parameter tracks the current index offset in the text buffer formed
  /// if the contents of the [InlineSpan] tree were concatenated together starting
  /// from the root [InlineSpan].
  ///
  /// This method should not be directly called. Use [getSpanForPosition] instead.
  @protected
  InlineSpan? getSpanForPositionVisitor(TextPosition position, Accumulator offset);

  /// Flattens the [InlineSpan] tree into a single string.
  ///
  /// Styles are not honored in this process. If `includeSemanticsLabels` is
  /// true, then the text returned will include the [TextSpan.semanticsLabel]s
  /// instead of the text contents for [TextSpan]s.
  ///
  /// When `includePlaceholders` is true, [PlaceholderSpan]s in the tree will be
  /// represented as a 0xFFFC 'object replacement character'.
  String toPlainText({bool includeSemanticsLabels = true, bool includePlaceholders = true}) {
    final buffer = StringBuffer();
    computeToPlainText(
      buffer,
      includeSemanticsLabels: includeSemanticsLabels,
      includePlaceholders: includePlaceholders,
    );
    return buffer.toString();
  }

  /// Flattens the [InlineSpan] tree to a list of
  /// [InlineSpanSemanticsInformation] objects.
  ///
  /// [PlaceholderSpan]s in the tree will be represented with a
  /// [InlineSpanSemanticsInformation.placeholder] value.
  List<InlineSpanSemanticsInformation> getSemanticsInformation() {
    final collector = <InlineSpanSemanticsInformation>[];
    computeSemanticsInformation(collector);
    return collector;
  }

  /// Walks the [InlineSpan] tree and accumulates a list of
  /// [InlineSpanSemanticsInformation] objects.
  ///
  /// This method should not be directly called. Use
  /// [getSemanticsInformation] instead.
  ///
  /// [PlaceholderSpan]s in the tree will be represented with a
  /// [InlineSpanSemanticsInformation.placeholder] value.
  @protected
  void computeSemanticsInformation(List<InlineSpanSemanticsInformation> collector);

  /// Walks the [InlineSpan] tree and writes the plain text representation to `buffer`.
  ///
  /// This method should not be directly called. Use [toPlainText] instead.
  ///
  /// Styles are not honored in this process. If `includeSemanticsLabels` is
  /// true, then the text returned will include the [TextSpan.semanticsLabel]s
  /// instead of the text contents for [TextSpan]s.
  ///
  /// When `includePlaceholders` is true, [PlaceholderSpan]s in the tree will be
  /// represented as a 0xFFFC 'object replacement character'.
  ///
  /// The plain-text representation of this [InlineSpan] is written into the `buffer`.
  /// This method will then recursively call [computeToPlainText] on its children
  /// [InlineSpan]s if available.
  @protected
  void computeToPlainText(
    StringBuffer buffer, {
    bool includeSemanticsLabels = true,
    bool includePlaceholders = true,
  });

  /// Returns the UTF-16 code unit at the given `index` in the flattened string.
  ///
  /// This only accounts for the [TextSpan.text] values and ignores [PlaceholderSpan]s.
  ///
  /// Returns null if the `index` is out of bounds.
  int? codeUnitAt(int index) {
    if (index < 0) {
      return null;
    }
    final offset = Accumulator();
    int? result;
    visitChildren((InlineSpan span) {
      result = span.codeUnitAtVisitor(index, offset);
      return result == null;
    });
    return result;
  }

  /// Performs the check at each [InlineSpan] for if the `index` falls within the range
  /// of the span and returns the corresponding code unit. Returns null otherwise.
  ///
  /// The `offset` parameter tracks the current index offset in the text buffer formed
  /// if the contents of the [InlineSpan] tree were concatenated together starting
  /// from the root [InlineSpan].
  ///
  /// This method should not be directly called. Use [codeUnitAt] instead.
  @protected
  int? codeUnitAtVisitor(int index, Accumulator offset);

  /// Applies `attributes` to this span and returns the resulting [InlineSpan]
  /// tree.
  ///
  /// [TextAttribute.range] offsets are in
  /// `toPlainText(includeSemanticsLabels: false)`, and the result has the same
  /// plain text. Overlapping attributes merge in list order (later wins, see
  /// [TextAttribute.style]).
  ///
  /// Each span in the tree decides how the attributes apply to itself, in its
  /// [applyAttributesVisitor]. By default a span is returned unchanged.
  ///
  /// For [TextSpan]s, tree structure and style inheritance are preserved: a
  /// touched [TextSpan] becomes a textless parent whose children are its text
  /// pieces followed by its original children. Adjacent text whose merged
  /// style is equal stays in one piece. Untouched spans (with untouched
  /// descendants) are kept by identity; if nothing is touched, this span is
  /// returned unchanged.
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
  ///   Rebuilt spans and pieces are plain [TextSpan]s, even for subclasses. A
  ///   subclass that has to keep its type overrides [applyAttributesVisitor].
  /// - Spans with [TextSpan.recognizer], [TextSpan.onEnter], [TextSpan.onExit],
  ///   [TextSpan.semanticsLabel], or [TextSpan.semanticsIdentifier] are currently
  ///   skipped (left unchanged) because [TextSpan] does not yet support these
  ///   properties on a parent span for its children; see
  ///   https://github.com/flutter/flutter/issues/197907 and
  ///   https://github.com/flutter/flutter/issues/197960.
  /// - Ranges must not start or end inside a UTF-16 surrogate pair. Such a
  ///   range fails an assertion in debug mode. It is not repaired: a span
  ///   that starts or ends inside a pair has a lone surrogate.
  /// - [PlaceholderSpan]s are never changed.
  InlineSpan applyAttributes(List<TextAttribute> attributes) {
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
      final String text = toPlainText(includeSemanticsLabels: false);
      for (final attribute in attributes) {
        for (final offset in <int>[attribute.range.start, attribute.range.end]) {
          if (_isInsideSurrogatePair(text, offset)) {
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
    final cursor = TextAttributeCursor(attributes);
    return cursor.isDone ? this : applyAttributesVisitor(cursor);
  }

  static bool _isInsideSurrogatePair(String text, int index) {
    return index > 0 &&
        index < text.length &&
        (text.codeUnitAt(index) & 0xFC00) == 0xDC00 &&
        (text.codeUnitAt(index - 1) & 0xFC00) == 0xD800;
  }

  /// Applies the attributes of `cursor` to this span and returns the result,
  /// or this span if nothing changes.
  ///
  /// The `cursor` tracks the current offset in the text buffer formed if the
  /// contents of the [InlineSpan] tree were concatenated together starting
  /// from the root [InlineSpan], as in
  /// `toPlainText(includeSemanticsLabels: false)`, and the attributes that
  /// apply there.
  ///
  /// An implementation moves the cursor over its own content, with
  /// [TextAttributeCursor.consume] to get the styles for it or with
  /// [TextAttributeCursor.skip] to leave it as it is, and then calls
  /// [applyAttributesVisitor] on its children in order. It can do neither
  /// once [TextAttributeCursor.isDone] is true, because nothing later in the
  /// tree can be touched.
  ///
  /// The default implementation returns this span unchanged, and skips the
  /// length of its plain text. Override it in a subclass that can show
  /// attributes, to return a span of the same type.
  ///
  /// This method should not be directly called. Use [applyAttributes] instead.
  @protected
  InlineSpan applyAttributesVisitor(TextAttributeCursor cursor) {
    cursor.skip(toPlainText(includeSemanticsLabels: false).length);
    return this;
  }

  /// In debug mode, throws an exception if the object is not in a
  /// valid configuration. Otherwise, returns true.
  ///
  /// This is intended to be used as follows:
  ///
  /// ```dart
  /// assert(myInlineSpan.debugAssertIsValid());
  /// ```
  bool debugAssertIsValid() => true;

  /// Describe the difference between this span and another, in terms of
  /// how much damage it will make to the rendering. The comparison is deep.
  ///
  /// Comparing [InlineSpan] objects of different types, for example, comparing
  /// a [TextSpan] to a [WidgetSpan], always results in [RenderComparison.layout].
  ///
  /// See also:
  ///
  ///  * [TextStyle.compareTo], which does the same thing for [TextStyle]s.
  RenderComparison compareTo(InlineSpan other);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is InlineSpan && other.style == style;
  }

  @override
  int get hashCode => style.hashCode;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.defaultDiagnosticsTreeStyle = DiagnosticsTreeStyle.whitespace;
    style?.debugFillProperties(properties);
  }
}
