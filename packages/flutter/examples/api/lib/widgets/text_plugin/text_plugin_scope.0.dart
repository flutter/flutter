// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';

/// Flutter code sample for [TextPluginScope].

void main() => runApp(const TextPluginScopeExampleApp());

/// Underlines every occurrence of [word] in the texts that it is given.
///
/// This plugin has no state, so it can be a constant.
class WordUnderlinePlugin extends TextPlugin {
  /// Creates a plugin that underlines [word].
  const WordUnderlinePlugin(this.word);

  /// The word to underline.
  final String word;

  static const TextStyle _underline = TextStyle(
    decoration: TextDecoration.underline,
    decorationColor: Color(0xFF1565C0),
    decorationThickness: 2,
  );

  @override
  List<TextAttribute> buildAttributes(TextDelegate delegate) {
    // The ranges are in the plain text of the text, as the app wrote it.
    return <TextAttribute>[
      for (final Match match in word.allMatches(delegate.text))
        TextAttribute(
          range: TextRange(start: match.start, end: match.end),
          style: _underline,
        ),
    ];
  }
}

class TextPluginScopeExampleApp extends StatelessWidget {
  const TextPluginScopeExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('TextPluginScope Sample')),
        body: const TextPluginScopeExample(),
      ),
    );
  }
}

class TextPluginScopeExample extends StatelessWidget {
  const TextPluginScopeExample({super.key});

  @override
  Widget build(BuildContext context) {
    // The plugin is installed once, for every text below the scope.
    return const TextPluginScope(
      plugins: <TextPlugin>[WordUnderlinePlugin('Flutter')],
      child: Padding(
        padding: EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: <Widget>[
            // These are ordinary Text widgets.
            Text('Flutter is a UI toolkit.'),
            Text('With Flutter, one codebase runs on mobile, web and desktop.'),
            Text.rich(
              TextSpan(
                text: 'A word is underlined across spans too: ',
                children: <InlineSpan>[
                  TextSpan(
                    text: 'Flu',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  TextSpan(text: 'tter.'),
                ],
              ),
            ),
            // A part of the tree can opt out of the plugins of the scope.
            TextPluginScope.none(
              child: Text('This Flutter is not underlined.'),
            ),
          ],
        ),
      ),
    );
  }
}
