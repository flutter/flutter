// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'rendering_tester.dart';

const Color _yellow = Color(0xFFFFFF00);
const Color _red = Color(0xFFFF0000);

/// Gives every occurrence of [word] the [style], and records what it is told.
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
  List<TextSpanDecoration> buildDecorations(TextDelegate delegate) {
    if (word.isEmpty) {
      return const <TextSpanDecoration>[];
    }
    return <TextSpanDecoration>[
      for (final Match match in word.allMatches(delegate.text))
        TextSpanDecoration(
          range: TextRange(start: match.start, end: match.end),
          style: style,
        ),
    ];
  }

  /// Changes what is decorated and asks for the decorations again.
  void change({String? word, TextStyle? style}) {
    this.word = word ?? this.word;
    this.style = style ?? this.style;
    delegate!.markNeedsDecoration();
  }
}

/// The texts of the leaf spans whose own style is [style].
List<String> _styled(InlineSpan root, TextStyle style) {
  final out = <String>[];
  root.visitChildren((InlineSpan span) {
    if (span is TextSpan && span.text != null && span.style == style) {
      out.add(span.text!);
    }
    return true;
  });
  return out;
}

List<String> _highlighted(RenderParagraph paragraph, [Color color = _yellow]) {
  return _styled(paragraph.debugDecoratedText, TextStyle(backgroundColor: color));
}

/// Runs the part of a frame in which a request of
/// [TextDelegate.markNeedsDecoration] is answered, without layout and paint.
void _beginFrame() {
  SchedulerBinding.instance.handleBeginFrame(Duration.zero);
}

void _finishFrame() {
  SchedulerBinding.instance.handleDrawFrame();
}

void main() {
  TestRenderingFlutterBinding.ensureInitialized();

  test('RenderParagraph lays out its text with the decorations of its plugins', () {
    final plugin = _WordPlugin('world');
    const span = TextSpan(text: 'hello world', style: TextStyle(fontSize: 10));
    final paragraph = RenderParagraph(
      span,
      textDirection: TextDirection.ltr,
      textPlugins: <TextPlugin>[plugin],
    );
    layout(paragraph, constraints: const BoxConstraints(maxWidth: 300));

    expect(plugin.log, <String>['add:hello world']);
    expect(_highlighted(paragraph), <String>['world']);
    expect(paragraph.debugDecoratedText.toPlainText(), 'hello world');
    // The text of the render object is still the text it was given.
    expect(paragraph.text, same(span));
    expect(paragraph.textSpan, same(span));
    expect(plugin.delegate!.textSpan, same(span));
    expect(plugin.delegate!.isEditable, isFalse);
    expect(plugin.delegate!.textDirection, TextDirection.ltr);
  });

  test('RenderParagraph without plugins, and with a plugin that decorates nothing', () {
    const span = TextSpan(text: 'hello world', style: TextStyle(fontSize: 10));
    final plain = RenderParagraph(span, textDirection: TextDirection.ltr);
    layout(plain, constraints: const BoxConstraints(maxWidth: 300));
    expect(plain.debugDecoratedText, same(span));
    final Size size = plain.size;

    final plugin = _WordPlugin('');
    final paragraph = RenderParagraph(
      span,
      textDirection: TextDirection.ltr,
      textPlugins: <TextPlugin>[plugin],
    );
    layout(paragraph, constraints: const BoxConstraints(maxWidth: 300));
    // The text of the app is laid out as it is.
    expect(paragraph.debugDecoratedText, same(span));
    expect(paragraph.size, size);
  });

  test('a decoration that only sets a color does not change the size of the text', () {
    const span = TextSpan(
      text: 'hello world, hello',
      style: TextStyle(fontSize: 10),
      children: <InlineSpan>[
        TextSpan(
          text: ' and more',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ],
    );
    final plain = RenderParagraph(span, textDirection: TextDirection.ltr);
    layout(plain, constraints: const BoxConstraints(maxWidth: 120));
    final Size size = plain.size;
    final double minWidth = plain.getMinIntrinsicWidth(double.infinity);
    final double maxWidth = plain.getMaxIntrinsicWidth(double.infinity);
    final List<TextBox> boxes = plain.getBoxesForSelection(
      const TextSelection(baseOffset: 3, extentOffset: 22),
    );

    // The range crosses the two spans.
    final plugin = _WordPlugin('lo and m');
    final paragraph = RenderParagraph(
      span,
      textDirection: TextDirection.ltr,
      textPlugins: <TextPlugin>[plugin],
    );
    layout(paragraph, constraints: const BoxConstraints(maxWidth: 120));
    expect(_highlighted(paragraph), <String>['lo', ' and m']);
    expect(paragraph.size, size);
    expect(paragraph.getMinIntrinsicWidth(double.infinity), minWidth);
    expect(paragraph.getMaxIntrinsicWidth(double.infinity), maxWidth);
    expect(
      paragraph.getBoxesForSelection(const TextSelection(baseOffset: 3, extentOffset: 22)),
      boxes,
    );
  });

  test('a new text is given to the plugins, and is decorated', () {
    final plugin = _WordPlugin('world');
    final paragraph = RenderParagraph(
      const TextSpan(text: 'hello world'),
      textDirection: TextDirection.ltr,
      textPlugins: <TextPlugin>[plugin],
    );
    layout(paragraph);
    plugin.log.clear();

    const next = TextSpan(text: 'small world');
    paragraph.text = next;
    expect(plugin.log, <String>['update:small world']);
    expect(paragraph.text, same(next));
    expect(paragraph.debugDecoratedText.toPlainText(), 'small world');
    expect(_highlighted(paragraph), <String>['world']);
    expect(paragraph.debugNeedsLayout, isTrue);
    pumpFrame();
    plugin.log.clear();

    // The same characters with another style: the plugin is not told, and
    // the decoration is on the new text.
    paragraph.text = const TextSpan(text: 'small world', style: TextStyle(fontSize: 20));
    expect(plugin.log, isEmpty);
    expect(_highlighted(paragraph), <String>['world']);
    expect((paragraph.debugDecoratedText as TextSpan).style, const TextStyle(fontSize: 20));
    pumpFrame(phase: EnginePhase.composite);

    // An equal text: nothing happens.
    paragraph.text = const TextSpan(text: 'small world', style: TextStyle(fontSize: 20));
    expect(paragraph.debugNeedsLayout, isFalse);
    expect(paragraph.debugNeedsPaint, isFalse);
  });

  test('a decoration that changes its color repaints, one that moves lays out', () {
    final plugin = _WordPlugin('world');
    final paragraph = RenderParagraph(
      const TextSpan(text: 'hello world'),
      textDirection: TextDirection.ltr,
      textPlugins: <TextPlugin>[plugin],
    );
    layout(paragraph, phase: EnginePhase.composite);
    expect(paragraph.debugNeedsLayout, isFalse);
    expect(paragraph.debugNeedsPaint, isFalse);

    // The same range with another color.
    plugin.change(style: const TextStyle(backgroundColor: _red));
    // The text is not touched before the frame.
    expect(_highlighted(paragraph), <String>['world']);
    _beginFrame();
    expect(_highlighted(paragraph, _red), <String>['world']);
    expect(paragraph.debugNeedsLayout, isFalse);
    expect(paragraph.debugNeedsPaint, isTrue);
    _finishFrame();

    // Another range.
    plugin.change(word: 'hello');
    _beginFrame();
    expect(_highlighted(paragraph, _red), <String>['hello']);
    expect(paragraph.debugNeedsLayout, isTrue);
    _finishFrame();

    // Equal decorations.
    plugin.change();
    _beginFrame();
    expect(paragraph.debugNeedsLayout, isFalse);
    expect(paragraph.debugNeedsPaint, isFalse);
    _finishFrame();
  });

  test('a recognizer of the app still gets its pointer around a decoration', () {
    final tap = TapGestureRecognizer();
    addTearDown(tap.dispose);
    final plugin = _WordPlugin('k he');
    // 10 characters of 10 px in a row.
    final paragraph = RenderParagraph(
      TextSpan(text: 'click here', style: const TextStyle(fontSize: 10), recognizer: tap),
      textDirection: TextDirection.ltr,
      textPlugins: <TextPlugin>[plugin],
    );
    layout(paragraph, constraints: const BoxConstraints(maxWidth: 300));
    // A span with a recognizer is not split: all of it has the decoration.
    expect(_highlighted(paragraph), <String>['click here']);

    // Before, inside and after the decoration.
    for (final x in <double>[15, 55, 95]) {
      final result = BoxHitTestResult();
      expect(paragraph.hitTest(result, position: Offset(x, 5)), isTrue);
      final Iterable<TextSpan> spans = result.path
          .map((HitTestEntry entry) => entry.target)
          .whereType<TextSpan>();
      expect(spans.single.recognizer, same(tap), reason: 'x = $x');
    }
  });

  test('a decoration in the part that maxLines cuts off', () {
    const text = 'one two three four five six seven eight nine ten';
    const span = TextSpan(text: text, style: TextStyle(fontSize: 10));
    final plain = RenderParagraph(
      span,
      textDirection: TextDirection.ltr,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    layout(plain, constraints: const BoxConstraints(maxWidth: 150));
    final Size size = plain.size;

    for (final word in <String>['nine', 'three four']) {
      final plugin = _WordPlugin(word);
      final paragraph = RenderParagraph(
        span,
        textDirection: TextDirection.ltr,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textPlugins: <TextPlugin>[plugin],
      );
      layout(paragraph, constraints: const BoxConstraints(maxWidth: 150));
      expect(_highlighted(paragraph), <String>[word]);
      expect(paragraph.size, size, reason: word);
      expect(paragraph.didExceedMaxLines, isTrue);
    }
  });

  test('a decoration around an inline widget keeps the child', () {
    final plugin = _WordPlugin('y \uFFFC G');
    const widgetSpan = WidgetSpan(child: SizedBox(width: 10, height: 10));
    final child = RenderConstrainedBox(
      additionalConstraints: const BoxConstraints.tightFor(width: 10, height: 10),
    );
    final paragraph = RenderParagraph(
      const TextSpan(
        style: TextStyle(fontSize: 10),
        children: <InlineSpan>[
          TextSpan(text: 'Buy '),
          widgetSpan,
          TextSpan(text: ' GOOG'),
        ],
      ),
      textDirection: TextDirection.ltr,
      textPlugins: <TextPlugin>[plugin],
      children: <RenderBox>[child],
    );
    // What the widget layer does for the child of a WidgetSpan.
    (child.parentData! as TextParentData).span = widgetSpan;
    layout(paragraph, constraints: const BoxConstraints(maxWidth: 300));
    expect(plugin.delegate!.text, 'Buy \uFFFC GOOG');
    expect(plugin.delegate!.placeholderRanges, const <TextRange>[TextRange(start: 4, end: 5)]);
    expect(_highlighted(paragraph), <String>['y ', ' G']);
    expect(child.size, const Size(10, 10));
    // The child is where the placeholder is: after four characters of 10 px.
    final parentData = child.parentData! as TextParentData;
    expect(parentData.offset!.dx, 40);
  });

  test('plugins that are added and removed, and a paragraph that leaves the tree', () {
    final plugin = _WordPlugin('world');
    const span = TextSpan(text: 'hello world');
    final paragraph = RenderParagraph(span, textDirection: TextDirection.ltr);
    layout(paragraph);
    expect(paragraph.debugDecoratedText, same(span));

    paragraph.textPlugins = <TextPlugin>[plugin];
    expect(plugin.log, <String>['add:hello world']);
    expect(_highlighted(paragraph), <String>['world']);
    pumpFrame();

    paragraph.textPlugins = null;
    expect(plugin.log, <String>['add:hello world', 'remove:hello world']);
    expect(paragraph.debugDecoratedText, same(span));
    pumpFrame();

    paragraph.textPlugins = <TextPlugin>[plugin];
    pumpFrame();
    expect(plugin.log.last, 'add:hello world');
    // A paragraph that is not in the tree has no delegates.
    layout(RenderConstrainedBox(additionalConstraints: const BoxConstraints()));
    expect(plugin.log.last, 'remove:hello world');
    expect(plugin.delegate, isNull);
  });
}
