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

/// The parts of [text] that are laid out with [color] as background.
List<String> _highlighted(WidgetTester tester, String text, Color color) {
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

  visit(_paragraph(tester, text).debugAttributedText, null);
  return out;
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

void main() {
  testWidgets('highlights every match, and the first one is active', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(
      _page(plugin, const <Widget>[Text('a cat and a cat'), Text('no match'), Text('one Cat')]),
    );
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
    expect(_paragraph(tester, 'a cat').debugAttributedText, same(_paragraph(tester, 'a cat').text));
  });

  testWidgets('a new query searches every text again and notifies', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat'), Text('a dog')]));
    await tester.pump();
    var notifications = 0;
    plugin.addListener(() => notifications += 1);

    plugin.query = 'dog';
    expect(notifications, 1);
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatch!.delegate.text, 'a dog');
    await tester.pump();
    expect(_highlighted(tester, 'a cat', _match), isEmpty);
    expect(_highlighted(tester, 'a cat', _active), isEmpty);
    expect(_highlighted(tester, 'a dog', _active), <String>['dog']);

    // The same query again does nothing.
    plugin.query = 'dog';
    expect(notifications, 1);
  });

  testWidgets('caseSensitive', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('Cat cat CAT')]));
    await tester.pump();
    expect(plugin.matchCount, 3);

    plugin.caseSensitive = true;
    await tester.pump();
    expect(plugin.matchCount, 1);
    expect(_highlighted(tester, 'Cat cat CAT', _active), <String>['cat']);
  });

  testWidgets('nextMatch and previousMatch go through the page in document order, and wrap', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('cat one'), Text('cat two cat')]));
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
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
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
    await tester.pump();
    expect(controller.offset, 0);

    plugin.nextMatch();
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    expect(tester.getRect(find.text('cat at the bottom')).bottom, lessThanOrEqualTo(600));
  });

  testWidgets('a text that appears is searched, and listeners hear of it after the frame', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat')]));
    await tester.pump();
    final counts = <int>[];
    plugin.addListener(() => counts.add(plugin.matchCount));

    // The listener would throw if it ran while widgets are built and rebuilt
    // a widget. It runs after the frame.
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat'), Text('second cat')]));
    expect(tester.takeException(), isNull);
    expect(counts, <int>[2]);

    await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat')]));
    expect(counts, <int>[2, 1]);
  });

  testWidgets('a text that appears above the first match becomes the active one', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[SizedBox(), Text('lower cat')]));
    await tester.pump();
    expect(plugin.activeMatch!.delegate.text, 'lower cat');

    await tester.pumpWidget(_page(plugin, const <Widget>[Text('upper cat'), Text('lower cat')]));
    await tester.pump();
    expect(plugin.activeMatch!.delegate.text, 'upper cat');
    expect(_highlighted(tester, 'upper cat', _active), <String>['cat']);
    expect(_highlighted(tester, 'lower cat', _active), isEmpty);
  });

  testWidgets('after the user moved the active match, a new text does not take it', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(
      _page(plugin, const <Widget>[SizedBox(), Text('first cat'), Text('second cat')]),
    );
    await tester.pump();
    plugin.nextMatch();
    await tester.pump();
    expect(plugin.activeMatch!.delegate.text, 'second cat');

    await tester.pumpWidget(
      _page(plugin, const <Widget>[Text('new cat'), Text('first cat'), Text('second cat')]),
    );
    await tester.pump();
    expect(plugin.activeMatch!.delegate.text, 'second cat');
    expect(plugin.activeMatchIndex, 2);
  });

  testWidgets('the active match stays in a text whose characters change', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat'), Text('other cat')]));
    await tester.pump();

    // The match moves inside the text. The highlight is right in this frame.
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('now a cat'), Text('other cat')]));
    expect(_highlighted(tester, 'now a cat', _active), <String>['cat']);
    expect(plugin.activeMatch!.range, const TextRange(start: 6, end: 9));
  });

  testWidgets('when the text of the active match loses its match, the next one is active', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(_page(plugin, const <Widget>[Text('a cat'), Text('other cat')]));
    await tester.pump();

    await tester.pumpWidget(_page(plugin, const <Widget>[Text('a dog'), Text('other cat')]));
    await tester.pump();
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatch!.delegate.text, 'other cat');
    expect(_highlighted(tester, 'other cat', _active), <String>['cat']);
  });

  testWidgets('a match does not cross an inline widget, and it crosses spans', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin(query: 'be or');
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
    await tester.pump();
    // "be" + " or" in two spans is a match. "be", a widget, " or" is not.
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatch!.range, const TextRange(start: 3, end: 8));
  });

  testWidgets('a search bar inside TextPluginScope.none is not searched', (
    WidgetTester tester,
  ) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
    addTearDown(plugin.dispose);
    await tester.pumpWidget(
      _page(plugin, const <Widget>[
        TextPluginScope.none(child: Text('Search: cat')),
        Text('a cat'),
      ]),
    );
    await tester.pump();
    expect(plugin.matchCount, 1);
    expect(plugin.activeMatch!.delegate.text, 'a cat');
  });

  testWidgets('searches the text of a text field', (WidgetTester tester) async {
    final SearchInPagePlugin plugin = _plugin(query: 'cat');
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
    await tester.pump();
    expect(plugin.matchCount, 1);

    controller.text = 'a cat and a cat';
    await tester.pump();
    expect(plugin.matchCount, 2);
  });
}
