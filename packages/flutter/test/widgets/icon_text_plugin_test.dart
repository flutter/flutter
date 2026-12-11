// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records the texts that it is given.
class _RecordingPlugin extends TextPlugin {
  final List<String> texts = <String>[];

  @override
  void didAddText(TextDelegate delegate) => texts.add(delegate.text);
}

void main() {
  testWidgets('an Icon is not given to the plugins of the scope', (WidgetTester tester) async {
    final plugin = _RecordingPlugin();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TextPluginScope(
          plugins: <TextPlugin>[plugin],
          child: const Row(
            children: <Widget>[
              Icon(IconData(0xe145, fontFamily: 'MaterialIcons')),
              Text('Add'),
            ],
          ),
        ),
      ),
    );
    // Only the label. The private-use character of the icon is not a text
    // for a plugin.
    expect(plugin.texts, <String>['Add']);
    final RenderParagraph glyph = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.byType(Icon), matching: find.byType(RichText)),
    );
    expect(glyph.textPlugins, isNull);
  });
}
