// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'rendering_tester.dart';

const Color _yellow = Color(0xFFFFFF00);
const Color _red = Color(0xFFFF0000);

class _WordPlugin extends TextPlugin {
  _WordPlugin(this.word);

  String word;
  TextStyle style = const TextStyle(backgroundColor: _yellow);
  final List<String> log = <String>[];
  TextDelegate? delegate;

  @override
  void didAddText(TextDelegate delegate) {
    this.delegate = delegate;
    log.add('add:${delegate.text}');
  }

  @override
  void didUpdateText(TextDelegate delegate) {
    log.add('update:${delegate.text}');
  }

  @override
  void didRemoveText(TextDelegate delegate) {
    this.delegate = null;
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
          style: style,
        ),
    ];
  }

  /// Changes what is attributed and asks for the attributes again.
  void change({String? word, TextStyle? style}) {
    this.word = word ?? this.word;
    this.style = style ?? this.style;
    delegate!.markNeedsAttributes();
  }
}

class _FakeEditableTextState with TextSelectionDelegate {
  @override
  TextEditingValue textEditingValue = TextEditingValue.empty;

  @override
  void hideToolbar([bool hideHandles = true]) {}

  @override
  void userUpdateTextEditingValue(TextEditingValue value, SelectionChangedCause cause) {}

  @override
  void bringIntoView(TextPosition position) {}

  @override
  void cutSelection(SelectionChangedCause cause) {}

  @override
  Future<void> pasteText(SelectionChangedCause cause) => Future<void>.value();

  @override
  void selectAll(SelectionChangedCause cause) {}

  @override
  void copySelection(SelectionChangedCause cause) {}
}

RenderEditable _editable(InlineSpan text, {List<TextPlugin>? plugins}) {
  return RenderEditable(
    text: text,
    textDirection: TextDirection.ltr,
    startHandleLayerLink: LayerLink(),
    endHandleLayerLink: LayerLink(),
    offset: ViewportOffset.zero(),
    textSelectionDelegate: _FakeEditableTextState(),
    textPlugins: plugins,
  );
}

/// The texts of the leaf spans that are laid out with [color] as background.
List<String> _highlighted(RenderEditable editable, [Color color = _yellow]) {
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

  visit(editable.debugAttributedText!, null);
  return out;
}

void main() {
  TestRenderingFlutterBinding.ensureInitialized();

  test('a plugin attributes the text of a RenderEditable, and text stays what was set', () {
    final plugin = _WordPlugin('world');
    const span = TextSpan(text: 'hello world', style: TextStyle(fontSize: 10));
    final RenderEditable editable = _editable(span, plugins: <TextPlugin>[plugin]);
    layout(editable, constraints: const BoxConstraints(maxWidth: 300));

    expect(plugin.log, <String>['add:hello world']);
    expect(_highlighted(editable), <String>['world']);
    // The text of the render object is still the text it was given.
    expect(editable.text, same(span));
    expect(editable.plainText, 'hello world');
    expect(editable.debugAttributedText!.toPlainText(), 'hello world');
  });

  test('without plugins the text that is laid out is the text that was set', () {
    const span = TextSpan(text: 'hello world');
    final RenderEditable editable = _editable(span);
    layout(editable, constraints: const BoxConstraints(maxWidth: 300));
    expect(editable.debugAttributedText, same(span));
    expect(editable.text, same(span));
  });

  test('typing tells the plugin, and the attributes follow the text', () {
    final plugin = _WordPlugin('world');
    final RenderEditable editable = _editable(
      const TextSpan(text: 'hello world'),
      plugins: <TextPlugin>[plugin],
    );
    layout(editable, constraints: const BoxConstraints(maxWidth: 300));

    editable.text = const TextSpan(text: 'a hello world');
    pumpFrame();
    expect(plugin.log, <String>['add:hello world', 'update:a hello world']);
    expect(_highlighted(editable), <String>['world']);
    expect(editable.debugAttributedText!.toPlainText(), 'a hello world');
  });

  test('an attribute does not move the caret', () {
    const span = TextSpan(text: 'hello world', style: TextStyle(fontSize: 10));
    final RenderEditable plain = _editable(span);
    layout(plain, constraints: const BoxConstraints(maxWidth: 300));
    final carets = <Rect>[
      for (var offset = 0; offset <= 11; offset += 1)
        plain.getLocalRectForCaret(TextPosition(offset: offset)),
    ];

    final RenderEditable attributed = _editable(span, plugins: <TextPlugin>[_WordPlugin('lo wo')]);
    layout(attributed, constraints: const BoxConstraints(maxWidth: 300));
    expect(_highlighted(attributed), <String>['lo wo']);
    expect(<Rect>[
      for (var offset = 0; offset <= 11; offset += 1)
        attributed.getLocalRectForCaret(TextPosition(offset: offset)),
    ], carets);
  });

  test('a new color of an attribute repaints and does not lay out', () {
    final plugin = _WordPlugin('world');
    final RenderEditable editable = _editable(
      const TextSpan(text: 'hello world'),
      plugins: <TextPlugin>[plugin],
    );
    layout(editable, constraints: const BoxConstraints(maxWidth: 300));
    expect(editable.debugNeedsLayout, isFalse);

    plugin.change(style: const TextStyle(backgroundColor: _red));
    // The request is answered at the start of the next frame.
    expect(_highlighted(editable, _red), isEmpty);
    TestRenderingFlutterBinding.instance.handleBeginFrame(Duration.zero);
    expect(_highlighted(editable, _red), <String>['world']);
    expect(editable.debugNeedsLayout, isFalse);
    expect(editable.debugNeedsPaint, isTrue);
    TestRenderingFlutterBinding.instance.handleDrawFrame();
  });

  test('a new range of an attribute lays out', () {
    final plugin = _WordPlugin('world');
    final RenderEditable editable = _editable(
      const TextSpan(text: 'hello world'),
      plugins: <TextPlugin>[plugin],
    );
    layout(editable, constraints: const BoxConstraints(maxWidth: 300));

    plugin.change(word: 'hello');
    TestRenderingFlutterBinding.instance.handleBeginFrame(Duration.zero);
    expect(_highlighted(editable), <String>['hello']);
    expect(editable.debugNeedsLayout, isTrue);
    TestRenderingFlutterBinding.instance.handleDrawFrame();
  });

  test('removing the plugins gives the text back as it was set', () {
    final plugin = _WordPlugin('world');
    const span = TextSpan(text: 'hello world');
    final RenderEditable editable = _editable(span, plugins: <TextPlugin>[plugin]);
    layout(editable, constraints: const BoxConstraints(maxWidth: 300));

    editable.textPlugins = null;
    expect(plugin.log, <String>['add:hello world', 'remove:hello world']);
    expect(editable.debugAttributedText, same(span));
  });

  test('no plugin is given the text while obscureText is true', () {
    final plugin = _WordPlugin('world');
    const span = TextSpan(text: 'hello world');
    final RenderEditable editable = _editable(span, plugins: <TextPlugin>[plugin])
      ..obscureText = true;
    layout(editable, constraints: const BoxConstraints(maxWidth: 300));

    expect(plugin.log, isEmpty);
    expect(editable.debugAttributedText, same(span));
    // The getter still returns the list that was set.
    expect(editable.textPlugins, <TextPlugin>[plugin]);
  });

  test('a text that becomes obscured is taken away from its plugins, and given back', () {
    final plugin = _WordPlugin('world');
    const span = TextSpan(text: 'hello world');
    final RenderEditable editable = _editable(span, plugins: <TextPlugin>[plugin]);
    layout(editable, constraints: const BoxConstraints(maxWidth: 300));
    expect(_highlighted(editable), <String>['world']);

    editable.obscureText = true;
    expect(plugin.log, <String>['add:hello world', 'remove:hello world']);
    expect(editable.debugAttributedText, same(span));

    // Plugins that are set while the text is obscured are not used either.
    editable.textPlugins = <TextPlugin>[plugin];
    expect(plugin.log, <String>['add:hello world', 'remove:hello world']);

    editable.obscureText = false;
    expect(plugin.log, <String>['add:hello world', 'remove:hello world', 'add:hello world']);
    expect(_highlighted(editable), <String>['world']);
  });
}
