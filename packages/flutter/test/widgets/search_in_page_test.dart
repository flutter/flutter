// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const Color _match = Color(0xFFFFFF00);
const Color _active = Color(0xFFFF8800);

SearchInPagePlugin _plugin({String query = ''}) {
  return SearchInPagePlugin(
    query: query,
    matchStyle: const TextStyle(backgroundColor: _match),
    activeMatchStyle: const TextStyle(backgroundColor: _active),
  );
}

RenderParagraph _paragraph(WidgetTester tester, String text) {
  return tester.renderObject<RenderParagraph>(
    find.byWidgetPredicate(
      (Widget widget) => widget is RichText && widget.text.toPlainText() == text,
    ),
  );
}

/// The parts of [span] that have [color] as background.
List<String> _highlightedIn(InlineSpan span, Color color) {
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

  visit(span, null);
  return out;
}

/// The parts of [text] that are laid out with [color] as background.
List<String> _highlighted(WidgetTester tester, String text, Color color) {
  return _highlightedIn(_paragraph(tester, text).text, color);
}

/// The texts of the matches that the last search action found.
List<String> _textsOfMatches(SearchInPagePlugin plugin) {
  return <String>[for (final SearchMatch match in plugin.matches) match.delegate.text];
}

Widget _page(SearchInPagePlugin plugin, List<Widget> children, {ScrollController? controller}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: TextPluginScope(
      plugins: <TextPlugin>[plugin],
      child: SingleChildScrollView(
        controller: controller,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      ),
    ),
  );
}

/// One text with a match for each number, with a key, so that a text can be
/// taken out of the page and the others stay.
List<Widget> _cats(List<int> numbers) {
  return <Widget>[
    for (final int number in numbers) Text('cat $number', key: ValueKey<int>(number)),
  ];
}

void main() {
  testWidgets('highlights every match, and the first one is active', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    await tester.pumpWidget(
      _page(plugin, const <Widget>[Text('a cat and a cat'), Text('no match'), Text('one Cat')]),
    );
    plugin.query = 'cat';
    await tester.pump();

    expect(plugin.matchCount, 3);
    expect(plugin.activeMatchIndex, 0);
    expect(plugin.activeMatch!.delegate.text, 'a cat and a cat');
    expect(plugin.activeMatch!.range, const TextRange(start: 2, end: 5));
    expect(_highlighted(tester, 'a cat and a cat', _active), <String>['cat']);
    expect(_highlighted(tester, 'a cat and a cat', _match), <String>['cat']);
    // Not case sensitive by default.
    expect(_highlighted(tester, 'one Cat', _match), <String>['Cat']);
    expect(_highlighted(tester, 'no match', _match), isEmpty);
  });

  testWidgets('an empty query matches nothing', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat')]));
    expect(plugin.matchCount, 0);
    expect(plugin.activeMatch, isNull);
    expect(plugin.activeMatchIndex, -1);
    expect(
      _paragraph(tester, 'a cat').text,
      same(tester.widget<RichText>(find.byType(RichText)).text),
    );
  });

  testWidgets('a new query searches every text again and notifies', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat'), Text('a dog')]));
    var notifications = 0;
    plugin.addListener(() => notifications += 1);

    plugin.query = 'cat';
    expect(notifications, 1);
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatch!.delegate.text, 'a cat');
    await tester.pump();
    expect(_highlighted(tester, 'a cat', _active), <String>['cat']);

    plugin.query = 'dog';
    expect(notifications, 2);
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatch!.delegate.text, 'a dog');
    await tester.pump();
    expect(_highlighted(tester, 'a cat', _match), isEmpty);
    expect(_highlighted(tester, 'a cat', _active), isEmpty);
    expect(_highlighted(tester, 'a dog', _active), <String>['dog']);

    // The same query again does nothing.
    plugin.query = 'dog';
    expect(notifications, 2);
  });

  testWidgets('caseSensitive', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('Cat cat CAT')]));
    plugin.query = 'cat';
    await tester.pump();
    expect(plugin.matchCount, 3);
    expect(_highlighted(tester, 'Cat cat CAT', _active), <String>['Cat']);

    // The active match is no longer a match, so the first match is active.
    plugin.caseSensitive = true;
    await tester.pump();
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatchIndex, 0);
    expect(_highlighted(tester, 'Cat cat CAT', _active), <String>['cat']);
  });

  testWidgets('a change of caseSensitive keeps the active match if it is still a match', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('Cat cat CAT')]));
    plugin.query = 'cat';
    plugin.nextMatch();
    await tester.pump();
    expect(plugin.activeMatchIndex, 1);
    var notifications = 0;
    plugin.addListener(() => notifications += 1);

    plugin.caseSensitive = true;
    await tester.pump();
    expect(notifications, 1);
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatchIndex, 0);
    expect(plugin.activeMatch!.range, const TextRange(start: 4, end: 7));
    expect(_highlighted(tester, 'Cat cat CAT', _active), <String>['cat']);
    expect(_highlighted(tester, 'Cat cat CAT', _match), isEmpty);

    plugin.caseSensitive = false;
    await tester.pump();
    expect(notifications, 2);
    expect(plugin.matchCount, 3);
    expect(plugin.activeMatchIndex, 1);
    expect(_highlighted(tester, 'Cat cat CAT', _active), <String>['cat']);
    expect(_highlighted(tester, 'Cat cat CAT', _match), <String>['Cat', 'CAT']);
  });

  testWidgets('nextMatch and previousMatch go through the page in document order, and wrap', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('cat one'), Text('cat two cat')]));
    plugin.query = 'cat';
    await tester.pump();
    var notifications = 0;
    plugin.addListener(() => notifications += 1);

    plugin.nextMatch();
    await tester.pump();
    expect(notifications, 1);
    expect(plugin.activeMatchIndex, 1);
    // The highlight moved from the first text to the second.
    expect(_highlighted(tester, 'cat one', _active), isEmpty);
    expect(_highlighted(tester, 'cat one', _match), <String>['cat']);
    expect(_highlighted(tester, 'cat two cat', _active), <String>['cat']);

    plugin.nextMatch();
    expect(plugin.activeMatchIndex, 2);
    plugin.nextMatch();
    expect(plugin.activeMatchIndex, 0);
    plugin.previousMatch();
    expect(plugin.activeMatchIndex, 2);
    await tester.pump();
    expect(plugin.activeMatch!.range, const TextRange(start: 8, end: 11));
  });

  testWidgets('nextMatch scrolls the active match into view', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _page(plugin, const <Widget>[
        Text('cat at the top'),
        SizedBox(height: 3000),
        Text('cat at the bottom'),
      ], controller: controller),
    );
    plugin.query = 'cat';
    await tester.pump();
    expect(controller.offset, 0);

    plugin.nextMatch();
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    expect(tester.getRect(find.text('cat at the bottom')).bottom, lessThanOrEqualTo(600));
  });

  group('between two search actions', () {
    testWidgets('a query that the plugin is created with is highlighted, and no match is active', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = _plugin(query: 'cat');
      addTearDown(plugin.dispose);
      await tester.pumpWidget(_page(plugin, const <Widget>[Text('first cat'), Text('second cat')]));
      await tester.pump();

      // The matches are highlighted. No search action ran, so there is no
      // result and no active match.
      expect(_highlighted(tester, 'first cat', _match), <String>['cat']);
      expect(_highlighted(tester, 'second cat', _match), <String>['cat']);
      expect(_highlighted(tester, 'first cat', _active), isEmpty);
      expect(_highlighted(tester, 'second cat', _active), isEmpty);
      expect(plugin.matchCount, 0);
      expect(plugin.matches, isEmpty);
      expect(plugin.activeMatch, isNull);
      expect(plugin.activeMatchIndex, -1);

      // With no active match, next starts at the first match.
      plugin.nextMatch();
      await tester.pump();
      expect(plugin.matchCount, 2);
      expect(plugin.activeMatchIndex, 0);
      expect(_highlighted(tester, 'first cat', _active), <String>['cat']);
    });

    testWidgets('with no active match, previousMatch starts at the last match', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = _plugin(query: 'cat');
      addTearDown(plugin.dispose);
      await tester.pumpWidget(
        _page(plugin, const <Widget>[Text('first cat'), Text('second cat'), Text('third cat')]),
      );

      plugin.previousMatch();
      await tester.pump();
      expect(plugin.matchCount, 3);
      expect(plugin.activeMatchIndex, 2);
      expect(_highlighted(tester, 'third cat', _active), <String>['cat']);
    });

    testWidgets('a text that appears is highlighted, and the result waits for a search action', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = _plugin();
      addTearDown(plugin.dispose);
      await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat')]));
      plugin.query = 'cat';
      await tester.pump();
      var notifications = 0;
      plugin.addListener(() => notifications += 1);

      await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat'), Text('second cat')]));
      // The new match is highlighted in the frame in which its text is built.
      expect(_highlighted(tester, 'second cat', _match), <String>['cat']);
      await tester.pump();
      // Nobody is notified, during the frame or after it, and the result is
      // the one of the last search action.
      expect(notifications, 0);
      expect(plugin.matchCount, 1);
      expect(_textsOfMatches(plugin), <String>['a cat']);
      expect(plugin.activeMatchIndex, 0);

      // A search action counts again.
      plugin.nextMatch();
      expect(notifications, 1);
      expect(plugin.matchCount, 2);
      expect(_textsOfMatches(plugin), <String>['a cat', 'second cat']);
      expect(plugin.activeMatchIndex, 1);
    });

    testWidgets('a text that goes away does not change the result', (WidgetTester tester) async {
      final SearchInPagePlugin plugin = _plugin();
      addTearDown(plugin.dispose);
      await tester.pumpWidget(_page(plugin, const <Widget>[Text('first cat'), Text('second cat')]));
      plugin.query = 'cat';
      await tester.pump();
      var notifications = 0;
      plugin.addListener(() => notifications += 1);

      await tester.pumpWidget(_page(plugin, const <Widget>[Text('first cat')]));
      await tester.pump();
      expect(notifications, 0);
      expect(plugin.matchCount, 2);
      expect(plugin.activeMatchIndex, 0);
      expect(_highlighted(tester, 'first cat', _active), <String>['cat']);

      plugin.nextMatch();
      expect(notifications, 1);
      expect(plugin.matchCount, 1);
      expect(plugin.activeMatchIndex, 0);
    });

    testWidgets('a text that appears above the active match does not take the highlight', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = _plugin();
      addTearDown(plugin.dispose);
      await tester.pumpWidget(_page(plugin, const <Widget>[SizedBox(), Text('lower cat')]));
      plugin.query = 'cat';
      await tester.pump();
      expect(plugin.activeMatch!.delegate.text, 'lower cat');

      await tester.pumpWidget(_page(plugin, const <Widget>[Text('upper cat'), Text('lower cat')]));
      await tester.pump();
      expect(_highlighted(tester, 'upper cat', _match), <String>['cat']);
      expect(_highlighted(tester, 'upper cat', _active), isEmpty);
      expect(_highlighted(tester, 'lower cat', _active), <String>['cat']);
      expect(plugin.matchCount, 1);
      expect(plugin.activeMatchIndex, 0);

      // The next search action counts again, and goes on from the active
      // match.
      plugin.previousMatch();
      await tester.pump();
      expect(plugin.matchCount, 2);
      expect(plugin.activeMatchIndex, 0);
      expect(plugin.activeMatch!.delegate.text, 'upper cat');
      expect(_highlighted(tester, 'upper cat', _active), <String>['cat']);
      expect(_highlighted(tester, 'lower cat', _active), isEmpty);
    });

    testWidgets('the highlight of the active match stays in a text whose characters change', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = _plugin();
      addTearDown(plugin.dispose);
      await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat'), Text('other cat')]));
      plugin.query = 'cat';
      await tester.pump();
      expect(_highlighted(tester, 'a cat', _active), <String>['cat']);

      // The match moves inside the text. The highlight is right in this frame.
      await tester.pumpWidget(_page(plugin, const <Widget>[Text('now a cat'), Text('other cat')]));
      expect(_highlighted(tester, 'now a cat', _active), <String>['cat']);
      expect(_highlighted(tester, 'other cat', _active), isEmpty);
      // The result is still the one of the last search action.
      expect(plugin.activeMatch!.range, const TextRange(start: 2, end: 5));

      // The next search action goes on from the match that has the highlight.
      plugin.nextMatch();
      await tester.pump();
      expect(plugin.activeMatch!.delegate.text, 'other cat');
      plugin.previousMatch();
      await tester.pump();
      expect(plugin.activeMatch!.delegate.text, 'now a cat');
      expect(plugin.activeMatch!.range, const TextRange(start: 6, end: 9));
    });

    testWidgets('when the text of the active match loses its match, no match is active', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = _plugin();
      addTearDown(plugin.dispose);
      await tester.pumpWidget(
        _page(plugin, const <Widget>[Text('a cat'), Text('other cat'), Text('third cat')]),
      );
      plugin.query = 'cat';
      await tester.pump();
      expect(plugin.activeMatchIndex, 0);

      await tester.pumpWidget(
        _page(plugin, const <Widget>[Text('a dog'), Text('other cat'), Text('third cat')]),
      );
      await tester.pump();
      // No other match takes the highlight, and the result does not change.
      expect(_highlighted(tester, 'other cat', _active), isEmpty);
      expect(_highlighted(tester, 'third cat', _active), isEmpty);
      expect(_highlighted(tester, 'other cat', _match), <String>['cat']);
      expect(plugin.matchCount, 3);
      expect(plugin.activeMatchIndex, 0);

      // Next goes to the match that is now at the place of the old one.
      plugin.nextMatch();
      await tester.pump();
      expect(plugin.matchCount, 2);
      expect(plugin.activeMatchIndex, 0);
      expect(plugin.activeMatch!.delegate.text, 'other cat');
      expect(_highlighted(tester, 'other cat', _active), <String>['cat']);
    });

    // Searches four texts, makes the match of [active] the active one, and
    // then takes that text out of the page.
    Future<SearchInPagePlugin> pumpWithoutActive(WidgetTester tester, int active) async {
      final SearchInPagePlugin plugin = _plugin();
      addTearDown(plugin.dispose);
      await tester.pumpWidget(_page(plugin, _cats(<int>[1, 2, 3, 4])));
      plugin.query = 'cat';
      for (var i = 1; i < active; i += 1) {
        plugin.nextMatch();
      }
      await tester.pump();
      expect(plugin.activeMatch!.delegate.text, 'cat $active');
      expect(_highlighted(tester, 'cat $active', _active), <String>['cat']);

      final rest = <int>[1, 2, 3, 4]..remove(active);
      await tester.pumpWidget(_page(plugin, _cats(rest)));
      await tester.pump();
      // No match has the highlight, and the result does not change.
      for (final number in rest) {
        expect(_highlighted(tester, 'cat $number', _active), isEmpty);
        expect(_highlighted(tester, 'cat $number', _match), <String>['cat']);
      }
      expect(plugin.matchCount, 4);
      expect(plugin.activeMatchIndex, active - 1);
      return plugin;
    }

    testWidgets('after the text of the active match is gone, next goes to the match at its place', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = await pumpWithoutActive(tester, 3);
      plugin.nextMatch();
      await tester.pump();
      expect(plugin.matchCount, 3);
      expect(plugin.activeMatchIndex, 2);
      expect(plugin.activeMatch!.delegate.text, 'cat 4');
      expect(_highlighted(tester, 'cat 4', _active), <String>['cat']);
    });

    testWidgets('after the text of the active match is gone, previous goes to the match before', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = await pumpWithoutActive(tester, 3);
      plugin.previousMatch();
      await tester.pump();
      expect(plugin.matchCount, 3);
      expect(plugin.activeMatchIndex, 1);
      expect(plugin.activeMatch!.delegate.text, 'cat 2');
      expect(_highlighted(tester, 'cat 2', _active), <String>['cat']);
    });

    testWidgets('the place of an active match that is gone wraps around at the ends', (
      WidgetTester tester,
    ) async {
      // The last match is gone. After the last place comes the first.
      SearchInPagePlugin plugin = await pumpWithoutActive(tester, 4);
      plugin.nextMatch();
      expect(plugin.activeMatchIndex, 0);
      expect(plugin.activeMatch!.delegate.text, 'cat 1');

      // The first match is gone. Before the first place comes the last.
      plugin = await pumpWithoutActive(tester, 1);
      plugin.previousMatch();
      expect(plugin.activeMatchIndex, 2);
      expect(plugin.activeMatch!.delegate.text, 'cat 4');
    });

    testWidgets('an active match that a lazy list disposes does not get the highlight back', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = _plugin();
      addTearDown(plugin.dispose);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: TextPluginScope(
            plugins: <TextPlugin>[plugin],
            child: ListView.builder(
              controller: controller,
              itemExtent: 100,
              itemCount: 100,
              itemBuilder: (BuildContext context, int index) => Text('cat $index'),
            ),
          ),
        ),
      );
      plugin.query = 'cat';
      await tester.pump();
      final int count = plugin.matchCount;
      expect(count, lessThan(100));
      expect(plugin.activeMatch!.delegate.text, 'cat 0');
      expect(_highlighted(tester, 'cat 0', _active), <String>['cat']);

      // The item of the active match is scrolled away, and the list disposes
      // it. The result does not change.
      controller.jumpTo(5000);
      await tester.pump();
      expect(find.text('cat 0', skipOffstage: false), findsNothing);
      expect(plugin.matchCount, count);
      expect(plugin.activeMatchIndex, 0);

      // The item comes back as a new text. Its match has the ordinary
      // highlight.
      controller.jumpTo(0);
      await tester.pump();
      expect(_highlighted(tester, 'cat 0', _match), <String>['cat']);
      expect(_highlighted(tester, 'cat 0', _active), isEmpty);
      expect(plugin.activeMatchIndex, 0);

      // The next search action takes the match at the place of the old one.
      plugin.nextMatch();
      await tester.pump();
      expect(plugin.matchCount, count);
      expect(plugin.activeMatchIndex, 0);
      expect(_highlighted(tester, 'cat 0', _active), <String>['cat']);
    });

    testWidgets('when every match is gone, the next search action finds none', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = _plugin();
      addTearDown(plugin.dispose);
      await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat')]));
      plugin.query = 'cat';
      await tester.pump();
      expect(plugin.matchCount, 1);

      await tester.pumpWidget(_page(plugin, const <Widget>[Text('a dog')]));
      await tester.pump();
      expect(plugin.matchCount, 1);
      var notifications = 0;
      plugin.addListener(() => notifications += 1);

      plugin.nextMatch();
      expect(notifications, 1);
      expect(plugin.matchCount, 0);
      expect(plugin.activeMatch, isNull);
      expect(plugin.activeMatchIndex, -1);
    });

    testWidgets('a search action puts the matches into document order again', (
      WidgetTester tester,
    ) async {
      final SearchInPagePlugin plugin = _plugin();
      addTearDown(plugin.dispose);
      await tester.pumpWidget(
        _page(plugin, const <Widget>[
          Text('cat one', key: ValueKey<int>(1)),
          Text('cat two', key: ValueKey<int>(2)),
        ]),
      );
      plugin.query = 'cat';
      await tester.pump();
      expect(_textsOfMatches(plugin), <String>['cat one', 'cat two']);

      // The two texts swap places. No text is added, changed or removed.
      await tester.pumpWidget(
        _page(plugin, const <Widget>[
          Text('cat two', key: ValueKey<int>(2)),
          Text('cat one', key: ValueKey<int>(1)),
        ]),
      );
      await tester.pump();
      expect(_textsOfMatches(plugin), <String>['cat one', 'cat two']);
      expect(_highlighted(tester, 'cat one', _active), <String>['cat']);

      plugin.previousMatch();
      await tester.pump();
      expect(_textsOfMatches(plugin), <String>['cat two', 'cat one']);
      expect(plugin.activeMatchIndex, 0);
      expect(_highlighted(tester, 'cat two', _active), <String>['cat']);
    });
  });

  testWidgets('a match does not cross an inline widget, and it crosses spans', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    await tester.pumpWidget(
      _page(plugin, const <Widget>[
        Text.rich(
          TextSpan(
            children: <InlineSpan>[
              TextSpan(text: 'to be'),
              TextSpan(
                text: ' or not',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              TextSpan(text: ', to be'),
              WidgetSpan(child: SizedBox(width: 10, height: 10)),
              TextSpan(text: ' or not'),
            ],
          ),
        ),
      ]),
    );
    plugin.query = 'be or';
    await tester.pump();
    // "be" + " or" in two spans is a match. "be", a widget, " or" is not.
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatch!.range, const TextRange(start: 3, end: 8));
  });

  testWidgets('a search bar inside TextPluginScope.none is not searched', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    await tester.pumpWidget(
      _page(plugin, const <Widget>[
        TextPluginScope.none(child: Text('Search: cat')),
        Text('a cat'),
      ]),
    );
    plugin.query = 'cat';
    await tester.pump();
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatch!.delegate.text, 'a cat');
  });

  testWidgets('searches the text of a text field', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin();
    addTearDown(plugin.dispose);
    final controller = TextEditingController(text: 'a cat in a field');
    addTearDown(controller.dispose);
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: _page(plugin, <Widget>[
          EditableText(
            controller: controller,
            focusNode: focusNode,
            style: const TextStyle(fontSize: 14),
            cursorColor: const Color(0xFF000000),
            backgroundCursorColor: const Color(0xFF000000),
          ),
        ]),
      ),
    );
    InlineSpan textOfField() {
      return tester.state<EditableTextState>(find.byType(EditableText)).renderEditable.text!;
    }

    plugin.query = 'cat';
    await tester.pump();
    expect(plugin.matchCount, 1);
    expect(_highlightedIn(textOfField(), _active), <String>['cat']);

    // What is typed is highlighted, and the result waits for a search action.
    controller.text = 'a cat and a cat';
    await tester.pump();
    expect(_highlightedIn(textOfField(), _active), <String>['cat']);
    expect(_highlightedIn(textOfField(), _match), <String>['cat']);
    expect(plugin.matchCount, 1);

    plugin.nextMatch();
    expect(plugin.matchCount, 2);
    expect(plugin.activeMatchIndex, 1);
  });
}
