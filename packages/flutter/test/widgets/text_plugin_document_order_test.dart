// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Keeps the delegates of its texts, in the order in which they arrived.
class _RecordingPlugin extends TextPlugin {
  final List<TextDelegate> delegates = <TextDelegate>[];

  @override
  void didAddText(TextDelegate delegate) => delegates.add(delegate);

  @override
  void didRemoveText(TextDelegate delegate) => delegates.remove(delegate);

  /// The texts in document order.
  List<String> get ordered {
    final List<TextDelegate> sorted = delegates.toList()..shuffle();
    TextPlugin.sortInDocumentOrder(sorted);
    return sorted.map((TextDelegate delegate) => delegate.text).toList();
  }
}

Widget _app(TextPlugin plugin, Widget child) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: TextPluginScope(plugins: <TextPlugin>[plugin], child: child),
  );
}

void main() {
  testWidgets('texts are ordered as their render objects are in the tree', (
    WidgetTester tester,
  ) async {
    final plugin = _RecordingPlugin();
    await tester.pumpWidget(
      _app(
        plugin,
        const Column(
          children: <Widget>[
            Text('one'),
            Padding(padding: EdgeInsets.zero, child: Text('two')),
            Column(children: <Widget>[Text('three'), Text('four')]),
            Text('five'),
          ],
        ),
      ),
    );
    expect(plugin.ordered, <String>['one', 'two', 'three', 'four', 'five']);
  });

  testWidgets('columns side by side are read one after the other', (WidgetTester tester) async {
    final plugin = _RecordingPlugin();
    await tester.pumpWidget(
      _app(
        plugin,
        const Row(
          children: <Widget>[
            Column(children: <Widget>[Text('a1'), Text('a2')]),
            Column(children: <Widget>[Text('b1'), Text('b2')]),
          ],
        ),
      ),
    );
    // The position on screen is not used: a1 and b1 are at the same height.
    expect(plugin.ordered, <String>['a1', 'a2', 'b1', 'b2']);
  });

  testWidgets('the order is that of the tree, not that in which the texts arrived', (
    WidgetTester tester,
  ) async {
    final plugin = _RecordingPlugin();
    final controller = ScrollController(initialScrollOffset: 2000);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _app(
        plugin,
        ListView.builder(
          controller: controller,
          itemCount: 100,
          itemExtent: 100,
          itemBuilder: (BuildContext context, int index) => Text('item $index'),
        ),
      ),
    );
    // Scrolling up mounts the items above in descending order, after the
    // items that are there already.
    controller.jumpTo(1400);
    await tester.pump();
    final List<int> arrived = plugin.delegates
        .map((TextDelegate delegate) => int.parse(delegate.text.substring(5)))
        .toList();
    expect(arrived, isNot(List<int>.of(arrived)..sort()));

    final List<int> ordered = plugin.ordered
        .map((String text) => int.parse(text.substring(5)))
        .toList();
    expect(ordered, List<int>.of(arrived)..sort());
  });

  testWidgets('a list of one or no delegate is left as it is', (WidgetTester tester) async {
    final plugin = _RecordingPlugin();
    await tester.pumpWidget(_app(plugin, const Text('only')));
    expect(plugin.ordered, <String>['only']);
    TextPlugin.sortInDocumentOrder(<TextDelegate>[]);
  });
}
