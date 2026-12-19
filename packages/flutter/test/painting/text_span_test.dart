// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('TextSpan equals', () {
    const a1 = TextSpan(text: 'a');
    const a2 = TextSpan(text: 'a');
    const b1 = TextSpan(children: <TextSpan>[a1]);
    const b2 = TextSpan(children: <TextSpan>[a2]);
    const c1 = TextSpan();
    const c2 = TextSpan();

    expect(a1 == a2, isTrue);
    expect(b1 == b2, isTrue);
    expect(c1 == c2, isTrue);

    expect(a1 == b2, isFalse);
    expect(b1 == c2, isFalse);
    expect(c1 == a2, isFalse);

    expect(a1 == c2, isFalse);
    expect(b1 == a2, isFalse);
    expect(c1 == b2, isFalse);

    void callback1(PointerEnterEvent _) {}
    void callback2(PointerEnterEvent _) {}

    final d1 = TextSpan(text: 'a', onEnter: callback1);
    final d2 = TextSpan(text: 'a', onEnter: callback1);
    final d3 = TextSpan(text: 'a', onEnter: callback2);
    final e1 = TextSpan(text: 'a', onEnter: callback2, mouseCursor: SystemMouseCursors.forbidden);
    final e2 = TextSpan(text: 'a', onEnter: callback2, mouseCursor: SystemMouseCursors.forbidden);

    expect(a1 == d1, isFalse);
    expect(d1 == d2, isTrue);
    expect(d2 == d3, isFalse);
    expect(d3 == e1, isFalse);
    expect(e1 == e2, isTrue);
  });

  test('TextSpan toStringDeep', () {
    const test = TextSpan(
      text: 'a',
      style: TextStyle(fontSize: 10.0),
      children: <TextSpan>[
        TextSpan(text: 'b', children: <TextSpan>[TextSpan()]),
        TextSpan(text: 'c'),
      ],
    );
    expect(
      test.toStringDeep(),
      equals(
        'TextSpan:\n'
        '  inherit: true\n'
        '  size: 10.0\n'
        '  "a"\n'
        '  TextSpan:\n'
        '    "b"\n'
        '    TextSpan:\n'
        '      (empty)\n'
        '  TextSpan:\n'
        '    "c"\n',
      ),
    );
  });

  test('TextSpan toStringDeep for mouse', () {
    const test1 = TextSpan(text: 'a');
    expect(
      test1.toStringDeep(),
      equals(
        'TextSpan:\n'
        '  "a"\n',
      ),
    );

    final test2 = TextSpan(
      text: 'a',
      onEnter: (_) {},
      onExit: (_) {},
      mouseCursor: SystemMouseCursors.forbidden,
    );
    expect(
      test2.toStringDeep(),
      equals(
        'TextSpan:\n'
        '  "a"\n'
        '  callbacks: enter, exit\n'
        '  mouseCursor: SystemMouseCursor(forbidden)\n',
      ),
    );
  });

  test('TextSpan toPlainText', () {
    const textSpan = TextSpan(
      text: 'a',
      children: <TextSpan>[
        TextSpan(text: 'b'),
        TextSpan(text: 'c'),
      ],
    );
    expect(textSpan.toPlainText(), 'abc');
  });

  test('WidgetSpan toPlainText', () {
    const textSpan = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(child: SizedBox(width: 10, height: 10)),
        TextSpan(text: 'c'),
      ],
    );
    expect(textSpan.toPlainText(), 'ab\uFFFCc');
  });

  test('TextSpan toPlainText with semanticsLabel', () {
    const textSpan = TextSpan(
      text: 'a',
      children: <TextSpan>[
        TextSpan(text: 'b', semanticsLabel: 'foo'),
        TextSpan(text: 'c'),
      ],
    );
    expect(textSpan.toPlainText(), 'afooc');
    expect(textSpan.toPlainText(includeSemanticsLabels: false), 'abc');
  });

  test('TextSpan widget change test', () {
    const textSpan1 = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(child: SizedBox(width: 10, height: 10)),
        TextSpan(text: 'c'),
      ],
    );

    const textSpan2 = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(child: SizedBox(width: 10, height: 10)),
        TextSpan(text: 'c'),
      ],
    );

    const textSpan3 = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(child: SizedBox(width: 11, height: 10)),
        TextSpan(text: 'c'),
      ],
    );

    const textSpan4 = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(child: Text('test')),
        TextSpan(text: 'c'),
      ],
    );

    const textSpan5 = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(child: Text('different!')),
        TextSpan(text: 'c'),
      ],
    );

    const textSpan6 = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(child: SizedBox(width: 10, height: 10), alignment: PlaceholderAlignment.top),
        TextSpan(text: 'c'),
      ],
    );

    expect(textSpan1.compareTo(textSpan3), RenderComparison.layout);
    expect(textSpan1.compareTo(textSpan4), RenderComparison.layout);
    expect(textSpan1.compareTo(textSpan1), RenderComparison.identical);
    expect(textSpan2.compareTo(textSpan2), RenderComparison.identical);
    expect(textSpan3.compareTo(textSpan3), RenderComparison.identical);
    expect(textSpan2.compareTo(textSpan3), RenderComparison.layout);
    expect(textSpan4.compareTo(textSpan5), RenderComparison.layout);
    expect(textSpan3.compareTo(textSpan5), RenderComparison.layout);
    expect(textSpan2.compareTo(textSpan5), RenderComparison.layout);
    expect(textSpan1.compareTo(textSpan5), RenderComparison.layout);
    expect(textSpan1.compareTo(textSpan6), RenderComparison.layout);
  });

  test('TextSpan nested widget change test', () {
    const textSpan1 = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(
          child: Text.rich(
            TextSpan(
              children: <InlineSpan>[
                WidgetSpan(child: SizedBox(width: 10, height: 10)),
                TextSpan(text: 'The sky is falling :)'),
              ],
            ),
          ),
        ),
        TextSpan(text: 'c'),
      ],
    );

    const textSpan2 = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(
          child: Text.rich(
            TextSpan(
              children: <InlineSpan>[
                WidgetSpan(child: SizedBox(width: 10, height: 11)),
                TextSpan(text: 'The sky is falling :)'),
              ],
            ),
          ),
        ),
        TextSpan(text: 'c'),
      ],
    );

    expect(textSpan1.compareTo(textSpan2), RenderComparison.layout);
    expect(textSpan1.compareTo(textSpan1), RenderComparison.identical);
    expect(textSpan2.compareTo(textSpan2), RenderComparison.identical);
  });

  test('GetSpanForPosition', () {
    const textSpan = TextSpan(
      text: '',
      children: <InlineSpan>[
        TextSpan(
          text: '',
          children: <InlineSpan>[TextSpan(text: 'a')],
        ),
        TextSpan(text: 'b'),
        TextSpan(text: 'c'),
      ],
    );

    expect((textSpan.getSpanForPosition(const TextPosition(offset: 0)) as TextSpan?)?.text, 'a');
    expect((textSpan.getSpanForPosition(const TextPosition(offset: 1)) as TextSpan?)?.text, 'b');
    expect((textSpan.getSpanForPosition(const TextPosition(offset: 2)) as TextSpan?)?.text, 'c');
    expect((textSpan.getSpanForPosition(const TextPosition(offset: 3)) as TextSpan?)?.text, isNull);
  });

  test('GetSpanForPosition with WidgetSpan', () {
    const textSpan = TextSpan(
      text: 'a',
      children: <InlineSpan>[
        TextSpan(text: 'b'),
        WidgetSpan(
          child: Text.rich(
            TextSpan(
              children: <InlineSpan>[
                WidgetSpan(child: SizedBox(width: 10, height: 10)),
                TextSpan(text: 'The sky is falling :)'),
              ],
            ),
          ),
        ),
        TextSpan(text: 'c'),
      ],
    );

    expect(textSpan.getSpanForPosition(const TextPosition(offset: 0)).runtimeType, TextSpan);
    expect(textSpan.getSpanForPosition(const TextPosition(offset: 1)).runtimeType, TextSpan);
    expect(textSpan.getSpanForPosition(const TextPosition(offset: 2)).runtimeType, WidgetSpan);
    expect(textSpan.getSpanForPosition(const TextPosition(offset: 3)).runtimeType, TextSpan);
  });

  test('TextSpan computeSemanticsInformation', () {
    final collector = <InlineSpanSemanticsInformation>[];
    const TextSpan(
      text: 'aaa',
      semanticsLabel: 'bbb',
      semanticsIdentifier: 'ccc',
    ).computeSemanticsInformation(collector);
    expect(collector[0].text, 'aaa');
    expect(collector[0].semanticsLabel, 'bbb');
    expect(collector[0].semanticsIdentifier, 'ccc');
  });

  test('TextSpan visitDirectChildren', () {
    List<InlineSpan> directChildrenOf(InlineSpan root) {
      final visitOrder = <InlineSpan>[];
      root.visitDirectChildren((InlineSpan span) {
        visitOrder.add(span);
        return true;
      });
      return visitOrder;
    }

    const leaf1 = TextSpan(text: 'leaf1');
    const leaf2 = TextSpan(text: 'leaf2');

    const branch1 = TextSpan(children: <InlineSpan>[leaf1, leaf2]);
    const branch2 = TextSpan(text: 'branch2');

    const root = TextSpan(children: <InlineSpan>[branch1, branch2]);

    expect(directChildrenOf(root), <TextSpan>[branch1, branch2]);
    expect(directChildrenOf(branch1), <TextSpan>[leaf1, leaf2]);
    expect(directChildrenOf(branch2), isEmpty);
    expect(directChildrenOf(leaf1), isEmpty);
    expect(directChildrenOf(leaf2), isEmpty);

    int? indexInTree(InlineSpan target) {
      var index = 0;
      bool findInSubtree(InlineSpan subtreeRoot) {
        if (identical(target, subtreeRoot)) {
          // return false to stop traversal.
          return false;
        }
        index += 1;
        return subtreeRoot.visitDirectChildren(findInSubtree);
      }

      return findInSubtree(root) ? null : index;
    }

    expect(indexInTree(root), 0);
    expect(indexInTree(branch1), 1);
    expect(indexInTree(leaf1), 2);
    expect(indexInTree(leaf2), 3);
    expect(indexInTree(branch2), 4);
    expect(indexInTree(const TextSpan(text: 'foobar')), null);
  });

  testWidgets('handles mouse cursor', (WidgetTester tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: Text.rich(
            TextSpan(
              text: 'xxxxx',
              children: <InlineSpan>[
                TextSpan(text: 'yyyyy', mouseCursor: SystemMouseCursors.forbidden),
                TextSpan(text: 'xxxxx'),
              ],
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );

    final TestGesture gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer();

    await gesture.moveTo(tester.getCenter(find.byType(RichText)) - const Offset(40, 0));
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.basic,
    );

    await gesture.moveTo(tester.getCenter(find.byType(RichText)));
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.forbidden,
    );

    await gesture.moveTo(tester.getCenter(find.byType(RichText)) + const Offset(40, 0));
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.basic,
    );
  });

  testWidgets('handles onEnter and onExit', (WidgetTester tester) async {
    final logEvents = <PointerEvent>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: Text.rich(
            TextSpan(
              text: 'xxxxx',
              children: <InlineSpan>[
                TextSpan(
                  text: 'yyyyy',
                  onEnter: (PointerEnterEvent event) {
                    logEvents.add(event);
                  },
                  onExit: (PointerExitEvent event) {
                    logEvents.add(event);
                  },
                ),
                const TextSpan(text: 'xxxxx'),
              ],
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );

    final TestGesture gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer();

    await gesture.moveTo(tester.getCenter(find.byType(RichText)) - const Offset(40, 0));
    expect(logEvents, isEmpty);

    await gesture.moveTo(tester.getCenter(find.byType(RichText)));
    expect(logEvents.length, 1);
    expect(logEvents[0], isA<PointerEnterEvent>());

    await gesture.moveTo(tester.getCenter(find.byType(RichText)) + const Offset(40, 0));
    expect(logEvents.length, 2);
    expect(logEvents[1], isA<PointerExitEvent>());
  });

  testWidgets('TextSpan can compute StringAttributes', (WidgetTester tester) async {
    const span = TextSpan(
      text: 'aaaaa',
      spellOut: true,
      children: <InlineSpan>[
        TextSpan(text: 'yyyyy', locale: Locale('es', 'MX')),
        TextSpan(
          text: 'xxxxx',
          spellOut: false,
          children: <InlineSpan>[
            TextSpan(text: 'zzzzz'),
            TextSpan(text: 'bbbbb', spellOut: true),
          ],
        ),
      ],
    );
    final collector = <InlineSpanSemanticsInformation>[];
    span.computeSemanticsInformation(collector);
    expect(collector.length, 5);
    expect(collector[0].stringAttributes.length, 1);
    expect(collector[0].stringAttributes[0], isA<SpellOutStringAttribute>());
    expect(collector[0].stringAttributes[0].range, const TextRange(start: 0, end: 5));
    expect(collector[1].stringAttributes.length, 2);
    expect(collector[1].stringAttributes[0], isA<SpellOutStringAttribute>());
    expect(collector[1].stringAttributes[0].range, const TextRange(start: 0, end: 5));
    expect(collector[1].stringAttributes[1], isA<LocaleStringAttribute>());
    expect(collector[1].stringAttributes[1].range, const TextRange(start: 0, end: 5));
    final localeStringAttribute = collector[1].stringAttributes[1] as LocaleStringAttribute;
    expect(localeStringAttribute.locale, const Locale('es', 'MX'));
    expect(collector[2].stringAttributes.length, 0);
    expect(collector[3].stringAttributes.length, 0);
    expect(collector[4].stringAttributes.length, 1);
    expect(collector[4].stringAttributes[0], isA<SpellOutStringAttribute>());
    expect(collector[4].stringAttributes[0].range, const TextRange(start: 0, end: 5));

    final List<InlineSpanSemanticsInformation> combined = combineSemanticsInfo(collector);
    expect(combined.length, 1);
    expect(combined[0].stringAttributes.length, 4);
    expect(combined[0].stringAttributes[0], isA<SpellOutStringAttribute>());
    expect(combined[0].stringAttributes[0].range, const TextRange(start: 0, end: 5));
    expect(combined[0].stringAttributes[1], isA<SpellOutStringAttribute>());
    expect(combined[0].stringAttributes[1].range, const TextRange(start: 5, end: 10));
    expect(combined[0].stringAttributes[2], isA<LocaleStringAttribute>());
    expect(combined[0].stringAttributes[2].range, const TextRange(start: 5, end: 10));
    final combinedLocaleStringAttribute = combined[0].stringAttributes[2] as LocaleStringAttribute;
    expect(combinedLocaleStringAttribute.locale, const Locale('es', 'MX'));
    expect(combined[0].stringAttributes[3], isA<SpellOutStringAttribute>());
    expect(combined[0].stringAttributes[3].range, const TextRange(start: 20, end: 25));
  });

  group('A TextSpan without text that handles pointers for its children', () {
    InlineSpan? hitTestSpanAt(InlineSpan root, int offset) {
      return root.getHitTestSpanForPosition(TextPosition(offset: offset));
    }

    test('is the hit test span of its children', () {
      final recognizer = TapGestureRecognizer();
      addTearDown(recognizer.dispose);
      const click = TextSpan(text: 'click ');
      const here = TextSpan(
        text: 'here',
        style: TextStyle(fontWeight: FontWeight.bold),
      );
      final link = TextSpan(recognizer: recognizer, children: const <InlineSpan>[click, here]);
      const after = TextSpan(text: ' b');
      final root = TextSpan(text: 'a ', children: <InlineSpan>[link, after]);

      // The text is 'a click here b'.
      expect(hitTestSpanAt(root, 0), same(root));
      expect(hitTestSpanAt(root, 2), same(link));
      expect(hitTestSpanAt(root, 7), same(link));
      expect(hitTestSpanAt(root, 8), same(link));
      expect(hitTestSpanAt(root, 11), same(link));
      expect(hitTestSpanAt(root, 12), same(after));
      expect(hitTestSpanAt(root, 14), isNull);

      // The span that has the text is still what getSpanForPosition returns.
      expect(root.getSpanForPosition(const TextPosition(offset: 2)), same(click));
      expect(root.getSpanForPosition(const TextPosition(offset: 8)), same(here));
    });

    test('with a mouse cursor or a hover callback only', () {
      const child = TextSpan(text: 'ab');
      const withCursor = TextSpan(
        mouseCursor: SystemMouseCursors.forbidden,
        children: <InlineSpan>[child],
      );
      final withEnter = TextSpan(
        onEnter: (PointerEnterEvent event) {},
        children: const <InlineSpan>[child],
      );
      final withExit = TextSpan(
        onExit: (PointerExitEvent event) {},
        children: const <InlineSpan>[child],
      );
      const withStyle = TextSpan(style: TextStyle(fontSize: 10), children: <InlineSpan>[child]);

      expect(hitTestSpanAt(withCursor, 0), same(withCursor));
      expect(hitTestSpanAt(withEnter, 0), same(withEnter));
      expect(hitTestSpanAt(withExit, 0), same(withExit));
      // A span that does nothing with a pointer is not a target.
      expect(hitTestSpanAt(withStyle, 0), same(child));
    });

    test('a child that handles pointers itself is its own hit test span', () {
      final recognizer = TapGestureRecognizer();
      addTearDown(recognizer.dispose);
      final childRecognizer = TapGestureRecognizer();
      addTearDown(childRecognizer.dispose);
      const plain = TextSpan(text: 'ab');
      final withRecognizer = TextSpan(text: 'cd', recognizer: childRecognizer);
      const withCursor = TextSpan(text: 'ef', mouseCursor: SystemMouseCursors.forbidden);
      final withEnter = TextSpan(text: 'gh', onEnter: (PointerEnterEvent event) {});
      final link = TextSpan(
        recognizer: recognizer,
        children: <InlineSpan>[plain, withRecognizer, withCursor, withEnter],
      );

      expect(hitTestSpanAt(link, 0), same(link));
      expect(hitTestSpanAt(link, 2), same(withRecognizer));
      expect(hitTestSpanAt(link, 4), same(withCursor));
      expect(hitTestSpanAt(link, 6), same(withEnter));
    });

    test('a span with text does not handle pointers for its children', () {
      final recognizer = TapGestureRecognizer();
      addTearDown(recognizer.dispose);
      const child = TextSpan(text: 'cd');
      final span = TextSpan(
        text: 'ab',
        recognizer: recognizer,
        children: const <InlineSpan>[child],
      );

      expect(hitTestSpanAt(span, 0), same(span));
      expect(hitTestSpanAt(span, 2), same(child));
    });

    test('the nearest ancestor without text is used', () {
      final outerRecognizer = TapGestureRecognizer();
      addTearDown(outerRecognizer.dispose);
      final middleRecognizer = TapGestureRecognizer();
      addTearDown(middleRecognizer.dispose);
      final innerRecognizer = TapGestureRecognizer();
      addTearDown(innerRecognizer.dispose);

      const a = TextSpan(text: 'a');
      const c = TextSpan(text: 'c');
      final middle = TextSpan(
        text: 'b',
        recognizer: middleRecognizer,
        children: const <InlineSpan>[c],
      );
      const d = TextSpan(text: 'd');
      final inner = TextSpan(recognizer: innerRecognizer, children: const <InlineSpan>[d]);
      const e = TextSpan(text: 'e');
      const styled = TextSpan(style: TextStyle(fontSize: 10), children: <InlineSpan>[e]);
      final outer = TextSpan(
        recognizer: outerRecognizer,
        children: <InlineSpan>[a, middle, inner, styled],
      );

      expect(hitTestSpanAt(outer, 0), same(outer));
      expect(hitTestSpanAt(outer, 1), same(middle));
      // `middle` has text, so it is not a target for its child. `outer` is.
      expect(hitTestSpanAt(outer, 2), same(outer));
      expect(hitTestSpanAt(outer, 3), same(inner));
      expect(hitTestSpanAt(outer, 4), same(outer));
      expect(hitTestSpanAt(outer, 5), isNull);
    });

    test('a WidgetSpan among the children is its own hit test span', () {
      final recognizer = TapGestureRecognizer();
      addTearDown(recognizer.dispose);
      const widgetSpan = WidgetSpan(child: SizedBox(width: 10, height: 10));
      final link = TextSpan(
        recognizer: recognizer,
        children: const <InlineSpan>[
          TextSpan(text: 'a'),
          widgetSpan,
          TextSpan(text: 'b'),
        ],
      );

      expect(hitTestSpanAt(link, 0), same(link));
      expect(hitTestSpanAt(link, 1), same(widgetSpan));
      expect(hitTestSpanAt(link, 2), same(link));
      expect(hitTestSpanAt(link, 3), isNull);
    });

    test('gives one semantics entry for the text of its children', () {
      final recognizer = TapGestureRecognizer();
      addTearDown(recognizer.dispose);
      final root = TextSpan(
        text: 'a ',
        children: <InlineSpan>[
          TextSpan(
            recognizer: recognizer,
            children: const <InlineSpan>[
              TextSpan(text: 'click '),
              TextSpan(
                text: 'here',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const TextSpan(text: ' b'),
        ],
      );

      final List<InlineSpanSemanticsInformation> info = root.getSemanticsInformation();
      expect(info, <InlineSpanSemanticsInformation>[
        const InlineSpanSemanticsInformation('a '),
        InlineSpanSemanticsInformation('click here', recognizer: recognizer),
        const InlineSpanSemanticsInformation(' b'),
      ]);
    });

    test('combines the labels and the string attributes of its children', () {
      final recognizer = TapGestureRecognizer();
      addTearDown(recognizer.dispose);
      final link = TextSpan(
        recognizer: recognizer,
        children: const <InlineSpan>[
          TextSpan(text: r'pay $5', semanticsLabel: 'pay five dollars'),
          TextSpan(text: ' ahora', locale: Locale('es', 'MX')),
        ],
      );

      final List<InlineSpanSemanticsInformation> info = link.getSemanticsInformation();
      expect(info, hasLength(1));
      expect(info[0].text, r'pay $5 ahora');
      expect(info[0].semanticsLabel, 'pay five dollars ahora');
      expect(info[0].recognizer, same(recognizer));
      expect(info[0].stringAttributes, hasLength(1));
      expect(info[0].stringAttributes[0], isA<LocaleStringAttribute>());
      // The range is in the label, after 'pay five dollars'.
      expect(info[0].stringAttributes[0].range, const TextRange(start: 16, end: 22));
    });

    test('keeps the semantics entries that cannot be combined', () {
      final recognizer = TapGestureRecognizer();
      addTearDown(recognizer.dispose);
      final childRecognizer = TapGestureRecognizer();
      addTearDown(childRecognizer.dispose);
      final link = TextSpan(
        recognizer: recognizer,
        children: <InlineSpan>[
          const TextSpan(text: 'ab'),
          TextSpan(text: 'cd', recognizer: childRecognizer),
          const TextSpan(text: 'ef'),
          const WidgetSpan(child: SizedBox(width: 10, height: 10)),
          const TextSpan(text: 'gh', semanticsIdentifier: 'id'),
          const TextSpan(text: 'ij'),
        ],
      );

      final List<InlineSpanSemanticsInformation> info = link.getSemanticsInformation();
      expect(info, <InlineSpanSemanticsInformation>[
        InlineSpanSemanticsInformation('ab', recognizer: recognizer),
        InlineSpanSemanticsInformation('cd', recognizer: childRecognizer),
        InlineSpanSemanticsInformation('ef', recognizer: recognizer),
        InlineSpanSemanticsInformation.placeholder,
        InlineSpanSemanticsInformation('gh', semanticsIdentifier: 'id', recognizer: recognizer),
        InlineSpanSemanticsInformation('ij', recognizer: recognizer),
      ]);
    });

    test('a span with text and a recognizer gives the same semantics as before', () {
      final recognizer = TapGestureRecognizer();
      addTearDown(recognizer.dispose);
      final span = TextSpan(
        text: 'ab',
        recognizer: recognizer,
        children: const <InlineSpan>[TextSpan(text: 'cd')],
      );

      expect(span.getSemanticsInformation(), <InlineSpanSemanticsInformation>[
        InlineSpanSemanticsInformation('ab', recognizer: recognizer),
        const InlineSpanSemanticsInformation('cd'),
      ]);
    });

    // The text is 'a click here b' in a font whose glyphs are 10 by 10, so
    // the character at index i is at x = 10 * i.
    Widget buildLink(TextSpan link) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: RichText(
            text: TextSpan(
              text: 'a ',
              style: const TextStyle(fontSize: 10),
              children: <InlineSpan>[
                link,
                const TextSpan(text: ' b'),
              ],
            ),
          ),
        ),
      );
    }

    const linkChildren = <InlineSpan>[
      TextSpan(text: 'click '),
      TextSpan(
        text: 'here',
        style: TextStyle(color: Color(0xFF00FF00)),
      ),
    ];
    Offset centerOfCharacter(int index) => Offset(10.0 * index + 5, 5);

    testWidgets('a tap on any child is given to its recognizer', (WidgetTester tester) async {
      var taps = 0;
      final recognizer = TapGestureRecognizer()..onTap = () => taps += 1;
      addTearDown(recognizer.dispose);
      await tester.pumpWidget(buildLink(TextSpan(recognizer: recognizer, children: linkChildren)));

      // 'a', before the link.
      await tester.tapAt(centerOfCharacter(0));
      expect(taps, 0);
      // 'c' of 'click'.
      await tester.tapAt(centerOfCharacter(2));
      expect(taps, 1);
      // 'h' of 'here'.
      await tester.tapAt(centerOfCharacter(8));
      expect(taps, 2);
      // 'b', after the link.
      await tester.tapAt(centerOfCharacter(13));
      expect(taps, 2);
    });

    testWidgets('a pointer enters and exits once, and gets its mouse cursor', (
      WidgetTester tester,
    ) async {
      final log = <String>[];
      await tester.pumpWidget(
        buildLink(
          TextSpan(
            mouseCursor: SystemMouseCursors.forbidden,
            onEnter: (PointerEnterEvent event) => log.add('enter'),
            onExit: (PointerExitEvent event) => log.add('exit'),
            children: linkChildren,
          ),
        ),
      );

      final TestGesture gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: centerOfCharacter(0));
      expect(log, isEmpty);
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.basic,
      );

      await gesture.moveTo(centerOfCharacter(2));
      expect(log, <String>['enter']);
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.forbidden,
      );

      // From 'click ' to 'here', which is another child of the same span.
      await gesture.moveTo(centerOfCharacter(8));
      expect(log, <String>['enter']);
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.forbidden,
      );

      await gesture.moveTo(centerOfCharacter(13));
      expect(log, <String>['enter', 'exit']);
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.basic,
      );
    });

    testWidgets('is one link in the semantics tree', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      var taps = 0;
      final recognizer = TapGestureRecognizer()..onTap = () => taps += 1;
      addTearDown(recognizer.dispose);
      await tester.pumpWidget(buildLink(TextSpan(recognizer: recognizer, children: linkChildren)));

      final labels = <String>[];
      final links = <SemanticsNode>[];
      tester.getSemantics(find.byType(RichText)).visitChildren((SemanticsNode child) {
        labels.add(child.label);
        if (child.getSemanticsData().flagsCollection.isLink) {
          links.add(child);
        }
        return true;
      });
      expect(labels, <String>['a ', 'click here', ' b']);
      expect(links, hasLength(1));
      expect(links.single.label, 'click here');

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        links.single.id,
        SemanticsAction.tap,
      );
      expect(taps, 1);
      handle.dispose();
    });
  });
}
