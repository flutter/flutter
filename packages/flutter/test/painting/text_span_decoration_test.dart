// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui show LocaleStringAttribute, SpellOutStringAttribute;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const TextStyle _yellow = TextStyle(backgroundColor: Color(0xFFFFFF00));
const TextStyle _red = TextStyle(color: Color(0xFFFF0000));

TextSpanDecoration _style(int start, int end, TextStyle style) {
  return TextSpanDecoration(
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

void main() {
  test('TextSpanDecoration equality', () {
    expect(_style(1, 2, _yellow), _style(1, 2, _yellow));
    expect(_style(1, 2, _yellow).hashCode, _style(1, 2, _yellow).hashCode);
    expect(_style(1, 2, _yellow), isNot(_style(1, 3, _yellow)));
    expect(_style(1, 2, _yellow), isNot(_style(1, 2, _red)));
  });

  test('returns the same span when there is nothing to do', () {
    const span = TextSpan(text: 'hello world');
    expect(TextSpanDecoration.applyAll(span, const <TextSpanDecoration>[]), same(span));
    // A decoration outside of the text.
    expect(
      TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(50, 60, _yellow)]),
      same(span),
    );
    // A collapsed range.
    expect(
      TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(3, 3, _yellow)]),
      same(span),
    );
  });

  test('a range that is not valid or not normalized fails an assertion', () {
    const span = TextSpan(text: 'hello world');
    expect(
      () => TextSpanDecoration.applyAll(span, const <TextSpanDecoration>[
        TextSpanDecoration(range: TextRange.empty, style: _yellow),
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
    expect(
      () => TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(5, 2, _yellow)]),
      throwsFlutterError,
    );
  });

  test('splits a span around a range and keeps the plain text', () {
    const span = TextSpan(text: 'hello world', style: TextStyle(fontSize: 20));
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(6, 11, _yellow),
    ]);
    expect(result.toPlainText(), 'hello world');
    expect(_leaves(result), <(String, TextStyle?)>[
      ('hello ', const TextStyle(fontSize: 20)),
      ('world', const TextStyle(fontSize: 20, backgroundColor: Color(0xFFFFFF00))),
    ]);
  });

  test('a range that covers the whole text, and one that goes past the end', () {
    const span = TextSpan(text: 'hello');
    expect(
      _leaves(TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(0, 5, _yellow)])),
      <(String, TextStyle?)>[('hello', _yellow)],
    );
    expect(
      _leaves(TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(3, 50, _yellow)])),
      <(String, TextStyle?)>[('hel', null), ('lo', _yellow)],
    );
  });

  test('a later decoration wins where two overlap', () {
    const span = TextSpan(text: '0123456789');
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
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

  test('the order of the list decides, not the order of the ranges', () {
    const span = TextSpan(text: '0123456789');
    const green = TextStyle(color: Color(0xFF00FF00));
    // The later decoration starts first and contains the earlier one.
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(4, 6, green),
      _style(2, 8, _red),
    ]);
    expect(_leaves(result), <(String, TextStyle?)>[
      ('01', null),
      ('23', _red),
      ('45', _red),
      ('67', _red),
      ('89', null),
    ]);
    final InlineSpan swapped = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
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

  test('many decorations over many spans', () {
    // 200 spans of 10 characters. Every third character is decorated.
    final span = TextSpan(
      children: <InlineSpan>[for (var i = 0; i < 200; i += 1) const TextSpan(text: '0123456789')],
    );
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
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

  test('many overlapping decorations: each character has the styles that cover it', () {
    // 100 spans of 10 characters, and 400 decorations of different lengths
    // that overlap each other, in no order. The expected style of a character
    // is computed here without the merge: every decoration that covers it, in
    // the order of the list.
    final span = TextSpan(
      children: <InlineSpan>[for (var i = 0; i < 100; i += 1) const TextSpan(text: '0123456789')],
    );
    final decorations = <TextSpanDecoration>[
      for (var i = 0; i < 400; i += 1)
        _style(
          (i * 37) % 1000,
          (i * 37) % 1000 + 1 + (i * 13) % 40,
          i.isEven
              ? TextStyle(backgroundColor: Color(0xFF000000 + i))
              : TextStyle(color: Color(0xFF000000 + i)),
        ),
    ];
    final InlineSpan result = TextSpanDecoration.applyAll(span, decorations);
    expect(result.toPlainText(), span.toPlainText());
    var offset = 0;
    for (final (String text, TextStyle? style) in _leaves(result)) {
      for (var i = 0; i < text.length; i += 1) {
        TextStyle? expected;
        for (final decoration in decorations) {
          if (decoration.range.start <= offset + i && offset + i < decoration.range.end) {
            expected = expected?.merge(decoration.style) ?? decoration.style;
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
    final result =
        TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(3, 5, _yellow)]) as TextSpan;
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
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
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
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(1, 5, _yellow),
    ]);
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
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(0, 5, _yellow),
    ]);
    expect((result as TextSpan).children!.last, same(untouched));
  });

  test('a parent whose text is not touched keeps its text and its properties', () {
    const span = TextSpan(
      text: 'hello ',
      semanticsLabel: 'greeting',
      locale: Locale('en'),
      spellOut: true,
      children: <TextSpan>[TextSpan(text: 'world')],
    );
    final result =
        TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(6, 11, _yellow)]) as TextSpan;
    expect(result.text, 'hello ');
    expect(result.semanticsLabel, 'greeting');
    expect(result.locale, const Locale('en'));
    expect(result.spellOut, isTrue);
    expect(_leaves(result), <(String, TextStyle?)>[('hello ', null), ('world', _yellow)]);
  });

  test('a mouse cursor is copied to every piece', () {
    const span = TextSpan(text: 'look here', mouseCursor: SystemMouseCursors.help);
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(3, 7, _yellow),
    ]);
    final List<InlineSpan> pieces = (result as TextSpan).children!;
    expect(pieces, hasLength(3));
    for (final TextSpan piece in pieces.cast<TextSpan>()) {
      expect(piece.mouseCursor, SystemMouseCursors.help);
    }
  });

  test('a span with a recognizer is never split', () {
    final tap = TapGestureRecognizer();
    addTearDown(tap.dispose);
    final span = TextSpan(
      text: 'Read ',
      children: <InlineSpan>[
        TextSpan(text: 'the docs', recognizer: tap, mouseCursor: SystemMouseCursors.help),
        const TextSpan(text: ' now'),
      ],
    );
    // Covers "ad the": the end of the first span and the start of the link.
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(2, 8, _yellow),
    ]);
    // The whole link has the style.
    expect(_leaves(result), <(String, TextStyle?)>[
      ('Re', null),
      ('ad ', _yellow),
      ('the docs', _yellow),
      (' now', null),
    ]);
    // A pointer finds the recognizer and the cursor on every character of the
    // link.
    for (var offset = 5; offset < 13; offset += 1) {
      final hit = result.getSpanForPosition(TextPosition(offset: offset))! as TextSpan;
      expect(hit.recognizer, same(tap), reason: 'offset $offset');
      expect(hit.mouseCursor, SystemMouseCursors.help);
    }
    // The link is still one entry for assistive technology.
    expect(
      combineSemanticsInfo(result.getSemanticsInformation()),
      combineSemanticsInfo(span.getSemanticsInformation()),
    );
  });

  test('a span with hover callbacks is never split', () {
    void onEnter(PointerEnterEvent event) {}
    void onExit(PointerExitEvent event) {}
    for (final span in <TextSpan>[
      TextSpan(text: 'hover here', onEnter: onEnter),
      TextSpan(text: 'hover here', onExit: onExit),
    ]) {
      final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
        _style(3, 7, _yellow),
      ]);
      expect(_leaves(result), <(String, TextStyle?)>[('hover here', _yellow)]);
      final piece = (result as TextSpan).children!.single as TextSpan;
      expect(piece.onEnter, span.onEnter);
      expect(piece.onExit, span.onExit);
    }
  });

  test('a span with a semantics label is never split', () {
    const span = TextSpan(
      children: <InlineSpan>[
        TextSpan(text: 'Buy '),
        TextSpan(text: 'GOOG', semanticsLabel: 'Alphabet'),
        TextSpan(text: ' now'),
      ],
    );
    // Covers "y GO": half of the span with the label.
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(2, 6, _yellow),
    ]);
    expect(result.toPlainText(includeSemanticsLabels: false), 'Buy GOOG now');
    expect(result.toPlainText(), 'Buy Alphabet now');
    // The whole span with the label has the style.
    expect(_leaves(result), <(String, TextStyle?)>[
      ('Bu', null),
      ('y ', _yellow),
      ('GOOG', _yellow),
      (' now', null),
    ]);
  });

  test('a span with a semantics identifier is never split', () {
    const span = TextSpan(text: 'hello world', semanticsIdentifier: 'greeting');
    // Two decorations that each cover a part: both apply to all of it.
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(0, 2, _yellow),
      _style(8, 9, _red),
    ]);
    expect(_leaves(result), <(String, TextStyle?)>[('hello world', _yellow.merge(_red))]);
    final piece = (result as TextSpan).children!.single as TextSpan;
    expect(piece.semanticsIdentifier, 'greeting');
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
    final InlineSpan result = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(2, start + 4, _yellow),
    ]);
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
    expect(
      () => TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(0, 2, _red)]),
      throwsSurrogateError,
    );
    // It starts inside the pair.
    expect(
      () => TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(2, 4, _red)]),
      throwsSurrogateError,
    );
    // The pair is in a child span, and in a span that is not split.
    expect(
      () => TextSpanDecoration.applyAll(
        const TextSpan(
          text: 'a',
          children: <InlineSpan>[TextSpan(text: '\u{1F600}b', semanticsLabel: 'smile')],
        ),
        <TextSpanDecoration>[_style(0, 2, _red)],
      ),
      throwsSurrogateError,
    );
  });

  test('a range around a surrogate pair does not split the pair', () {
    const span = TextSpan(text: 'a\u{1F600}b');
    expect(
      _leaves(TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(1, 3, _red)])),
      <(String, TextStyle?)>[('a', null), ('\u{1F600}', _red), ('b', null)],
    );
    expect(
      _leaves(TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(0, 1, _red)])),
      <(String, TextStyle?)>[('a', _red), ('\u{1F600}b', null)],
    );
  });

  test('a subclass of TextSpan is kept if it is not touched, and not kept for pieces', () {
    const span = TextSpan(
      children: <InlineSpan>[
        _TaggedSpan(text: 'kept'),
        _TaggedSpan(text: ' and split'),
      ],
    );
    final result =
        TextSpanDecoration.applyAll(span, <TextSpanDecoration>[_style(9, 14, _red)]) as TextSpan;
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
    final InlineSpan yellow = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(6, 11, _yellow),
    ]);
    final InlineSpan orange = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(6, 11, const TextStyle(backgroundColor: Color(0xFFFF8800))),
    ]);
    final InlineSpan moved = TextSpanDecoration.applyAll(span, <TextSpanDecoration>[
      _style(0, 5, _yellow),
    ]);
    expect(span.compareTo(yellow), RenderComparison.layout);
    expect(yellow.compareTo(orange), RenderComparison.paint);
    expect(yellow.compareTo(moved), RenderComparison.layout);
  });

  test('a split that only changes a color does not change the layout', () {
    // In the test font every character is a square, so this cannot show
    // kerning or ligatures. It shows that the metrics and the caret positions
    // are those of the text that is not split.
    const whole = TextSpan(text: 'hello world, hello', style: TextStyle(fontSize: 20));
    final InlineSpan split = TextSpanDecoration.applyAll(whole, <TextSpanDecoration>[
      _style(3, 8, _red),
      _style(14, 16, _yellow),
    ]);
    final plain = TextPainter(text: whole, textDirection: TextDirection.ltr)..layout(maxWidth: 200);
    final decorated = TextPainter(text: split, textDirection: TextDirection.ltr)
      ..layout(maxWidth: 200);
    addTearDown(plain.dispose);
    addTearDown(decorated.dispose);
    expect(decorated.size, plain.size);
    expect(decorated.computeLineMetrics().length, plain.computeLineMetrics().length);
    for (var offset = 0; offset <= 18; offset += 1) {
      expect(
        decorated.getOffsetForCaret(TextPosition(offset: offset), Rect.zero),
        plain.getOffsetForCaret(TextPosition(offset: offset), Rect.zero),
        reason: 'offset $offset',
      );
    }
  });
}
