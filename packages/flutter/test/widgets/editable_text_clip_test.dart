// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui show Image;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds an inline widget that is 100 pixels tall, to be larger than the fields it is in.
class _TallInlineWidgetController extends TextEditingController {
  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    return TextSpan(
      style: style,
      children: const <InlineSpan>[
        TextSpan(text: 'Hi'),
        WidgetSpan(
          child: SizedBox(width: 20.0, height: 100.0, child: ColoredBox(color: Color(0xFFFF0000))),
        ),
      ],
    );
  }
}

/// The rows of the image of the [RepaintBoundary] with the given [boundaryKey] that have at least
/// one pixel for which [isPainted] returns true.
Future<Set<int>> _paintedRows(
  WidgetTester tester,
  GlobalKey boundaryKey,
  bool Function(int r, int g, int b, int a) isPainted,
) async {
  final RenderRepaintBoundary boundary = tester.renderObject(find.byKey(boundaryKey));
  return (await tester.runAsync<Set<int>>(() async {
    final ui.Image image = await boundary.toImage();
    final ByteData data = (await image.toByteData())!;
    final rows = <int>{};
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        final int i = (y * image.width + x) * 4;
        if (isPainted(
          data.getUint8(i),
          data.getUint8(i + 1),
          data.getUint8(i + 2),
          data.getUint8(i + 3),
        )) {
          rows.add(y);
        }
      }
    }
    image.dispose();
    return rows;
  }))!;
}

void main() {
  // Regression test for https://github.com/flutter/flutter/issues/153240.
  testWidgets('EditableText clips text that fits horizontally but is taller than its line box', (
    WidgetTester tester,
  ) async {
    final controller = TextEditingController(text: 'A');
    addTearDown(controller.dispose);
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    final GlobalKey boundaryKey = GlobalKey();

    // The line box is 20 pixels tall (40 * 0.5), while the glyph, in the Ahem test
    // font, is 40 pixels tall. Without a clip the text would paint above and below
    // the line box, over the widgets there. Those widgets are painted first so
    // that what the text paints over them can be seen.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(),
          child: RepaintBoundary(
            key: boundaryKey,
            child: ColoredBox(
              color: const Color(0xFFFFFFFF),
              child: SizedBox(
                width: 160.0,
                height: 100.0,
                child: Stack(
                  children: <Widget>[
                    const Positioned(
                      left: 0.0,
                      top: 0.0,
                      right: 0.0,
                      height: 40.0,
                      child: ColoredBox(color: Color(0xFFFF0000)),
                    ),
                    const Positioned(
                      left: 0.0,
                      top: 60.0,
                      right: 0.0,
                      height: 40.0,
                      child: ColoredBox(color: Color(0xFF0000FF)),
                    ),
                    Positioned(
                      left: 0.0,
                      top: 40.0,
                      right: 0.0,
                      child: EditableText(
                        controller: controller,
                        focusNode: focusNode,
                        style: const TextStyle(
                          fontSize: 40.0,
                          height: 0.5,
                          color: Color(0xFF000000),
                        ),
                        cursorColor: const Color(0xFF000000),
                        backgroundCursorColor: const Color(0xFF808080),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // The line box is shorter than the glyph, and the text fits horizontally.
    final RenderEditable renderEditable = tester
        .state<EditableTextState>(find.byType(EditableText))
        .renderEditable;
    expect(renderEditable.size.height, 20.0);
    expect(renderEditable.maxScrollExtent, 0.0);

    final Set<int> rowsWithText = await _paintedRows(
      tester,
      boundaryKey,
      (int r, int g, int b, int a) => r < 50 && g < 50 && b < 50 && a == 255,
    );

    // The text is cut at the top and at the bottom of the line, and not shrunk.
    expect(rowsWithText, <int>{for (var y = 40; y < 60; y++) y});
  });

  testWidgets('EditableText clips an inline widget that is taller than its box', (
    WidgetTester tester,
  ) async {
    final controller = _TallInlineWidgetController();
    addTearDown(controller.dispose);
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    final GlobalKey boundaryKey = GlobalKey();

    // The field is one line of text, but the red inline widget in it is 100 pixels tall, and the
    // field is wide enough for it. Without a clip the inline widget would extend above the field,
    // over the blue widget there. That widget is painted first so that what the inline widget
    // paints over it can be seen.
    Future<void> pumpField(Clip clipBehavior) {
      return tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(),
            child: RepaintBoundary(
              key: boundaryKey,
              child: ColoredBox(
                color: const Color(0xFFFFFFFF),
                child: SizedBox(
                  width: 160.0,
                  height: 100.0,
                  child: Stack(
                    children: <Widget>[
                      const Positioned(
                        left: 0.0,
                        top: 0.0,
                        right: 0.0,
                        height: 40.0,
                        child: ColoredBox(color: Color(0xFF0000FF)),
                      ),
                      Positioned(
                        left: 0.0,
                        top: 40.0,
                        right: 0.0,
                        child: EditableText(
                          controller: controller,
                          focusNode: focusNode,
                          style: const TextStyle(fontSize: 20.0, color: Color(0xFF000000)),
                          cursorColor: const Color(0xFF000000),
                          backgroundCursorColor: const Color(0xFF808080),
                          clipBehavior: clipBehavior,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    bool isRed(int r, int g, int b, int a) => r > 200 && g < 50 && b < 50 && a == 255;

    await pumpField(Clip.none);
    final RenderEditable renderEditable = tester
        .state<EditableTextState>(find.byType(EditableText))
        .renderEditable;
    expect(renderEditable.maxScrollExtent, 0.0);
    expect(renderEditable.firstChild!.size.height, greaterThan(renderEditable.size.height));
    final double top = renderEditable.localToGlobal(Offset.zero).dy;
    final double bottom = top + renderEditable.size.height;
    bool isInside(int y) => y >= top && y < bottom;

    // Without a clip the inline widget is painted outside of the field, over the blue widget.
    final Set<int> unclippedRows = await _paintedRows(tester, boundaryKey, isRed);
    expect(unclippedRows.any((int y) => y < top), isTrue);

    await pumpField(Clip.hardEdge);
    final Set<int> clippedRows = await _paintedRows(tester, boundaryKey, isRed);
    // The inline widget is cut at the edges of the field, like text would be.
    expect(clippedRows, isNotEmpty);
    expect(clippedRows.every(isInside), isTrue);
    expect(clippedRows, unclippedRows.where(isInside).toSet());
  });
}
