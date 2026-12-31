// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const Color _yellow = Color(0xFFFFFF00);
const Color _red = Color(0xFFFF0000);

/// Asks for its attributes again while it builds them, which is a bug.
class _MarksWhileBuildingPlugin extends TextPlugin {
  bool mark = false;
  final Set<TextDelegate> delegates = <TextDelegate>{};

  @override
  void didAddText(TextDelegate delegate) => delegates.add(delegate);

  @override
  void didRemoveText(TextDelegate delegate) => delegates.remove(delegate);

  @override
  List<TextAttribute> buildAttributes(TextDelegate delegate) {
    if (mark) {
      delegate.markNeedsAttributes();
    }
    return const <TextAttribute>[];
  }
}

/// Gives every occurrence of [word] a background, and records what it is
/// told.
class _WordPlugin extends TextPlugin {
  _WordPlugin(this.word, {this.color = _yellow});

  String word;
  Color color;
  final List<String> log = <String>[];
  final Set<TextDelegate> delegates = <TextDelegate>{};

  /// The log without the calls of [buildAttributes].
  List<String> get lifecycle => log.where((String entry) => !entry.startsWith('build:')).toList();

  @override
  void didAddText(TextDelegate delegate) {
    delegates.add(delegate);
    log.add('add:${delegate.text}');
  }

  @override
  void didUpdateText(TextDelegate delegate) {
    log.add('update:${delegate.text}');
  }

  @override
  void didRemoveText(TextDelegate delegate) {
    delegates.remove(delegate);
    log.add('remove:${delegate.text}');
  }

  @override
  List<TextAttribute> buildAttributes(TextDelegate delegate) {
    log.add('build:${delegate.text}');
    if (word.isEmpty) {
      return const <TextAttribute>[];
    }
    return <TextAttribute>[
      for (final Match match in word.allMatches(delegate.text))
        TextAttribute(
          range: TextRange(start: match.start, end: match.end),
          style: TextStyle(backgroundColor: color),
        ),
    ];
  }

  TextDelegate delegateOf(String text) =>
      delegates.firstWhere((TextDelegate delegate) => delegate.text == text);
}

/// A second type, so that one text can have two plugins that find words.
class _OtherWordPlugin extends _WordPlugin {
  _OtherWordPlugin(super.word, {super.color});
}

/// Asks for its attributes again from inside a lifecycle callback.
class _AsksInCallbackPlugin extends TextPlugin {
  int builds = 0;

  @override
  void didAddText(TextDelegate delegate) => delegate.markNeedsAttributes();

  @override
  void didUpdateText(TextDelegate delegate) => delegate.markNeedsAttributes();

  @override
  List<TextAttribute> buildAttributes(TextDelegate delegate) {
    builds += 1;
    return const <TextAttribute>[];
  }
}

class _KeptAlive extends StatefulWidget {
  const _KeptAlive({required this.child});

  final Widget child;

  @override
  State<_KeptAlive> createState() => _KeptAliveState();
}

class _KeptAliveState extends State<_KeptAlive> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// The texts of the leaf spans that have [color] as background.
List<String> _highlighted(InlineSpan root, [Color color = _yellow]) {
  final out = <String>[];
  root.visitChildren((InlineSpan span) {
    if (span is TextSpan && span.text != null && span.style?.backgroundColor == color) {
      out.add(span.text!);
    }
    return true;
  });
  return out;
}

Widget _app(Widget child) {
  return Directionality(textDirection: TextDirection.ltr, child: child);
}

Widget _text(InlineSpan span, {List<TextPlugin>? plugins, Key? key}) {
  return RichText(key: key, text: span, textPlugins: plugins);
}

/// The render object of the text. Its text is what is laid out.
RenderParagraph _paragraph(WidgetTester tester, [Finder? finder]) {
  return tester.renderObject<RenderParagraph>(finder ?? find.byType(RichText));
}

void main() {
  testWidgets('a plugin is told about the text, then asked, and attributes are applied', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('world');
    const span = TextSpan(text: 'hello world');
    await tester.pumpWidget(_app(_text(span, plugins: <TextPlugin>[plugin])));
    final RenderParagraph paragraph = _paragraph(tester);

    expect(plugin.log, <String>['add:hello world', 'build:hello world']);
    // The render object lays out the text with the attributes.
    expect(_highlighted(paragraph.text), <String>['world']);
    expect(paragraph.text.toPlainText(), 'hello world');
    // The text of the widget is still the text of the app.
    expect(tester.widget<RichText>(find.byType(RichText)).text, same(span));
    expect(plugin.delegates.single.text, 'hello world');
  });

  testWidgets('a text with no attributes is laid out as it is', (WidgetTester tester) async {
    final plugin = _WordPlugin('');
    const span = TextSpan(text: 'hello world');
    await tester.pumpWidget(_app(_text(span, plugins: <TextPlugin>[plugin])));
    expect(_paragraph(tester).text, same(span));
  });

  testWidgets('a text without plugins is laid out as it is', (WidgetTester tester) async {
    const span = TextSpan(text: 'hello world');
    await tester.pumpWidget(_app(_text(span)));
    final RenderParagraph paragraph = _paragraph(tester);
    expect(paragraph.text, same(span));

    const other = TextSpan(text: 'other');
    await tester.pumpWidget(_app(_text(other, plugins: const <TextPlugin>[])));
    expect(paragraph.text, same(other));
  });

  testWidgets('didUpdateText is for a change of the plain text only', (WidgetTester tester) async {
    final plugin = _WordPlugin('world');
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[plugin])),
    );
    final RenderParagraph paragraph = _paragraph(tester);
    plugin.log.clear();

    // The same characters with another style: no callback. The attributes
    // are asked for again, and are applied to the new text.
    const restyled = TextSpan(text: 'hello world', style: TextStyle(fontSize: 20));
    await tester.pumpWidget(_app(_text(restyled, plugins: <TextPlugin>[plugin])));
    expect(plugin.log, <String>['build:hello world']);
    expect(_highlighted(paragraph.text), <String>['world']);
    expect((paragraph.text as TextSpan).style, const TextStyle(fontSize: 20));
    plugin.log.clear();

    // Other characters.
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'small world'), plugins: <TextPlugin>[plugin])),
    );
    expect(plugin.log, <String>['update:small world', 'build:small world']);
    expect(paragraph.text.toPlainText(), 'small world');
    expect(_highlighted(paragraph.text), <String>['world']);
  });

  testWidgets('markNeedsAttributes during buildAttributes is an error', (
    WidgetTester tester,
  ) async {
    final plugin = _MarksWhileBuildingPlugin();
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'one'), plugins: <TextPlugin>[plugin])),
    );
    expect(tester.takeException(), isNull);

    final errors = <FlutterErrorDetails>[];
    final FlutterExceptionHandler? oldOnError = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = oldOnError);

    plugin.mark = true;
    // Asked from outside of buildAttributes, which is allowed. The plugin is
    // then asked for its attributes, and asks again from there.
    plugin.delegates.single.markNeedsAttributes();
    await tester.pump();
    expect(errors, isNotEmpty);
    final Object exception = errors.first.exception;
    expect(exception, isFlutterError);
    expect(
      (exception as FlutterError).message,
      contains('markNeedsAttributes() was called during TextPlugin.buildAttributes()'),
    );
    plugin.mark = false;
  });

  testWidgets('markNeedsAttributes after didRemoveText has no effect', (WidgetTester tester) async {
    final plugin = _WordPlugin('');
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'one'), plugins: <TextPlugin>[plugin])),
    );
    final TextDelegate delegate = plugin.delegates.single;
    await tester.pumpWidget(_app(const SizedBox()));
    expect(plugin.log.last, 'remove:one');

    final int logLength = plugin.log.length;
    delegate.markNeedsAttributes();
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(plugin.log.length, logLength);
  });

  testWidgets('markNeedsAttributes builds one text again, in the next frame', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('');
    await tester.pumpWidget(
      _app(
        Column(
          children: <Widget>[
            _text(
              const TextSpan(text: 'first text'),
              plugins: <TextPlugin>[plugin],
              key: const ValueKey<int>(1),
            ),
            _text(
              const TextSpan(text: 'second text'),
              plugins: <TextPlugin>[plugin],
              key: const ValueKey<int>(2),
            ),
          ],
        ),
      ),
    );
    final RenderParagraph first = _paragraph(tester, find.byKey(const ValueKey<int>(1)));
    final RenderParagraph second = _paragraph(tester, find.byKey(const ValueKey<int>(2)));
    plugin.log.clear();

    plugin.word = 'text';
    plugin.delegateOf('first text').markNeedsAttributes();
    // Nothing happens before the frame, so that code that runs after the call
    // still finds the text as it was laid out.
    expect(plugin.log, isEmpty);
    expect(_highlighted(first.text), isEmpty);
    expect(tester.binding.hasScheduledFrame, isTrue);

    await tester.pump();
    // Only the text that was asked for is built again.
    expect(plugin.log, <String>['build:first text']);
    expect(_highlighted(first.text), <String>['text']);
    expect(_highlighted(second.text), isEmpty);
  });

  testWidgets('equal attributes leave the text alone', (WidgetTester tester) async {
    final plugin = _WordPlugin('world');
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[plugin])),
    );
    final RenderParagraph paragraph = _paragraph(tester);
    final InlineSpan laidOut = paragraph.text;

    plugin.delegates.single.markNeedsAttributes();
    await tester.pump();
    expect(plugin.log.last, 'build:hello world');
    // The render object is given the same instance, so it has nothing to do.
    expect(paragraph.text, same(laidOut));

    // The widget is built again with a span that is equal: the same.
    plugin.log.clear();
    final world = String.fromCharCodes('world'.codeUnits);
    await tester.pumpWidget(
      _app(_text(TextSpan(text: 'hello $world'), plugins: <TextPlugin>[plugin])),
    );
    expect(plugin.log, <String>['build:hello world']);
    expect(paragraph.text, same(laidOut));

    // Other attributes.
    plugin.color = _red;
    plugin.delegates.single.markNeedsAttributes();
    await tester.pump();
    expect(paragraph.text, isNot(same(laidOut)));
    expect(_highlighted(paragraph.text, _red), <String>['world']);
  });

  testWidgets('an attribute with a new color repaints, one with a new range lays out', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('world');
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[plugin])),
    );
    final RenderParagraph paragraph = _paragraph(tester);
    // Builds the widgets that are marked, and does not lay out or paint.
    void build() => tester.binding.buildOwner!.buildScope(tester.binding.rootElement!);

    plugin.color = _red;
    plugin.delegates.single.markNeedsAttributes();
    build();
    expect(paragraph.debugNeedsPaint, isTrue);
    expect(paragraph.debugNeedsLayout, isFalse);
    await tester.pump();

    plugin.word = 'hello';
    plugin.delegates.single.markNeedsAttributes();
    build();
    expect(paragraph.debugNeedsLayout, isTrue);
    await tester.pump();
    expect(_highlighted(paragraph.text, _red), <String>['hello']);
  });

  testWidgets('an attribute that only sets a color does not change the size of the text', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('');
    await tester.pumpWidget(
      _app(
        Center(
          child: _text(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[plugin]),
        ),
      ),
    );
    final Size size = tester.getSize(find.byType(RichText));

    plugin.word = 'lo wo';
    plugin.delegates.single.markNeedsAttributes();
    await tester.pump();
    expect(_highlighted(_paragraph(tester).text), <String>['lo wo']);
    expect(tester.getSize(find.byType(RichText)), size);
  });

  testWidgets('markNeedsAttributes in a lifecycle callback does not ask twice', (
    WidgetTester tester,
  ) async {
    final plugin = _AsksInCallbackPlugin();
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'one'), plugins: <TextPlugin>[plugin])),
    );
    expect(plugin.builds, 1);
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'two'), plugins: <TextPlugin>[plugin])),
    );
    expect(plugin.builds, 2);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('the attributes of plugins are applied in the order of the list', (
    WidgetTester tester,
  ) async {
    final first = _WordPlugin('hello world');
    final second = _OtherWordPlugin('lo wo', color: _red);
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[first, second])),
    );
    final RenderParagraph paragraph = _paragraph(tester);
    // The later plugin wins where both set the background.
    expect(_highlighted(paragraph.text), <String>['hel', 'rld']);
    expect(_highlighted(paragraph.text, _red), <String>['lo wo']);

    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[second, first])),
    );
    // The whole text has the background of the plugin that is last now. Text
    // with an equal style is one piece.
    expect(_highlighted(paragraph.text), <String>['hello world']);
    expect(_highlighted(paragraph.text, _red), isEmpty);
    // A change of the order adds and removes nobody.
    expect(first.lifecycle, <String>['add:hello world']);
    expect(second.lifecycle, <String>['add:hello world']);
  });

  testWidgets('only a plugin that is added or removed is told', (WidgetTester tester) async {
    final a = _WordPlugin('hello');
    final b = _OtherWordPlugin('world', color: _red);
    const span = TextSpan(text: 'hello world');
    await tester.pumpWidget(_app(_text(span, plugins: <TextPlugin>[a])));
    final RenderParagraph paragraph = _paragraph(tester);
    final TextDelegate delegateOfA = a.delegates.single;

    await tester.pumpWidget(_app(_text(span, plugins: <TextPlugin>[a, b])));
    expect(a.delegates.single, same(delegateOfA));
    expect(a.lifecycle, <String>['add:hello world']);
    expect(b.log.first, 'add:hello world');
    expect(_highlighted(paragraph.text, _red), <String>['world']);

    await tester.pumpWidget(_app(_text(span, plugins: <TextPlugin>[b])));
    expect(a.log.last, 'remove:hello world');
    expect(a.delegates, isEmpty);
    expect(_highlighted(paragraph.text), isEmpty);
    expect(_highlighted(paragraph.text, _red), <String>['world']);

    // The last plugin is removed: the text is the text of the app again.
    await tester.pumpWidget(_app(_text(span)));
    expect(b.log.last, 'remove:hello world');
    expect(paragraph.text, same(span));
  });

  testWidgets('the same plugin twice in the list is one delegate', (WidgetTester tester) async {
    final plugin = _WordPlugin('hello');
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[plugin, plugin])),
    );
    expect(plugin.log, <String>['add:hello world', 'build:hello world']);
    expect(plugin.delegates, hasLength(1));
  });

  testWidgets('a text that leaves the tree is removed from its plugins', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('');
    await tester.pumpWidget(
      _app(_text(const TextSpan(text: 'hello'), plugins: <TextPlugin>[plugin])),
    );
    final TextDelegate delegate = plugin.delegates.single;

    await tester.pumpWidget(_app(const SizedBox()));
    expect(plugin.log, <String>['add:hello', 'build:hello', 'remove:hello']);
    // A delegate that is gone still has the text that it had.
    expect(delegate.text, 'hello');
  });

  testWidgets('a text that moves in the tree is removed and added again', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('one');
    final GlobalKey key = GlobalKey();
    final Widget text = _text(
      const TextSpan(text: 'one'),
      plugins: <TextPlugin>[plugin],
      key: key,
    );
    await tester.pumpWidget(_app(text));
    await tester.pumpWidget(_app(Center(child: text)));

    expect(plugin.lifecycle, <String>['add:one', 'remove:one', 'add:one']);
    expect(plugin.delegates, hasLength(1));
    expect(_highlighted(_paragraph(tester).text), <String>['one']);
  });

  testWidgets('a kept-alive item that scrolls out of view stays with its plugins', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('');
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _app(
        ListView.builder(
          controller: controller,
          itemExtent: 100,
          itemCount: 200,
          itemBuilder: (BuildContext context, int index) {
            final Widget text = _text(TextSpan(text: 'item $index'), plugins: <TextPlugin>[plugin]);
            return index == 2 ? _KeptAlive(child: text) : text;
          },
        ),
      ),
    );
    final TextDelegate delegate = plugin.delegateOf('item 2');

    controller.jumpTo(5000);
    await tester.pump();
    // The items around it are gone. The kept-alive item is not built and not
    // shown, but its widget is still there, and so is its delegate.
    expect(plugin.lifecycle, contains('remove:item 1'));
    expect(plugin.lifecycle, isNot(contains('remove:item 2')));

    controller.jumpTo(0);
    await tester.pump();
    expect(plugin.lifecycle.where((String entry) => entry == 'add:item 2'), hasLength(1));
    expect(plugin.delegateOf('item 2'), same(delegate));
  });

  testWidgets('a delegate has the text of the app', (WidgetTester tester) async {
    final plugin = _WordPlugin('today');
    const span = TextSpan(
      children: <InlineSpan>[
        TextSpan(text: 'Buy '),
        WidgetSpan(child: SizedBox()),
        TextSpan(text: ' GOOG', semanticsLabel: 'Alphabet'),
        TextSpan(text: ' today'),
      ],
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.rtl,
        child: _text(span, plugins: <TextPlugin>[plugin]),
      ),
    );
    final TextDelegate delegate = plugin.delegates.single;
    // The inline widget is one character, and the semantics label is not
    // used.
    expect(delegate.text, 'Buy \uFFFC GOOG today');
    // The delegate keeps the text of the app, also after attributes are applied.
    expect(_paragraph(tester).text, isNot(same(span)));
    expect(delegate.text, 'Buy \uFFFC GOOG today');
  });

  testWidgets('an attribute around an inline widget keeps the widget', (WidgetTester tester) async {
    final plugin = _WordPlugin('aa');
    const childKey = Key('child');
    await tester.pumpWidget(
      _app(
        _text(
          const TextSpan(
            children: <InlineSpan>[
              TextSpan(text: 'aa'),
              WidgetSpan(child: SizedBox(key: childKey, width: 20, height: 20)),
              TextSpan(text: 'aa'),
            ],
          ),
          plugins: <TextPlugin>[plugin],
        ),
      ),
    );
    expect(_highlighted(_paragraph(tester).text), <String>['aa', 'aa']);
    expect(find.byKey(childKey), findsOneWidget);
    expect(tester.getSize(find.byKey(childKey)), const Size(20, 20));
  });

  testWidgets('a span with a recognizer is not split, and its recognizer still gets a tap', (
    WidgetTester tester,
  ) async {
    var taps = 0;
    final recognizer = TapGestureRecognizer()..onTap = () => taps += 1;
    addTearDown(recognizer.dispose);
    final plugin = _WordPlugin('link');
    await tester.pumpWidget(
      _app(
        Align(
          alignment: Alignment.topLeft,
          child: _text(
            TextSpan(
              children: <InlineSpan>[
                const TextSpan(text: 'a link, '),
                TextSpan(text: 'the link', recognizer: recognizer),
              ],
            ),
            plugins: <TextPlugin>[plugin],
          ),
        ),
      ),
    );
    // Only the span without a recognizer has the attribute.
    expect(_highlighted(_paragraph(tester).text), <String>['link']);

    await tester.tapAt(tester.getTopRight(find.byType(RichText)) + const Offset(-5, 5));
    expect(taps, 1);
  });

  testWidgets('a highlight in a span with a locale splits the locale of the semantics label', (
    WidgetTester tester,
  ) async {
    // TODO(hannah-hyj): The render object builds semantics from the text that
    // it lays out, and adjacent attributes that are equal are not joined. So
    // an attribute in the middle of a span with a locale gives three locale
    // attributes. They should be joined to one.
    final SemanticsHandle handle = tester.ensureSemantics();
    final plugin = _WordPlugin('');
    await tester.pumpWidget(
      _app(
        _text(
          const TextSpan(text: 'bonjour', locale: Locale('fr')),
          plugins: <TextPlugin>[plugin],
        ),
      ),
    );
    List<TextRange> localeRanges() => <TextRange>[
      for (final StringAttribute attribute
          in tester.getSemantics(find.byType(RichText)).attributedLabel.attributes)
        attribute.range,
    ];
    expect(localeRanges(), const <TextRange>[TextRange(start: 0, end: 7)]);

    plugin.word = 'jo';
    plugin.delegates.single.markNeedsAttributes();
    await tester.pump();
    expect(localeRanges(), const <TextRange>[
      TextRange(start: 0, end: 3),
      TextRange(start: 3, end: 5),
      TextRange(start: 5, end: 7),
    ]);
    handle.dispose();
  });
}
