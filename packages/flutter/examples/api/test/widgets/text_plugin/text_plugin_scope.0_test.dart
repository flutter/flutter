// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_api_samples/widgets/text_plugin/text_plugin_scope.0.dart'
    as example;
import 'package:flutter_test/flutter_test.dart';

/// The parts of the text that are laid out with an underline.
String underlinedIn(WidgetTester tester, String text) {
  final RenderParagraph paragraph = tester.renderObject<RenderParagraph>(
    find.byWidgetPredicate(
      (Widget widget) =>
          widget is RichText && widget.text.toPlainText() == text,
    ),
  );
  final underlined = StringBuffer();
  void visit(InlineSpan span, TextDecoration? inherited) {
    if (span is TextSpan) {
      final TextDecoration? decoration = span.style?.decoration ?? inherited;
      if (span.text != null && decoration == TextDecoration.underline) {
        underlined.write('[${span.text}]');
      }
      span.children?.forEach((InlineSpan child) => visit(child, decoration));
    }
  }

  visit(paragraph.debugAttributedText, null);
  return underlined.toString();
}

void main() {
  testWidgets('The plugin underlines the word in every text of the scope', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const example.TextPluginScopeExampleApp());

    expect(underlinedIn(tester, 'Flutter is a UI toolkit.'), '[Flutter]');
    expect(
      underlinedIn(
        tester,
        'With Flutter, one codebase runs on mobile, web and desktop.',
      ),
      '[Flutter]',
    );
    // The word is in two spans of the app. Both parts are underlined.
    expect(
      underlinedIn(tester, 'A word is underlined across spans too: Flutter.'),
      '[Flu][tter]',
    );
  });

  testWidgets('A text below TextPluginScope.none is not changed', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const example.TextPluginScopeExampleApp());

    expect(underlinedIn(tester, 'This Flutter is not underlined.'), isEmpty);
    // The app bar is outside of the scope.
    expect(underlinedIn(tester, 'TextPluginScope Sample'), isEmpty);
  });
}
