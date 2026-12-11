// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const Color _yellow = Color(0xFFFFFF00);

/// Gives every occurrence of [word] a background, and records what it is
/// told.
class _WordPlugin extends TextPlugin {
  _WordPlugin(this.word);

  final String word;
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
    return <TextAttribute>[
      for (final Match match in word.allMatches(delegate.text))
        TextAttribute(
          range: TextRange(start: match.start, end: match.end),
          style: const TextStyle(backgroundColor: _yellow),
        ),
    ];
  }
}

/// The texts of the leaf spans that are laid out with a yellow background.
List<String> _highlighted(WidgetTester tester) {
  final RenderEditable editable = tester.renderObject<RenderEditable>(
    find.byWidgetPredicate((Widget widget) => widget.runtimeType.toString() == '_Editable'),
  );
  final out = <String>[];
  void visit(InlineSpan span, Color? inherited) {
    if (span is TextSpan) {
      final Color? background = span.style?.backgroundColor ?? inherited;
      if (span.text != null && background == _yellow) {
        out.add(span.text!);
      }
      span.children?.forEach((InlineSpan child) => visit(child, background));
    }
  }

  visit(editable.debugAttributedText!, null);
  return out;
}

/// The texts of the leaf spans that are laid out with an underline.
String _underlined(WidgetTester tester) {
  final RenderEditable editable = tester.renderObject<RenderEditable>(
    find.byWidgetPredicate((Widget widget) => widget.runtimeType.toString() == '_Editable'),
  );
  final out = StringBuffer();
  void visit(InlineSpan span, TextDecoration? inherited) {
    if (span is TextSpan) {
      final TextDecoration? decoration = span.style?.decoration ?? inherited;
      if (span.text != null && decoration == TextDecoration.underline) {
        out.write(span.text);
      }
      span.children?.forEach((InlineSpan child) => visit(child, decoration));
    }
  }

  visit(editable.debugAttributedText!, null);
  return out.toString();
}

void main() {
  late TextEditingController controller;
  late FocusNode focusNode;

  setUp(() {
    controller = TextEditingController(text: 'hello world');
    focusNode = FocusNode();
  });

  tearDown(() {
    controller.dispose();
    focusNode.dispose();
  });

  Widget field({bool obscureText = false, List<TextPlugin>? textPlugins}) {
    return EditableText(
      controller: controller,
      focusNode: focusNode,
      obscureText: obscureText,
      textPlugins: textPlugins,
      style: const TextStyle(fontSize: 14),
      cursorColor: const Color(0xFF000000),
      backgroundCursorColor: const Color(0xFF000000),
    );
  }

  Widget app(Widget child) {
    return MediaQuery(
      data: const MediaQueryData(),
      child: Directionality(textDirection: TextDirection.ltr, child: child),
    );
  }

  testWidgets('a scope gives its plugins to a text field, and they follow the typing', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('world');
    await tester.pumpWidget(app(TextPluginScope(plugins: <TextPlugin>[plugin], child: field())));
    expect(plugin.log, <String>['add:hello world']);
    expect(_highlighted(tester), <String>['world']);

    controller.text = 'a new world here';
    await tester.pump();
    expect(plugin.log, <String>['add:hello world', 'update:a new world here']);
    expect(_highlighted(tester), <String>['world']);
    // The controller has the text that the user typed.
    expect(controller.text, 'a new world here');
  });

  testWidgets('an attribute and the composing underline are on the same text', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('world');
    await tester.pumpWidget(app(TextPluginScope(plugins: <TextPlugin>[plugin], child: field())));
    focusNode.requestFocus();
    await tester.pump();

    // "o wo" is being composed. It starts before the attribute and ends in it.
    controller.value = const TextEditingValue(
      text: 'hello world',
      selection: TextSelection.collapsed(offset: 8),
      composing: TextRange(start: 4, end: 8),
    );
    await tester.pump();
    expect(_underlined(tester), 'o wo');
    expect(_highlighted(tester).join(), 'world');
  });

  testWidgets('EditableText.textPlugins is used in place of the plugins of the scope', (
    WidgetTester tester,
  ) async {
    final scoped = _WordPlugin('hello');
    final direct = _WordPlugin('world');
    await tester.pumpWidget(
      app(
        TextPluginScope(
          plugins: <TextPlugin>[scoped],
          child: field(textPlugins: <TextPlugin>[direct]),
        ),
      ),
    );
    expect(scoped.log, isEmpty);
    expect(direct.log, <String>['add:hello world']);
    expect(_highlighted(tester), <String>['world']);
  });

  testWidgets('no plugin is given the text of an obscured field', (WidgetTester tester) async {
    final scoped = _WordPlugin('hello');
    final direct = _WordPlugin('world');
    await tester.pumpWidget(
      app(
        TextPluginScope(
          plugins: <TextPlugin>[scoped],
          child: field(obscureText: true, textPlugins: <TextPlugin>[direct]),
        ),
      ),
    );
    expect(scoped.log, isEmpty);
    expect(direct.log, isEmpty);
    expect(scoped.delegates, isEmpty);
    expect(direct.delegates, isEmpty);
  });

  testWidgets('a field that becomes obscured is taken away from its plugins', (
    WidgetTester tester,
  ) async {
    final plugin = _WordPlugin('world');
    await tester.pumpWidget(app(TextPluginScope(plugins: <TextPlugin>[plugin], child: field())));
    expect(plugin.delegates, hasLength(1));

    await tester.pumpWidget(
      app(TextPluginScope(plugins: <TextPlugin>[plugin], child: field(obscureText: true))),
    );
    expect(plugin.delegates, isEmpty);
    expect(plugin.log.last, startsWith('remove:'));

    controller.text = 'a secret';
    await tester.pump();
    // The plugin never gets what is typed while the field is obscured.
    expect(plugin.log.where((String entry) => entry.contains('secret')), isEmpty);
  });
}
