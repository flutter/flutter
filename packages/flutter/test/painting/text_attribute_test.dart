// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui show LocaleStringAttribute, ParagraphBuilder, SpellOutStringAttribute;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const TextStyle _yellow = TextStyle(backgroundColor: Color(0xFFFFFF00));
const TextStyle _red = TextStyle(color: Color(0xFFFF0000));

TextAttribute _style(int start, int end, TextStyle style) {
  return TextAttribute(
    range: TextRange(start: start, end: end),
    style: style,
  );
}

/// The leaf pieces of a tree, as (text, effective style) in order.
List<(String, TextStyle?)> _leaves(InlineSpan root) {
  final result = <(String, TextStyle?)>[];
  void visit(InlineSpan span, TextStyle? inherited) {
    if (span is TextSpan) {
      final TextStyle? style = inherited?.merge(span.style) ?? span.style;
      if (span.text != null) {
        result.add((span.text!, style));
      }
      span.children?.forEach((InlineSpan child) => visit(child, style));
    } else {
      result.add(('\uFFFC', inherited));
    }
  }

  visit(root, null);
  return result;
}

class _TaggedSpan extends TextSpan {
  const _TaggedSpan({super.text});
}

/// An [InlineSpan] that is neither a [TextSpan] nor a [PlaceholderSpan].
class _CustomSpan extends InlineSpan {
  const _CustomSpan(this.text, {super.style});

  final String text;

  @override
  void build(
    ui.ParagraphBuilder builder, {
    TextScaler textScaler = TextScaler.noScaling,
    List<PlaceholderDimensions>? dimensions,
  }) {
    builder.addText(text);
  }

  @override
  bool visitChildren(InlineSpanVisitor visitor) => visitor(this);

  @override
  bool visitDirectChildren(InlineSpanVisitor visitor) => true;

  @override
  InlineSpan? getSpanForPositionVisitor(TextPosition position, Accumulator offset) {
    final int end = offset.value + text.length;
    if (position.offset >= offset.value && position.offset < end) {
      return this;
    }
    offset.increment(text.length);
    return null;
  }

  @override
  void computeToPlainText(
    StringBuffer buffer, {
    bool includeSemanticsLabels = true,
    bool includePlaceholders = true,
  }) {
    buffer.write(text);
  }

  @override
  int? codeUnitAtVisitor(int index, Accumulator offset) {
    final int localOffset = index - offset.value;
    offset.increment(text.length);
    return localOffset >= 0 && localOffset < text.length ? text.codeUnitAt(localOffset) : null;
  }

  @override
  void computeSemanticsInformation(List<InlineSpanSemanticsInformation> collector) {
    collector.add(InlineSpanSemanticsInformation(text));
  }

  @override
  RenderComparison compareTo(InlineSpan other) {
    return other is _CustomSpan && other.text == text
        ? RenderComparison.identical
        : RenderComparison.layout;
  }
}

/// A custom span that applies attributes to itself, and keeps its type and
/// its [tag].
///
/// It is one unit: an attribute that covers any of its text styles all of it.
class _AttributedCustomSpan extends _CustomSpan {
  const _AttributedCustomSpan(super.text, {required this.tag, super.style});

  final String tag;

  @override
  InlineSpan applyAttributesVisitor(TextAttributeCursor cursor) {
    final List<TextAttributeRun>? runs = cursor.consume(text.length);
    if (runs == null) {
      return this;
    }
    TextStyle? newStyle = style;
    for (final TextAttributeRun run in runs) {
      newStyle = newStyle?.mergeOverriding(run.style) ?? run.style;
    }
    return _AttributedCustomSpan(text, tag: tag, style: newStyle);
  }
}

void main() {
  test('TextAttribute equality', () {
    expect(_style(1, 2, _yellow), _style(1, 2, _yellow));
    expect(_style(1, 2, _yellow).hashCode, _style(1, 2, _yellow).hashCode);
    expect(_style(1, 2, _yellow), isNot(_style(1, 3, _yellow)));
    expect(_style(1, 2, _yellow), isNot(_style(1, 2, _red)));
    expect(
      const TextAttribute(range: TextRange(start: 1, end: 2)),
      const TextAttribute(range: TextRange(start: 1, end: 2)),
    );
    expect(_style(1, 2, _yellow), isNot(const TextAttribute(range: TextRange(start: 1, end: 2))));
  });

  test('TextAttributeCursor skips and consumes text in order', () {
    final cursor = TextAttributeCursor(<TextAttribute>[
      _style(2, 6, _yellow),
      _style(4, 12, _red),
      // These two can never apply.
      _style(20, 20, _yellow),
      const TextAttribute(range: TextRange(start: 30, end: 40)),
    ]);
    expect(cursor.offset, 0);
    expect(cursor.isDone, isFalse);

    // Nothing covers the first two code units.
    expect(cursor.consume(2), isNull);
    expect(cursor.offset, 2);

    // The offsets of the runs are relative to where the text started, and the
    // later attribute wins where the two overlap.
    final List<TextAttributeRun> runs = cursor.consume(6)!;
    expect(cursor.offset, 8);
    expect(
      <(int, int, TextStyle?)>[for (final run in runs) (run.start, run.end, run.style)],
      <(int, int, TextStyle?)>[
        (0, 2, _yellow),
        (2, 4, _yellow.mergeOverriding(_red)),
        (4, 6, _red),
      ],
    );

    // Skipped content is not styled, and the cursor is done at the end of the
    // last attribute that can apply.
    cursor.skip(3);
    expect(cursor.offset, 11);
    expect(cursor.isDone, isFalse);
    final List<TextAttributeRun> last = cursor.consume(4)!;
    expect(
      <(int, int, TextStyle?)>[for (final run in last) (run.start, run.end, run.style)],
      <(int, int, TextStyle?)>[(0, 1, _red), (1, 4, null)],
    );
    expect(cursor.isDone, isTrue);

    // A cursor without an attribute that can apply is done from the start.
    expect(TextAttributeCursor(const <TextAttribute>[]).isDone, isTrue);
    expect(TextAttributeCursor(<TextAttribute>[_style(3, 3, _yellow)]).isDone, isTrue);
  });

  test('returns the same span when there is nothing to do', () {
    const span = TextSpan(text: 'hello world');
    expect(span.applyAttributes(const <TextAttribute>[]), same(span));
    // An attribute outside of the text.
    expect(span.applyAttributes(<TextAttribute>[_style(50, 60, _yellow)]), same(span));
    // A collapsed range.
    expect(span.applyAttributes(<TextAttribute>[_style(3, 3, _yellow)]), same(span));
    // An attribute without a style.
    expect(
      span.applyAttributes(const <TextAttribute>[
        TextAttribute(range: TextRange(start: 0, end: 5)),
      ]),
      same(span),
    );
  });

  test('a range that is not valid or not normalized fails an assertion', () {
    const span = TextSpan(text: 'hello world');
    expect(
      () => span.applyAttributes(const <TextAttribute>[
        TextAttribute(range: TextRange.empty, style: _yellow),
      ]),
      throwsA(
        isFlutterError.having(
          (FlutterError error) => error.message,
          'message',
          contains('has a range that is not valid'),
        ),
      ),
    );
    // The start is after the end.
    expect(() => span.applyAttributes(<TextAttribute>[_style(5, 2, _yellow)]), throwsFlutterError);
  });

  test('splits a span around a range and keeps the plain text', () {
    const span = TextSpan(text: 'hello world', style: TextStyle(fontSize: 20));
    final InlineSpan result = span.applyAttributes(<TextAttribute>[_style(6, 11, _yellow)]);
    expect(result.toPlainText(), 'hello world');
    expect(_leaves(result), <(String, TextStyle?)>[
      ('hello ', const TextStyle(fontSize: 20)),
      ('world', const TextStyle(fontSize: 20, backgroundColor: Color(0xFFFFFF00))),
    ]);
  });

  test('a range that covers the whole text, and one that goes past the end', () {
    const span = TextSpan(text: 'hello');
    expect(
      _leaves(span.applyAttributes(<TextAttribute>[_style(0, 5, _yellow)])),
      <(String, TextStyle?)>[('hello', _yellow)],
    );
    expect(
      _leaves(span.applyAttributes(<TextAttribute>[_style(3, 50, _yellow)])),
      <(String, TextStyle?)>[('hel', null), ('lo', _yellow)],
    );
  });

  test('a later attribute wins where two overlap', () {
    const span = TextSpan(text: '0123456789');
    final InlineSpan result = span.applyAttributes(<TextAttribute>[
      _style(0, 6, const TextStyle(color: Color(0xFF00FF00), fontSize: 10)),
      _style(4, 8, _red),
    ]);
    expect(_leaves(result), <(String, TextStyle?)>[
      ('0123', const TextStyle(color: Color(0xFF00FF00), fontSize: 10)),
      ('45', const TextStyle(color: Color(0xFFFF0000), fontSize: 10)),
      ('67', _red),
      ('89', null),
    ]);
  });

  test('a later color wins over an earlier Paint, and a later Paint over an earlier color', () {
    final background = Paint()..color = const Color(0xFF00FF00);
    final foreground = Paint()..color = const Color(0xFF0000FF);
    const yellow = Color(0xFFFFFF00);
    const red = Color(0xFFFF0000);
    const span = TextSpan(text: 'hello');

    // The earlier attribute has the paints, the later one the colors.
    // TextStyle.merge alone would keep the paints.
    InlineSpan result = span.applyAttributes(<TextAttribute>[
      _style(0, 5, TextStyle(background: background, foreground: foreground)),
      _style(0, 5, const TextStyle(backgroundColor: yellow, color: red)),
    ]);
    expect(_leaves(result).single.$2, const TextStyle(backgroundColor: yellow, color: red));

    // Only one of the two pairs meets. The other Paint stays.
    result = span.applyAttributes(<TextAttribute>[
      _style(0, 5, TextStyle(background: background, foreground: foreground)),
      _style(0, 5, const TextStyle(color: red)),
    ]);
    expect(_leaves(result).single.$2, TextStyle(background: background, color: red));

    // The other way around.
    result = span.applyAttributes(<TextAttribute>[
      _style(0, 5, const TextStyle(backgroundColor: yellow, color: red)),
      _style(0, 5, TextStyle(background: background, foreground: foreground)),
    ]);
    expect(_leaves(result).single.$2, TextStyle(background: background, foreground: foreground));

    // Two paints.
    final laterBackground = Paint()..color = const Color(0xFF00FFFF);
    result = span.applyAttributes(<TextAttribute>[
      _style(0, 5, TextStyle(background: background)),
      _style(0, 5, TextStyle(background: laterBackground)),
    ]);
    expect(_leaves(result).single.$2!.background, same(laterBackground));

    // Three attributes: the last one that sets the background wins.
    result = span.applyAttributes(<TextAttribute>[
      _style(0, 5, const TextStyle(backgroundColor: yellow)),
      _style(0, 5, TextStyle(background: background)),
      _style(0, 5, const TextStyle(backgroundColor: red)),
    ]);
    expect(_leaves(result).single.$2, const TextStyle(backgroundColor: red));
  });

  test('dropping an earlier Paint keeps every other property of the earlier style', () {
    final foreground = Paint()..color = const Color(0xFF0000FF);
    final background = Paint()..color = const Color(0xFF00FF00);
    const red = Color(0xFFFF0000);
    const yellow = Color(0xFFFFFF00);
    // Every property of TextStyle but color and backgroundColor.
    final earlier = TextStyle(
      inherit: false,
      fontSize: 21,
      fontWeight: FontWeight.w700,
      fontStyle: FontStyle.italic,
      letterSpacing: 2,
      wordSpacing: 3,
      textBaseline: TextBaseline.ideographic,
      height: 1.5,
      leadingDistribution: TextLeadingDistribution.even,
      locale: const Locale('de', 'CH'),
      foreground: foreground,
      background: background,
      shadows: const <Shadow>[Shadow(blurRadius: 4)],
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      fontVariations: const <FontVariation>[FontVariation('wght', 600)],
      decoration: TextDecoration.underline,
      decorationColor: const Color(0xFF123456),
      decorationStyle: TextDecorationStyle.wavy,
      decorationThickness: 2,
      debugLabel: 'earlier',
      fontFamily: 'Family',
      fontFamilyFallback: const <String>['Fallback'],
      package: 'pkg',
      overflow: TextOverflow.ellipsis,
    );
    final InlineSpan result = const TextSpan(text: 'hello').applyAttributes(<TextAttribute>[
      _style(0, 5, earlier),
      _style(0, 5, const TextStyle(color: red, backgroundColor: yellow)),
    ]);
    final TextStyle style = _leaves(result).single.$2!;
    expect(style.foreground, isNull);
    expect(style.background, isNull);
    expect(style.color, red);
    expect(style.backgroundColor, yellow);
    // The same as the earlier style without its paints, in what is laid out
    // and painted.
    const expected = TextStyle(
      inherit: false,
      color: red,
      backgroundColor: yellow,
      fontSize: 21,
      fontWeight: FontWeight.w700,
      fontStyle: FontStyle.italic,
      letterSpacing: 2,
      wordSpacing: 3,
      textBaseline: TextBaseline.ideographic,
      height: 1.5,
      leadingDistribution: TextLeadingDistribution.even,
      locale: Locale('de', 'CH'),
      shadows: <Shadow>[Shadow(blurRadius: 4)],
      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      fontVariations: <FontVariation>[FontVariation('wght', 600)],
      decoration: TextDecoration.underline,
      decorationColor: Color(0xFF123456),
      decorationStyle: TextDecorationStyle.wavy,
      decorationThickness: 2,
      fontFamily: 'Family',
      fontFamilyFallback: <String>['Fallback'],
      package: 'pkg',
      overflow: TextOverflow.ellipsis,
    );
    expect(style.compareTo(expected), RenderComparison.identical);
    expect(style, expected);
    expect(style.fontFamily, 'packages/pkg/Family');
    expect(style.fontFamilyFallback, <String>['packages/pkg/Fallback']);
    expect(style.getTextStyle().toString(), expected.getTextStyle().toString());
  });

  test('dropping an earlier Paint keeps the package of the earlier style', () {
    const red = Color(0xFFFF0000);
    final earlier = TextStyle(
      foreground: Paint(),
      fontFamily: 'Family1',
      fontFamilyFallback: const <String>['Fallback1'],
      package: 'pkg1',
    );
    TextStyle merged(TextStyle later) {
      final InlineSpan result = const TextSpan(text: 'hello')
          .applyAttributes(<TextAttribute>[_style(0, 5, earlier), _style(0, 5, later)]);
      return _leaves(result).single.$2!;
    }

    // A later font family without a package is in the package of the earlier style.
    TextStyle style = merged(const TextStyle(color: red, fontFamily: 'Other'));
    expect(style.foreground, isNull);
    expect(style.fontFamily, 'packages/pkg1/Other');
    expect(style.fontFamilyFallback, <String>['packages/pkg1/Fallback1']);

    // A later package replaces the earlier one, and is not added a second time.
    style = merged(const TextStyle(color: red, fontFamily: 'Family2', package: 'pkg2'));
    expect(style.foreground, isNull);
    expect(style.fontFamily, 'packages/pkg2/Family2');
    expect(style.fontFamilyFallback, <String>['packages/pkg2/Fallback1']);
  });

  test('the order of the list decides, not the order of the ranges', () {
    const span = TextSpan(text: '0123456789');
    const green = TextStyle(color: Color(0xFF00FF00));
    // The later attribute starts first and contains the earlier one.
    final InlineSpan result = span.applyAttributes(<TextAttribute>[
      _style(4, 6, green),
      _style(2, 8, _red),
    ]);
    expect(_leaves(result), <(String, TextStyle?)>[('01', null), ('234567', _red), ('89', null)]);
    final InlineSpan swapped = span.applyAttributes(<TextAttribute>[
      _style(2, 8, _red),
      _style(4, 6, green),
    ]);
    expect(_leaves(swapped), <(String, TextStyle?)>[
      ('01', null),
      ('23', _red),
      ('45', green),
      ('67', _red),
      ('89', null),
    ]);
  });

  test('adjacent text with an equal merged style stays in one piece', () {
    const span = TextSpan(text: '0123456789');
    const green = TextStyle(color: Color(0xFF00FF00));
    // Two ranges that touch and have the same style.
    final InlineSpan adjacent = span.applyAttributes(<TextAttribute>[
      _style(2, 5, _red),
      _style(5, 8, _red),
    ]);
    expect((adjacent as TextSpan).children, hasLength(3));
    expect(_leaves(adjacent), <(String, TextStyle?)>[('01', null), ('234567', _red), ('89', null)]);

    // An attribute that a later one fully shadows does not split the text, so
    // moving it changes nothing.
    final InlineSpan shadowed = span.applyAttributes(<TextAttribute>[
      _style(3, 5, green),
      _style(2, 8, _red),
    ]);
    final InlineSpan shadowedMoved = span.applyAttributes(<TextAttribute>[
      _style(4, 6, green),
      _style(2, 8, _red),
    ]);
    expect((shadowed as TextSpan).children, hasLength(3));
    expect(shadowed, adjacent);
    expect(shadowed.compareTo(shadowedMoved), RenderComparison.identical);

    // Text without a style on both sides of a range that does nothing.
    expect(
      _leaves(
        span.applyAttributes(<TextAttribute>[
          _style(0, 2, _red),
          const TextAttribute(range: TextRange(start: 4, end: 6)),
        ]),
      ),
      <(String, TextStyle?)>[('01', _red), ('23456789', null)],
    );
  });

  test('spans after the last attribute are kept by identity', () {
    const first = TextSpan(text: 'hello ');
    const nested = TextSpan(
      text: 'big ',
      children: <InlineSpan>[
        TextSpan(text: 'wide '),
        WidgetSpan(child: SizedBox()),
      ],
    );
    const last = TextSpan(text: 'world');
    const span = TextSpan(children: <InlineSpan>[first, nested, last]);
    final result = span.applyAttributes(<TextAttribute>[_style(0, 5, _yellow)]) as TextSpan;
    expect(result.toPlainText(), span.toPlainText());
    expect(result.children, hasLength(3));
    expect(result.children![1], same(nested));
    expect(result.children![2], same(last));
    expect(_leaves(result), <(String, TextStyle?)>[
      ('hello', _yellow),
      (' ', null),
      ('big ', null),
      ('wide ', null),
      ('\uFFFC', null),
      ('world', null),
    ]);
  });

  test('many attributes over many spans', () {
    // 200 spans of 10 characters. Every third character has an attribute.
    final span = TextSpan(
      children: <InlineSpan>[for (var i = 0; i < 200; i += 1) const TextSpan(text: '0123456789')],
    );
    final InlineSpan result = span.applyAttributes(<TextAttribute>[
      for (var offset = 0; offset < 2000; offset += 3) _style(offset, offset + 1, _yellow),
    ]);
    final List<(String, TextStyle?)> leaves = _leaves(result);
    expect(result.toPlainText(), span.toPlainText());
    var offset = 0;
    for (final (String text, TextStyle? style) in leaves) {
      for (var i = 0; i < text.length; i += 1) {
        expect(style, (offset + i) % 3 == 0 ? _yellow : null, reason: 'offset ${offset + i}');
      }
      offset += text.length;
    }
    expect(offset, 2000);
  });

  test('many overlapping attributes: each character has the styles that cover it', () {
    // 100 spans of 10 characters, and 400 attributes of different lengths
    // that overlap each other, in no order. The expected style of a character
    // is computed here without the merge: every attribute that covers it, in
    // the order of the list.
    final span = TextSpan(
      children: <InlineSpan>[for (var i = 0; i < 100; i += 1) const TextSpan(text: '0123456789')],
    );
    final attributes = <TextAttribute>[
      for (var i = 0; i < 400; i += 1)
        _style(
          (i * 37) % 1000,
          (i * 37) % 1000 + 1 + (i * 13) % 40,
          i.isEven
              ? TextStyle(backgroundColor: Color(0xFF000000 + i))
              : TextStyle(color: Color(0xFF000000 + i)),
        ),
    ];
    final InlineSpan result = span.applyAttributes(attributes);
    expect(result.toPlainText(), span.toPlainText());
    var offset = 0;
    for (final (String text, TextStyle? style) in _leaves(result)) {
      for (var i = 0; i < text.length; i += 1) {
        TextStyle? expected;
        for (final attribute in attributes) {
          if (attribute.range.start <= offset + i && offset + i < attribute.range.end) {
            expected = expected?.merge(attribute.style) ?? attribute.style;
          }
        }
        expect(style, expected, reason: 'offset ${offset + i}');
      }
      offset += text.length;
    }
    expect(offset, 1000);
  });

  test('a span that is split keeps what its children inherit from it', () {
    const span = TextSpan(
      text: 'bonjour ',
      style: TextStyle(fontSize: 20),
      locale: Locale('fr'),
      spellOut: true,
      children: <InlineSpan>[TextSpan(text: 'monde')],
    );
    final result = span.applyAttributes(<TextAttribute>[_style(3, 5, _yellow)]) as TextSpan;
    expect(result.text, isNull);
    expect(result.style, const TextStyle(fontSize: 20));
    expect(result.locale, const Locale('fr'));
    expect(result.spellOut, isTrue);
    expect(_leaves(result), <(String, TextStyle?)>[
      ('bon', const TextStyle(fontSize: 20)),
      ('jo', const TextStyle(fontSize: 20, backgroundColor: Color(0xFFFFFF00))),
      ('ur ', const TextStyle(fontSize: 20)),
      ('monde', const TextStyle(fontSize: 20)),
    ]);
    // The pieces and the child are still in French and are spelled out.
    for (final InlineSpanSemanticsInformation info in result.getSemanticsInformation()) {
      expect(
        info.stringAttributes.whereType<ui.LocaleStringAttribute>().single.locale,
        const Locale('fr'),
        reason: info.text,
      );
      expect(info.stringAttributes.whereType<ui.SpellOutStringAttribute>(), hasLength(1));
    }
  });

  test('text without a recognizer or a label is the same for assistive technology', () {
    const span = TextSpan(
      text: 'hello ',
      children: <InlineSpan>[
        TextSpan(text: 'big', style: TextStyle(fontSize: 30)),
        TextSpan(text: ' world'),
      ],
    );
    final InlineSpan result = span.applyAttributes(<TextAttribute>[
      _style(3, 8, _yellow),
      _style(11, 13, _red),
    ]);
    expect(
      combineSemanticsInfo(result.getSemanticsInformation()),
      combineSemanticsInfo(span.getSemanticsInformation()),
    );
  });

  test('keeps the nesting of the tree, so styles are inherited as before', () {
    const bold = TextStyle(fontWeight: FontWeight.bold);
    const span = TextSpan(
      text: 'ab',
      style: TextStyle(fontSize: 20),
      children: <InlineSpan>[
        TextSpan(text: 'cd', style: bold),
        TextSpan(text: 'ef'),
      ],
    );
    // The range crosses all three spans.
    final InlineSpan result = span.applyAttributes(<TextAttribute>[_style(1, 5, _yellow)]);
    expect(result.toPlainText(), 'abcdef');
    const base = TextStyle(fontSize: 20);
    expect(_leaves(result), <(String, TextStyle?)>[
      ('a', base),
      ('b', base.merge(_yellow)),
      ('cd', base.merge(bold).merge(_yellow)),
      ('e', base.merge(_yellow)),
      ('f', base),
    ]);
  });

  test('a child that is not touched is kept by identity', () {
    const untouched = TextSpan(text: 'world');
    const span = TextSpan(text: 'hello ', children: <TextSpan>[untouched]);
    final InlineSpan result = span.applyAttributes(<TextAttribute>[_style(0, 5, _yellow)]);
    expect((result as TextSpan).children!.last, same(untouched));
  });

  test('a parent whose text is not touched keeps its text and its properties', () {
    final tap = TapGestureRecognizer();
    addTearDown(tap.dispose);
    void onEnter(PointerEnterEvent event) {}
    void onExit(PointerExitEvent event) {}
    const style = TextStyle(fontSize: 20);
    // The recognizer (and the other properties of one unit) keep the text of
    // the parent from being split, so only its child is touched.
    final span = TextSpan(
      text: 'hello ',
      style: style,
      recognizer: tap,
      mouseCursor: SystemMouseCursors.help,
      onEnter: onEnter,
      onExit: onExit,
      semanticsLabel: 'greeting',
      semanticsIdentifier: 'greeting-id',
      locale: const Locale('en'),
      spellOut: true,
      children: const <TextSpan>[TextSpan(text: 'world')],
    );
    final result = span.applyAttributes(<TextAttribute>[_style(3, 11, _yellow)]) as TextSpan;
    expect(result, isNot(same(span)));
    expect(result.text, 'hello ');
    expect(result.style, style);
    expect(result.recognizer, same(tap));
    expect(result.mouseCursor, SystemMouseCursors.help);
    expect(result.onEnter, onEnter);
    expect(result.onExit, onExit);
    expect(result.semanticsLabel, 'greeting');
    expect(result.semanticsIdentifier, 'greeting-id');
    expect(result.locale, const Locale('en'));
    expect(result.spellOut, isTrue);
    expect(_leaves(result), <(String, TextStyle?)>[
      ('hello ', style),
      ('world', style.merge(_yellow)),
    ]);
  });

  test('a mouse cursor is copied to every piece', () {
    const span = TextSpan(text: 'look here', mouseCursor: SystemMouseCursors.help);
    final InlineSpan result = span.applyAttributes(<TextAttribute>[_style(3, 7, _yellow)]);
    final List<InlineSpan> pieces = (result as TextSpan).children!;
    expect(pieces, hasLength(3));
    for (final TextSpan piece in pieces.cast<TextSpan>()) {
      expect(piece.mouseCursor, SystemMouseCursors.help);
    }
  });

  test('a span with a recognizer is skipped', () {
    final tap = TapGestureRecognizer();
    addTearDown(tap.dispose);
    final link = TextSpan(text: 'the docs', recognizer: tap, mouseCursor: SystemMouseCursors.help);
    final span = TextSpan(
      text: 'Read ',
      children: <InlineSpan>[
        link,
        const TextSpan(text: ' now'),
      ],
    );
    // Covers "ad the docs n": crosses the link into the text before and after it.
    final InlineSpan result = span.applyAttributes(<TextAttribute>[_style(2, 15, _yellow)]);
    // The link is kept by identity; the surrounding text is still attributed.
    expect((result as TextSpan).children![2], same(link));
    expect(_leaves(result), <(String, TextStyle?)>[
      ('Re', null),
      ('ad ', _yellow),
      ('the docs', null),
      (' n', _yellow),
      ('ow', null),
    ]);
    // The link is still one entry for assistive technology.
    expect(
      combineSemanticsInfo(result.getSemanticsInformation()),
      combineSemanticsInfo(span.getSemanticsInformation()),
    );
  });

  test('a span with hover callbacks is skipped', () {
    void onEnter(PointerEnterEvent event) {}
    void onExit(PointerExitEvent event) {}
    for (final span in <TextSpan>[
      TextSpan(text: 'hover here', onEnter: onEnter),
      TextSpan(text: 'hover here', onExit: onExit),
    ]) {
      final InlineSpan result = span.applyAttributes(<TextAttribute>[_style(3, 7, _yellow)]);
      expect(result, same(span));
    }
  });

  test('a span with a semantics label is skipped', () {
    const labeled = TextSpan(text: 'GOOG', semanticsLabel: 'Alphabet');
    const span = TextSpan(
      children: <InlineSpan>[
        TextSpan(text: 'Buy '),
        labeled,
        TextSpan(text: ' now'),
      ],
    );
    // Covers "y GOOG n": crosses the labeled span.
    final InlineSpan result = span.applyAttributes(<TextAttribute>[_style(2, 10, _yellow)]);
    expect(result.toPlainText(includeSemanticsLabels: false), 'Buy GOOG now');
    expect(result.toPlainText(), 'Buy Alphabet now');
    expect((result as TextSpan).children![1], same(labeled));
    expect(_leaves(result), <(String, TextStyle?)>[
      ('Bu', null),
      ('y ', _yellow),
      ('GOOG', null),
      (' n', _yellow),
      ('ow', null),
    ]);
  });

  test('a span with a semantics identifier is skipped', () {
    const span = TextSpan(text: 'hello world', semanticsIdentifier: 'greeting');
    final InlineSpan result = span.applyAttributes(<TextAttribute>[
      _style(0, 2, _yellow),
      _style(8, 9, _red),
    ]);
    expect(result, same(span));
  });

  test('a placeholder is one code unit and is not changed', () {
    const placeholder = WidgetSpan(child: SizedBox());
    const span = TextSpan(
      children: <InlineSpan>[
        TextSpan(text: 'Buy '),
        placeholder,
        TextSpan(text: ' GOOG today'),
      ],
    );
    final String text = span.toPlainText(includeSemanticsLabels: false);
    final int start = text.indexOf('GOOG');
    expect(start, 6);
    final InlineSpan result = span.applyAttributes(<TextAttribute>[_style(2, start + 4, _yellow)]);
    expect((result as TextSpan).children![1], same(placeholder));
    expect(_leaves(result), <(String, TextStyle?)>[
      ('Bu', null),
      ('y ', _yellow),
      ('\uFFFC', null),
      (' GOOG', _yellow),
      (' today', null),
    ]);
  });

  test('a range that starts or ends inside a surrogate pair fails an assertion', () {
    // The pair is at 1 and 2.
    const span = TextSpan(text: 'a\u{1F600}b');
    final Matcher throwsSurrogateError = throwsA(
      isFlutterError.having(
        (FlutterError error) => error.message,
        'message',
        allOf(contains('inside a surrogate pair'), contains('The offset 2 is between')),
      ),
    );
    // It ends inside the pair.
    expect(() => span.applyAttributes(<TextAttribute>[_style(0, 2, _red)]), throwsSurrogateError);
    // It starts inside the pair.
    expect(() => span.applyAttributes(<TextAttribute>[_style(2, 4, _red)]), throwsSurrogateError);
    // The pair is in a child span, and in a span that is not split.
    expect(
      () => const TextSpan(
        text: 'a',
        children: <InlineSpan>[TextSpan(text: '\u{1F600}b', semanticsLabel: 'smile')],
      ).applyAttributes(<TextAttribute>[_style(0, 2, _red)]),
      throwsSurrogateError,
    );
  });

  test('a range around a surrogate pair does not split the pair', () {
    const span = TextSpan(text: 'a\u{1F600}b');
    expect(
      _leaves(span.applyAttributes(<TextAttribute>[_style(1, 3, _red)])),
      <(String, TextStyle?)>[('a', null), ('\u{1F600}', _red), ('b', null)],
    );
    expect(
      _leaves(span.applyAttributes(<TextAttribute>[_style(0, 1, _red)])),
      <(String, TextStyle?)>[('a', _red), ('\u{1F600}b', null)],
    );
  });

  test('an empty TextSpan is returned as it is', () {
    // A span without text and without children, one with an empty text, and
    // one with an empty list of children. Their plain text is empty, so every
    // range is past its end.
    const spans = <TextSpan>[TextSpan(), TextSpan(text: ''), TextSpan(children: <InlineSpan>[])];
    for (final span in spans) {
      expect(span.toPlainText(), isEmpty);
      final InlineSpan result = span.applyAttributes(<TextAttribute>[
        _style(0, 5, _yellow),
        _style(2, 3, _red),
      ]);
      expect(result, same(span), reason: '$span');
    }
  });

  test('a WidgetSpan as the root is returned as it is', () {
    const span = WidgetSpan(child: SizedBox());
    expect(span.toPlainText(includeSemanticsLabels: false), '\uFFFC');
    // The range covers the one code unit of the placeholder, and more.
    final InlineSpan result = span.applyAttributes(<TextAttribute>[
      _style(0, 1, _yellow),
      _style(0, 9, _red),
    ]);
    expect(result, same(span));
  });

  test('a custom InlineSpan is not changed, and it is counted by its plain text', () {
    const custom = _CustomSpan('XYZ');
    const span = TextSpan(
      children: <InlineSpan>[
        TextSpan(text: 'ab'),
        custom,
        TextSpan(text: 'cd'),
      ],
    );
    expect(span.toPlainText(includeSemanticsLabels: false), 'abXYZcd');

    // The range starts before the custom span and ends after it.
    final result = span.applyAttributes(<TextAttribute>[_style(1, 6, _yellow)]) as TextSpan;
    expect(result.toPlainText(includeSemanticsLabels: false), 'abXYZcd');
    expect(result.children, hasLength(3));
    // The custom span is the same object. It cannot be split or restyled.
    expect(result.children![1], same(custom));
    // The text after it is split at offset 6, so the three code units of the
    // custom span were counted.
    final pieces = <(String, TextStyle?)>[];
    for (final child in <InlineSpan>[result.children![0], result.children![2]]) {
      child.visitChildren((InlineSpan piece) {
        if (piece is TextSpan && piece.text != null) {
          pieces.add((piece.text!, piece.style));
        }
        return true;
      });
    }
    expect(pieces, <(String, TextStyle?)>[
      ('a', null),
      ('b', _yellow),
      ('c', _yellow),
      ('d', null),
    ]);

    // A range inside the custom span changes nothing.
    expect(span.applyAttributes(<TextAttribute>[_style(3, 4, _yellow)]), same(span));

    // A custom span as the root is returned as it is.
    expect(custom.applyAttributes(<TextAttribute>[_style(0, 2, _yellow)]), same(custom));
  });

  test('a custom InlineSpan can override how attributes apply to itself', () {
    const custom = _AttributedCustomSpan('XYZ', tag: 'mine', style: TextStyle(fontSize: 20));
    const span = TextSpan(
      children: <InlineSpan>[
        TextSpan(text: 'ab'),
        custom,
        TextSpan(text: 'cd'),
      ],
    );

    // The ranges cover "b" and "X", then "Z" and "c". The later one wins for
    // the color.
    final result = span.applyAttributes(<TextAttribute>[
      _style(1, 3, const TextStyle(color: Color(0xFF00FF00), fontWeight: FontWeight.bold)),
      _style(4, 6, _red),
    ]) as TextSpan;
    expect(result.toPlainText(includeSemanticsLabels: false), 'abXYZcd');
    expect(result.children, hasLength(3));
    // The custom span is a new span of its own type, with its own field.
    final InlineSpan attributed = result.children![1];
    expect(attributed, isNot(same(custom)));
    expect(attributed, isA<_AttributedCustomSpan>());
    expect((attributed as _AttributedCustomSpan).tag, 'mine');
    expect(attributed.text, 'XYZ');
    expect(
      attributed.style,
      const TextStyle(fontSize: 20, color: Color(0xFFFF0000), fontWeight: FontWeight.bold),
    );
    // It advanced the offset by its three code units, so the text after it is
    // split at offset 6.
    expect(_leaves(result.children![2]), <(String, TextStyle?)>[('c', _red), ('d', null)]);

    // It is kept by identity when no attribute touches it.
    final untouched = span.applyAttributes(<TextAttribute>[_style(0, 2, _yellow)]) as TextSpan;
    expect(untouched.children![1], same(custom));

    // It also works as the root.
    final InlineSpan root = custom.applyAttributes(<TextAttribute>[_style(0, 1, _red)]);
    expect(root, isA<_AttributedCustomSpan>());
    expect(root.style, const TextStyle(fontSize: 20, color: Color(0xFFFF0000)));
  });

  test('a subclass of TextSpan is kept if it is not touched, and not kept for pieces', () {
    const span = TextSpan(
      children: <InlineSpan>[
        _TaggedSpan(text: 'kept'),
        _TaggedSpan(text: ' and split'),
      ],
    );
    final result = span.applyAttributes(<TextAttribute>[_style(9, 14, _red)]) as TextSpan;
    expect(result.children!.first, isA<_TaggedSpan>());
    final types = <Type>[];
    result.children!.last.visitChildren((InlineSpan child) {
      types.add(child.runtimeType);
      return true;
    });
    expect(types, isNot(contains(_TaggedSpan)));
  });

  test('a new style compares as paint, a new range as layout', () {
    const span = TextSpan(text: 'hello world');
    final InlineSpan yellow = span.applyAttributes(<TextAttribute>[_style(6, 11, _yellow)]);
    final InlineSpan orange = span.applyAttributes(<TextAttribute>[
      _style(6, 11, const TextStyle(backgroundColor: Color(0xFFFF8800))),
    ]);
    final InlineSpan moved = span.applyAttributes(<TextAttribute>[_style(0, 5, _yellow)]);
    expect(span.compareTo(yellow), RenderComparison.layout);
    expect(yellow.compareTo(orange), RenderComparison.paint);
    expect(yellow.compareTo(moved), RenderComparison.layout);
  });

  test('a split that only changes a color does not change the layout', () {
    // In the test font every character is a square, so this cannot show
    // kerning or ligatures. It shows that the metrics and the caret positions
    // are those of the text that is not split.
    const whole = TextSpan(text: 'hello world, hello', style: TextStyle(fontSize: 20));
    final InlineSpan split = whole.applyAttributes(<TextAttribute>[
      _style(3, 8, _red),
      _style(14, 16, _yellow),
    ]);
    final plain = TextPainter(text: whole, textDirection: TextDirection.ltr)..layout(maxWidth: 200);
    final attributed = TextPainter(text: split, textDirection: TextDirection.ltr)
      ..layout(maxWidth: 200);
    addTearDown(plain.dispose);
    addTearDown(attributed.dispose);
    expect(attributed.size, plain.size);
    expect(attributed.computeLineMetrics().length, plain.computeLineMetrics().length);
    for (var offset = 0; offset <= 18; offset += 1) {
      expect(
        attributed.getOffsetForCaret(TextPosition(offset: offset), Rect.zero),
        plain.getOffsetForCaret(TextPosition(offset: offset), Rect.zero),
        reason: 'offset $offset',
      );
    }
  });
}
