// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Keeps the delegates of its texts by their text.
class _RecordingPlugin extends TextPlugin {
  final Set<TextDelegate> delegates = <TextDelegate>{};

  TextDelegate delegateOf(String text) =>
      delegates.singleWhere((TextDelegate delegate) => delegate.text == text);

  @override
  void didAddText(TextDelegate delegate) => delegates.add(delegate);

  @override
  void didRemoveText(TextDelegate delegate) => delegates.remove(delegate);
}

void main() {
  late ScrollController controller;

  setUp(() => controller = ScrollController());
  tearDown(() => controller.dispose());

  Widget app(TextPlugin plugin, List<Widget> children) {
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

  testWidgets('scrolls a text that is off screen into view', (WidgetTester tester) async {
    final plugin = _RecordingPlugin();
    await tester.pumpWidget(
      app(plugin, const <Widget>[
        SizedBox(height: 2000),
        Text('target', style: TextStyle(fontSize: 20)),
        SizedBox(height: 2000),
      ]),
    );
    expect(controller.offset, 0);

    plugin.delegateOf('target').ensureVisible(const TextRange(start: 0, end: 6));
    await tester.pump();
    expect(controller.offset, greaterThan(0));
    final Rect text = tester.getRect(find.text('target'));
    expect(text.top, greaterThanOrEqualTo(0));
    expect(text.bottom, lessThanOrEqualTo(600));
  });

  testWidgets('reveals the range in a long text, not the start of the text', (
    WidgetTester tester,
  ) async {
    final plugin = _RecordingPlugin();
    // 200 lines of 20 px. The word is on line 150.
    final String long = <String>[
      for (var line = 0; line < 200; line += 1)
        if (line == 150) 'needle' else 'line $line',
    ].join('\n');
    await tester.pumpWidget(
      app(plugin, <Widget>[Text(long, style: const TextStyle(fontSize: 20, height: 1.0))]),
    );

    final int start = long.indexOf('needle');
    plugin.delegateOf(long).ensureVisible(TextRange(start: start, end: start + 6));
    await tester.pump();
    // Line 150 starts at 3000 px. It is in the viewport of 600 px now.
    expect(controller.offset, greaterThan(3000 - 600));
    expect(controller.offset, lessThanOrEqualTo(3000));
  });

  testWidgets('a scroll can be animated', (WidgetTester tester) async {
    final plugin = _RecordingPlugin();
    await tester.pumpWidget(
      app(plugin, const <Widget>[SizedBox(height: 2000), Text('target'), SizedBox(height: 2000)]),
    );
    plugin
        .delegateOf('target')
        .ensureVisible(
          const TextRange(start: 0, end: 6),
          duration: const Duration(milliseconds: 200),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final double halfway = controller.offset;
    await tester.pumpAndSettle();
    expect(halfway, greaterThan(0));
    expect(controller.offset, greaterThan(halfway));
  });

  testWidgets('does nothing after the text is gone', (WidgetTester tester) async {
    final plugin = _RecordingPlugin();
    await tester.pumpWidget(app(plugin, const <Widget>[SizedBox(height: 2000), Text('target')]));
    final TextDelegate delegate = plugin.delegateOf('target');
    await tester.pumpWidget(app(plugin, const <Widget>[SizedBox(height: 2000)]));

    delegate.ensureVisible(const TextRange(start: 0, end: 6));
    await tester.pump();
    expect(controller.offset, 0);
    expect(tester.takeException(), isNull);
  });
}
