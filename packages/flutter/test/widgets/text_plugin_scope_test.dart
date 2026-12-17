// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const Color _yellow = Color(0xFFFFFF00);
const Color _red = Color(0xFFFF0000);

/// Gives every occurrence of [word] a background, and records what it is
/// told.
class _WordPlugin extends TextPlugin {
  _WordPlugin(this.word, {this.color = _yellow});

  final String word;
  final Color color;
  final List<String> log = <String>[];
  final Set<TextDelegate> delegates = <TextDelegate>{};

  /// The texts that this plugin has right now, sorted.
  List<String> get texts =>
      delegates.map((TextDelegate delegate) => delegate.text).toList()..sort();

  @override
  void didAddText(TextDelegate delegate) {
    delegates.add(delegate);
    log.add('add:${delegate.text}');
  }

  @override
  void didRemoveText(TextDelegate delegate) {
    delegates.remove(delegate);
    log.add('remove:${delegate.text}');
  }

  @override
  List<TextAttribute> buildAttributes(TextDelegate delegate) {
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
}

class _OtherWordPlugin extends _WordPlugin {
  _OtherWordPlugin(super.word, {super.color});
}

class _SubclassOfOtherWordPlugin extends _OtherWordPlugin {
  _SubclassOfOtherWordPlugin(super.word);
}

RenderParagraph _paragraph(WidgetTester tester, String text) {
  return tester.renderObject<RenderParagraph>(
    find.byWidgetPredicate(
      (Widget widget) => widget is RichText && widget.text.toPlainText() == text,
    ),
  );
}

/// The plugins that the text is given.
List<TextPlugin>? _pluginsOf(WidgetTester tester, String text) {
  final Element element = tester.element(
    find.byWidgetPredicate(
      (Widget widget) => widget is RichText && widget.text.toPlainText() == text,
    ),
  );
  final List<TextPlugin>? plugins =
      (element.widget as RichText).textPlugins ?? TextPluginScope.maybeOf(element);
  return plugins == null || plugins.isEmpty ? null : plugins;
}

/// The texts of the leaf spans that are laid out with [color] as background.
List<String> _highlighted(WidgetTester tester, String text, [Color color = _yellow]) {
  final out = <String>[];
  void visit(InlineSpan span, Color? inherited) {
    if (span is TextSpan) {
      final Color? background = span.style?.backgroundColor ?? inherited;
      if (span.text != null && background == color) {
        out.add(span.text!);
      }
      span.children?.forEach((InlineSpan child) => visit(child, background));
    }
  }

  visit(_paragraph(tester, text).text, null);
  return out;
}

Widget _app(Widget child) {
  return Directionality(textDirection: TextDirection.ltr, child: child);
}

void main() {
  testWidgets('a scope gives its plugins to every Text and RichText below it', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('world');
    await tester.pumpWidget(
      _app(
        Column(
          children: <Widget>[
            const Text('outside world'),
            TextPluginScope(
              plugins: <TextPlugin>[plugin],
              child: Column(
                children: <Widget>[
                  const Text('hello world'),
                  RichText(text: const TextSpan(text: 'world two')),
                  // Also a text that is deeper in the tree.
                  const Padding(padding: EdgeInsets.zero, child: Text('no match')),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    expect(plugin.texts, <String>['hello world', 'no match', 'world two']);
    expect(_highlighted(tester, 'hello world'), <String>['world']);
    expect(_highlighted(tester, 'world two'), <String>['world']);
    expect(_highlighted(tester, 'no match'), isEmpty);
    // The text outside of the scope has no plugins.
    expect(_pluginsOf(tester, 'outside world'), isNull);
    expect(_highlighted(tester, 'outside world'), isEmpty);
    // What the app reads back is the text that it wrote.
    expect(tester.widget<RichText>(find.byType(RichText).at(1)).text.toPlainText(), 'hello world');
  });

  testWidgets('without a scope a text has no plugins', (WidgetTester tester) async {
    await tester.pumpWidget(_app(const Text('hello world')));
    expect(_pluginsOf(tester, 'hello world'), isNull);
    expect(TextPluginScope.maybeOf(tester.element(find.byType(RichText))), isNull);
  });

  testWidgets('nested scopes add their plugins, the outer ones first', (WidgetTester tester) async {
    final outer = _WordPlugin('hello world');
    final inner = _OtherWordPlugin('lo wo', color: _red);
    await tester.pumpWidget(
      _app(
        TextPluginScope(
          plugins: <TextPlugin>[outer],
          child: Column(
            children: <Widget>[
              const Text('outer text'),
              TextPluginScope(plugins: <TextPlugin>[inner], child: const Text('hello world')),
            ],
          ),
        ),
      ),
    );
    expect(_pluginsOf(tester, 'outer text'), <TextPlugin>[outer]);
    expect(_pluginsOf(tester, 'hello world'), <TextPlugin>[outer, inner]);
    // The plugin of the inner scope is later, so it wins where both set the
    // background.
    expect(_highlighted(tester, 'hello world'), <String>['hel', 'rld']);
    expect(_highlighted(tester, 'hello world', _red), <String>['lo wo']);
    expect(inner.texts, <String>['hello world']);
    expect(outer.texts, <String>['hello world', 'outer text']);
  });

  testWidgets('a scope applies its plugins in the order of its list', (WidgetTester tester) async {
    final first = _WordPlugin('hello world');
    final second = _OtherWordPlugin('lo wo', color: _red);
    await tester.pumpWidget(
      _app(TextPluginScope(plugins: <TextPlugin>[first, second], child: const Text('hello world'))),
    );
    expect(_highlighted(tester, 'hello world', _red), <String>['lo wo']);

    await tester.pumpWidget(
      _app(TextPluginScope(plugins: <TextPlugin>[second, first], child: const Text('hello world'))),
    );
    expect(_pluginsOf(tester, 'hello world'), <TextPlugin>[second, first]);
    expect(_highlighted(tester, 'hello world', _red), isEmpty);
    // A change of the order adds and removes nobody.
    expect(first.log, <String>['add:hello world']);
    expect(second.log, <String>['add:hello world']);
  });

  testWidgets('a plugin of an inner scope replaces one of the same type', (
    WidgetTester tester,
  ) async {
    final outerWord = _WordPlugin('hello');
    final other = _OtherWordPlugin('world', color: _red);
    final innerWord = _WordPlugin('wor');
    await tester.pumpWidget(
      _app(
        TextPluginScope(
          plugins: <TextPlugin>[outerWord, other],
          child: Column(
            children: <Widget>[
              const Text('outer hello world'),
              TextPluginScope(plugins: <TextPlugin>[innerWord], child: const Text('hello world')),
            ],
          ),
        ),
      ),
    );
    expect(_pluginsOf(tester, 'outer hello world'), <TextPlugin>[outerWord, other]);
    // The inner plugin is ordered where the inner scope installs it: after
    // the other plugin of the outer scope, not where the outer one was.
    expect(_pluginsOf(tester, 'hello world'), <TextPlugin>[other, innerWord]);
    expect(outerWord.texts, <String>['outer hello world']);
    expect(innerWord.texts, <String>['hello world']);
    // The outer plugin of that type does not attribute the inner text.
    expect(_highlighted(tester, 'hello world'), <String>['wor']);
    expect(_highlighted(tester, 'hello world', _red), <String>['ld']);
  });

  testWidgets('the same instance twice in a list is used once', (WidgetTester tester) async {
    final plugin = _WordPlugin('hello');
    await tester.pumpWidget(
      _app(TextPluginScope(plugins: <TextPlugin>[plugin, plugin], child: const Text('hello'))),
    );
    expect(_pluginsOf(tester, 'hello'), <TextPlugin>[plugin]);
    expect(plugin.log, <String>['add:hello']);
  });

  testWidgets('exclude removes plugins of the exact type only', (WidgetTester tester) async {
    final word = _WordPlugin('a');
    final other = _OtherWordPlugin('b');
    final subclass = _SubclassOfOtherWordPlugin('c');
    await tester.pumpWidget(
      _app(
        TextPluginScope(
          plugins: <TextPlugin>[word, other, subclass],
          child: const Column(
            children: <Widget>[
              Text('all'),
              TextPluginScope.exclude(types: <Type>{_OtherWordPlugin}, child: Text('excluded')),
            ],
          ),
        ),
      ),
    );
    expect(_pluginsOf(tester, 'all'), <TextPlugin>[word, other, subclass]);
    // The subclass of the excluded type stays.
    expect(_pluginsOf(tester, 'excluded'), <TextPlugin>[word, subclass]);
    expect(other.texts, <String>['all']);
  });

  testWidgets('none removes every plugin, and a scope below it starts again', (
    WidgetTester tester,
  ) async {
    final word = _WordPlugin('a');
    final other = _OtherWordPlugin('b');
    await tester.pumpWidget(
      _app(
        TextPluginScope(
          plugins: <TextPlugin>[word, other],
          child: Column(
            children: <Widget>[
              const TextPluginScope.none(child: Text('none')),
              // Only this plugin: none, and a scope inside it.
              TextPluginScope.none(
                child: TextPluginScope(plugins: <TextPlugin>[other], child: const Text('only')),
              ),
            ],
          ),
        ),
      ),
    );
    expect(_pluginsOf(tester, 'none'), isNull);
    expect(_pluginsOf(tester, 'only'), <TextPlugin>[other]);
    expect(word.texts, isEmpty);
    expect(other.texts, <String>['only']);
  });

  testWidgets('RichText.textPlugins is used in place of the plugins of the scope', (
    WidgetTester tester,
  ) async {
    final scoped = _WordPlugin('hello');
    final direct = _OtherWordPlugin('world', color: _red);
    await tester.pumpWidget(
      _app(
        TextPluginScope(
          plugins: <TextPlugin>[scoped],
          child: Column(
            children: <Widget>[
              RichText(
                text: const TextSpan(text: 'hello world'),
                textPlugins: <TextPlugin>[direct],
              ),
              // An empty list opts a text out.
              RichText(
                text: const TextSpan(text: 'hello nobody'),
                textPlugins: const <TextPlugin>[],
              ),
            ],
          ),
        ),
      ),
    );
    expect(_pluginsOf(tester, 'hello world'), <TextPlugin>[direct]);
    expect(_highlighted(tester, 'hello world'), isEmpty);
    expect(_highlighted(tester, 'hello world', _red), <String>['world']);
    expect(_pluginsOf(tester, 'hello nobody'), isNull);
    expect(scoped.texts, isEmpty);
  });

  testWidgets('a change of the plugins tells only the plugin that is added or removed', (
    WidgetTester tester,
  ) async {
    final word = _WordPlugin('hello');
    final other = _OtherWordPlugin('world', color: _red);
    Widget build(List<TextPlugin> plugins) {
      return _app(TextPluginScope(plugins: plugins, child: const Text('hello world')));
    }

    await tester.pumpWidget(build(<TextPlugin>[word]));
    expect(word.log, <String>['add:hello world']);

    await tester.pumpWidget(build(<TextPlugin>[word, other]));
    expect(word.log, <String>['add:hello world']);
    expect(other.log, <String>['add:hello world']);
    expect(_highlighted(tester, 'hello world', _red), <String>['world']);

    await tester.pumpWidget(build(<TextPlugin>[other]));
    expect(word.log, <String>['add:hello world', 'remove:hello world']);
    expect(other.log, <String>['add:hello world']);
    expect(_highlighted(tester, 'hello world'), isEmpty);
  });

  testWidgets('a text that loses its scope is removed from the plugins, and keeps its state', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('hello');
    final GlobalKey textKey = GlobalKey();
    Widget build({required bool withPlugins}) {
      final Widget text = Text('hello', key: textKey);
      return _app(
        TextPluginScope(
          plugins: <TextPlugin>[plugin],
          // The same widget type in both cases, so the text below is kept.
          child: withPlugins
              ? TextPluginScope.exclude(types: const <Type>{}, child: text)
              : TextPluginScope.exclude(types: const <Type>{_WordPlugin}, child: text),
        ),
      );
    }

    await tester.pumpWidget(build(withPlugins: true));
    final RenderParagraph paragraph = _paragraph(tester, 'hello');
    expect(_highlighted(tester, 'hello'), <String>['hello']);

    await tester.pumpWidget(build(withPlugins: false));
    expect(_paragraph(tester, 'hello'), same(paragraph));
    expect(plugin.log, <String>['add:hello', 'remove:hello']);
    expect(_highlighted(tester, 'hello'), isEmpty);

    await tester.pumpWidget(build(withPlugins: true));
    expect(plugin.log, <String>['add:hello', 'remove:hello', 'add:hello']);
    expect(_highlighted(tester, 'hello'), <String>['hello']);
  });

  testWidgets('a text that leaves the tree is removed from its plugins', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('hello');
    await tester.pumpWidget(
      _app(TextPluginScope(plugins: <TextPlugin>[plugin], child: const Text('hello'))),
    );
    await tester.pumpWidget(
      _app(TextPluginScope(plugins: <TextPlugin>[plugin], child: const SizedBox())),
    );
    expect(plugin.log, <String>['add:hello', 'remove:hello']);
    expect(plugin.delegates, isEmpty);
  });

  testWidgets('a scope shows its plugins in its diagnostics', (WidgetTester tester) async {
    final plugin = _WordPlugin('hello');
    final builder = DiagnosticPropertiesBuilder();
    TextPluginScope(
      plugins: <TextPlugin>[plugin],
      child: const SizedBox(),
    ).debugFillProperties(builder);
    expect(builder.properties.map((DiagnosticsNode node) => node.name), contains('plugins'));

    final noneBuilder = DiagnosticPropertiesBuilder();
    const TextPluginScope.none(child: SizedBox()).debugFillProperties(noneBuilder);
    expect(
      noneBuilder.properties
          .where((DiagnosticsNode node) => !node.isFiltered(DiagnosticLevel.info))
          .map((DiagnosticsNode node) => node.toString()),
      <String>['removes all plugins'],
    );
  });
}
