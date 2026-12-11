// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const Color _yellow = Color(0xFFFFFF00);
const Color _red = Color(0xFFFF0000);

/// A render object that uses the mixin and records the text it is given.
class _RenderTestText extends RenderBox with TextDelegateHostMixin {
  _RenderTestText(this._span, this._textDirection);

  InlineSpan _span;
  void updateSpan(InlineSpan value) {
    if (identical(_span, value)) {
      return;
    }
    _span = value;
    if (!updateTextDelegates()) {
      laidOut = value;
    }
  }

  TextDirection _textDirection;

  /// Every text that the mixin gave to this render object.
  final List<InlineSpan> applied = <InlineSpan>[];

  /// The text that this render object would lay out.
  late InlineSpan laidOut = _span;

  @override
  InlineSpan get textSpan => _span;

  TextDirection get textDirection => _textDirection;

  @override
  void applyAttributedTextSpan(InlineSpan span) {
    applied.add(span);
    laidOut = span;
    markNeedsPaint();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.smallest;
}

class _TestText extends LeafRenderObjectWidget {
  const _TestText(this.span, {this.plugins, super.key});

  final InlineSpan span;
  final List<TextPlugin>? plugins;

  @override
  _RenderTestText createRenderObject(BuildContext context) {
    return _RenderTestText(span, Directionality.of(context))..textPlugins = plugins;
  }

  @override
  void updateRenderObject(BuildContext context, _RenderTestText renderObject) {
    renderObject
      .._textDirection = Directionality.of(context)
      ..updateSpan(span)
      ..textPlugins = plugins;
  }
}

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

/// Defers a call from a lifecycle callback.
class _DeferringPlugin extends TextPlugin {
  final List<String> log = <String>[];

  @override
  void didAddText(TextDelegate delegate) {
    log.add('add');
    TextPlugin.deferToEndOfFrame(() => log.add('deferred'));
  }

  @override
  List<TextAttribute> buildAttributes(TextDelegate delegate) {
    log.add('build');
    return const <TextAttribute>[];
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

_RenderTestText _renderObject(WidgetTester tester) {
  return tester.renderObject<_RenderTestText>(find.byType(_TestText));
}

void main() {
  testWidgets('a plugin is told about the text, then asked, and attributes are applied', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('world');
    const span = TextSpan(text: 'hello world');
    await tester.pumpWidget(_app(_TestText(span, plugins: <TextPlugin>[plugin])));
    final _RenderTestText renderObject = _renderObject(tester);

    expect(plugin.log, <String>['add:hello world', 'build:hello world']);
    // The render object is given the attributed text.
    expect(renderObject.applied, hasLength(1));
    expect(_highlighted(renderObject.laidOut), <String>['world']);
    expect(renderObject.laidOut.toPlainText(), 'hello world');
    // Its own text is still the text of the app.
    expect(renderObject.textSpan, same(span));
    expect(plugin.delegates.single.text, 'hello world');
  });

  testWidgets('a text with no attributes is given as it is', (WidgetTester tester) async {
    final plugin = _WordPlugin('');
    const span = TextSpan(text: 'hello world');
    await tester.pumpWidget(_app(_TestText(span, plugins: <TextPlugin>[plugin])));
    expect(_renderObject(tester).laidOut, same(span));
  });

  testWidgets('without plugins the mixin does nothing', (WidgetTester tester) async {
    const span = TextSpan(text: 'hello world');
    await tester.pumpWidget(_app(const _TestText(span)));
    final _RenderTestText renderObject = _renderObject(tester);
    expect(renderObject.applied, isEmpty);

    const other = TextSpan(text: 'other');
    await tester.pumpWidget(_app(const _TestText(other)));
    expect(renderObject.applied, isEmpty);
    expect(renderObject.laidOut, same(other));
  });

  testWidgets('didUpdateText is for a change of the plain text only', (WidgetTester tester) async {
    final plugin = _WordPlugin('world');
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[plugin])),
    );
    final _RenderTestText renderObject = _renderObject(tester);
    plugin.log.clear();

    // The same characters with another style: no callback. The attributes
    // are asked for again, and are applied to the new text.
    const restyled = TextSpan(text: 'hello world', style: TextStyle(fontSize: 20));
    await tester.pumpWidget(_app(_TestText(restyled, plugins: <TextPlugin>[plugin])));
    expect(plugin.log, <String>['build:hello world']);
    expect(_highlighted(renderObject.laidOut), <String>['world']);
    expect((renderObject.laidOut as TextSpan).style, const TextStyle(fontSize: 20));
    plugin.log.clear();

    // Other characters.
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'small world'), plugins: <TextPlugin>[plugin])),
    );
    expect(plugin.log, <String>['update:small world', 'build:small world']);
    expect(renderObject.laidOut.toPlainText(), 'small world');
    expect(_highlighted(renderObject.laidOut), <String>['world']);
  });

  testWidgets('markNeedsAttributes during buildAttributes is an error', (
    WidgetTester tester,
  ) async {
    final plugin = _MarksWhileBuildingPlugin();
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'one'), plugins: <TextPlugin>[plugin])),
    );
    expect(tester.takeException(), isNull);

    plugin.mark = true;
    // Asked from outside of buildAttributes, which is allowed. The plugin is
    // then asked for its attributes, and asks again from there.
    plugin.delegates.single.markNeedsAttributes();
    await tester.pump();
    final Object? exception = tester.takeException();
    expect(exception, isFlutterError);
    expect(
      (exception! as FlutterError).message,
      contains('markNeedsAttributes() was called during TextPlugin.buildAttributes()'),
    );
    plugin.mark = false;
  });

  testWidgets('markNeedsAttributes after didRemoveText does nothing', (WidgetTester tester) async {
    final plugin = _WordPlugin('');
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'one'), plugins: <TextPlugin>[plugin])),
    );
    final TextDelegate delegate = plugin.delegates.single;
    await tester.pumpWidget(_app(const SizedBox()));
    expect(plugin.log.last, 'remove:one');

    delegate.markNeedsAttributes();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('markNeedsAttributes asks one text again, before the next frame is built', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('');
    await tester.pumpWidget(
      _app(
        Column(
          children: <Widget>[
            _TestText(
              const TextSpan(text: 'first text'),
              plugins: <TextPlugin>[plugin],
              key: const ValueKey<int>(1),
            ),
            _TestText(
              const TextSpan(text: 'second text'),
              plugins: <TextPlugin>[plugin],
              key: const ValueKey<int>(2),
            ),
          ],
        ),
      ),
    );
    final _RenderTestText first = tester.renderObject(find.byKey(const ValueKey<int>(1)));
    final _RenderTestText second = tester.renderObject(find.byKey(const ValueKey<int>(2)));
    plugin.log.clear();

    plugin.word = 'text';
    plugin.delegateOf('first text').markNeedsAttributes();
    // Nothing happens before the frame, so that code that runs after the call
    // still finds the text as it was laid out.
    expect(plugin.log, isEmpty);
    expect(_highlighted(first.laidOut), isEmpty);

    await tester.pump();
    expect(plugin.log, <String>['build:first text']);
    expect(_highlighted(first.laidOut), <String>['text']);
    expect(_highlighted(second.laidOut), isEmpty);
  });

  testWidgets('equal attributes leave the text alone', (WidgetTester tester) async {
    final plugin = _WordPlugin('world');
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[plugin])),
    );
    final _RenderTestText renderObject = _renderObject(tester);
    expect(renderObject.applied, hasLength(1));

    plugin.delegates.single.markNeedsAttributes();
    await tester.pump();
    expect(plugin.log.last, 'build:hello world');
    expect(renderObject.applied, hasLength(1));

    // Other attributes.
    plugin.color = _red;
    plugin.delegates.single.markNeedsAttributes();
    await tester.pump();
    expect(renderObject.applied, hasLength(2));
    expect(_highlighted(renderObject.laidOut, _red), <String>['world']);
  });

  testWidgets('markNeedsAttributes from an animation is answered in the frame of its tick', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('pulse');
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'pulse'), plugins: <TextPlugin>[plugin])),
    );
    final _RenderTestText renderObject = _renderObject(tester);
    var tick = 0;
    final Ticker ticker = tester.createTicker((Duration elapsed) {
      tick += 1;
      plugin.color = Color.fromARGB(255, 0, 0, tick);
      plugin.delegates.single.markNeedsAttributes();
    });
    addTearDown(ticker.dispose);
    ticker.start();
    for (var frame = 1; frame <= 4; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tick, frame);
      // The text of this frame has the color of this frame's tick.
      expect(_highlighted(renderObject.laidOut, Color.fromARGB(255, 0, 0, frame)), <String>[
        'pulse',
      ]);
    }
    ticker.stop();
  });

  testWidgets('markNeedsAttributes in a lifecycle callback does not ask twice', (
    WidgetTester tester,
  ) async {
    final plugin = _AsksInCallbackPlugin();
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'one'), plugins: <TextPlugin>[plugin])),
    );
    expect(plugin.builds, 1);
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'two'), plugins: <TextPlugin>[plugin])),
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
      _app(_TestText(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[first, second])),
    );
    final _RenderTestText renderObject = _renderObject(tester);
    // The later plugin wins where both set the background.
    expect(_highlighted(renderObject.laidOut), <String>['hel', 'rld']);
    expect(_highlighted(renderObject.laidOut, _red), <String>['lo wo']);

    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[second, first])),
    );
    // The whole text has the background of the plugin that is last now. Text
    // with an equal style is one piece.
    expect(_highlighted(renderObject.laidOut), <String>['hello world']);
    expect(_highlighted(renderObject.laidOut, _red), isEmpty);
    // A change of the order adds and removes nobody.
    expect(first.log.where((String entry) => !entry.startsWith('build:')), <String>[
      'add:hello world',
    ]);
    expect(second.log.where((String entry) => !entry.startsWith('build:')), <String>[
      'add:hello world',
    ]);
  });

  testWidgets('only a plugin that is added or removed is told', (WidgetTester tester) async {
    final a = _WordPlugin('hello');
    final b = _OtherWordPlugin('world', color: _red);
    const span = TextSpan(text: 'hello world');
    await tester.pumpWidget(_app(_TestText(span, plugins: <TextPlugin>[a])));
    final _RenderTestText renderObject = _renderObject(tester);
    final TextDelegate delegateOfA = a.delegates.single;

    await tester.pumpWidget(_app(_TestText(span, plugins: <TextPlugin>[a, b])));
    expect(a.delegates.single, same(delegateOfA));
    expect(a.log.where((String entry) => !entry.startsWith('build:')), <String>['add:hello world']);
    expect(b.log.first, 'add:hello world');
    expect(_highlighted(renderObject.laidOut, _red), <String>['world']);

    await tester.pumpWidget(_app(_TestText(span, plugins: <TextPlugin>[b])));
    expect(a.log.last, 'remove:hello world');
    expect(a.delegates, isEmpty);
    expect(_highlighted(renderObject.laidOut), isEmpty);
    expect(_highlighted(renderObject.laidOut, _red), <String>['world']);

    // The last plugin is removed: the text is the text of the app again.
    await tester.pumpWidget(_app(const _TestText(span)));
    expect(b.log.last, 'remove:hello world');
    expect(renderObject.laidOut, same(span));
  });

  testWidgets('the same plugin twice in the list is one delegate', (WidgetTester tester) async {
    final plugin = _WordPlugin('hello');
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'hello world'), plugins: <TextPlugin>[plugin, plugin])),
    );
    expect(plugin.log, <String>['add:hello world', 'build:hello world']);
    expect(plugin.delegates, hasLength(1));
  });

  testWidgets('a text that leaves the tree is removed from its plugins', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('');
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'hello'), plugins: <TextPlugin>[plugin])),
    );
    final TextDelegate delegate = plugin.delegates.single;

    await tester.pumpWidget(_app(const SizedBox()));
    expect(plugin.log, <String>['add:hello', 'build:hello', 'remove:hello']);
    // A call on a delegate that is gone does nothing.
    delegate.markNeedsAttributes();
    await tester.pump();
    expect(plugin.log, hasLength(3));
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
        child: _TestText(span, plugins: <TextPlugin>[plugin]),
      ),
    );
    final TextDelegate delegate = plugin.delegates.single;
    // The inline widget is one character, and the semantics label is not
    // used.
    expect(delegate.text, 'Buy \uFFFC GOOG today');
    // The delegate keeps the text of the app, also after attributes are applied.
    expect(_renderObject(tester).laidOut, isNot(same(span)));
    expect(delegate.text, 'Buy \uFFFC GOOG today');
    expect(_renderObject(tester).textSpan, same(span));
  });

  testWidgets('deferToEndOfFrame waits for the end of the frame, or runs right away', (
    WidgetTester tester,
  ) async {
    // Between frames.
    var ran = false;
    TextPlugin.deferToEndOfFrame(() => ran = true);
    expect(ran, isTrue);

    // In a lifecycle callback, which runs while the frame is built.
    final plugin = _DeferringPlugin();
    await tester.pumpWidget(
      _app(_TestText(const TextSpan(text: 'hello'), plugins: <TextPlugin>[plugin])),
    );
    expect(plugin.log, <String>['add', 'build', 'deferred']);
  });
}
