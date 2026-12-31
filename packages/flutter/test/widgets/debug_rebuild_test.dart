// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const Color _blue = Color(0xFF0000FF);
const Key _targetKey = ValueKey<String>('target');

void main() {
  final widgets = <String, Widget Function(bool)>{
    'leaf': (bool updated) => RawImage(key: _targetKey, scale: updated ? 2.0 : 1.0),
    'single child': (bool updated) =>
        ColoredBox(key: _targetKey, color: updated ? _blue : const Color(0xFFFF0000)),
    'multiple children': (bool updated) => Flex(
      key: _targetKey,
      direction: updated ? Axis.horizontal : Axis.vertical,
      textDirection: TextDirection.ltr,
      children: const <Widget>[SizedBox(width: 10.0, height: 10.0)],
    ),
  };
  for (final MapEntry<String, Widget Function(bool)> entry in widgets.entries) {
    for (final logging in <bool>[false, true]) {
      testWidgets('${entry.key} render object reports builds with logging $logging', (
        WidgetTester tester,
      ) async {
        final calls = <Element>[];
        final builtOnceValues = <bool>[];
        final messages = <String?>[];
        final RebuildDirtyWidgetCallback? previousCallback = debugOnRebuildDirtyWidget;
        final DebugPrintCallback previousPrint = debugPrint;
        final bool previousLogging = debugPrintRebuildDirtyWidgets;
        debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
          if (element.widget.key == _targetKey) {
            calls.add(element);
            builtOnceValues.add(builtOnce);
          }
        };
        debugPrint = (String? message, {int? wrapWidth}) => messages.add(message);
        debugPrintRebuildDirtyWidgets = logging;
        try {
          await tester.pumpWidget(entry.value(false));
          final Element element = tester.element(find.byKey(_targetKey));
          expect(calls, <Element>[element]);
          expect(builtOnceValues, <bool>[false]);
          expect(
            messages.where((String? message) => message == 'Building ${element.toStringShort()}'),
            hasLength(logging ? 1 : 0),
          );

          calls.clear();
          builtOnceValues.clear();
          messages.clear();
          final Widget updated = entry.value(true);
          await tester.pumpWidget(updated);
          expect(tester.element(find.byKey(_targetKey)), same(element));
          expect(element.widget, same(updated));
          expect(calls, <Element>[element]);
          // Preserve the existing callback payload when logging is disabled.
          expect(builtOnceValues, <bool>[logging]);
          expect(
            messages.where(
              (String? message) =>
                  message != null && message.startsWith('Rebuilding ${element.toStringShort()}'),
            ),
            hasLength(logging ? 1 : 0),
          );

          calls.clear();
          messages.clear();
          await tester.pumpWidget(updated);
          expect(calls, isEmpty);
          expect(
            messages.where((String? message) => message?.contains("[<'target'>]") ?? false),
            isEmpty,
          );
        } finally {
          debugOnRebuildDirtyWidget = previousCallback;
          debugPrint = previousPrint;
          debugPrintRebuildDirtyWidgets = previousLogging;
        }
      });
    }
  }

  for (final logging in <bool>[false, true]) {
    testWidgets('render object adapter reports each update once with logging $logging', (
      WidgetTester tester,
    ) async {
      final focusManager = FocusManager();
      final owner = BuildOwner(focusManager: focusManager);
      final container = RenderPositionedBox();
      final RenderObjectToWidgetElement<RenderBox> root = RenderObjectToWidgetAdapter<RenderBox>(
        container: container,
        debugShortDescription: 'test root',
        child: const SizedBox(width: 1.0),
      ).attachToRenderTree(owner);
      final calls = <Element>[];
      final messages = <String?>[];
      final RebuildDirtyWidgetCallback? previousCallback = debugOnRebuildDirtyWidget;
      final DebugPrintCallback previousPrint = debugPrint;
      final bool previousLogging = debugPrintRebuildDirtyWidgets;
      debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
        if (element == root) {
          calls.add(element);
        }
      };
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message?.contains('test root') ?? false) {
          messages.add(message);
        }
      };
      debugPrintRebuildDirtyWidgets = logging;
      try {
        root.markNeedsBuild();
        owner.buildScope(root);
        expect(calls, <Element>[root]);
        expect(messages, hasLength(logging ? 1 : 0));
        calls.clear();
        messages.clear();

        RenderObjectToWidgetAdapter<RenderBox>(
          container: container,
          debugShortDescription: 'test root',
          child: const SizedBox(width: 2.0),
        ).attachToRenderTree(owner, root);
        owner.buildScope(root);
        expect(calls, <Element>[root]);
        expect(messages, hasLength(logging ? 1 : 0));
        expect(root.dirty, isFalse);
        expect(
          (container.child! as RenderConstrainedBox).additionalConstraints.widthConstraints(),
          const BoxConstraints.tightFor(width: 2.0),
        );
        calls.clear();
        messages.clear();

        owner.buildScope(root, () {
          root.update(
            RenderObjectToWidgetAdapter<RenderBox>(
              container: container,
              debugShortDescription: 'test root',
              child: const SizedBox(width: 3.0),
            ),
          );
        });
        expect(calls, <Element>[root]);
        expect(messages, hasLength(logging ? 1 : 0));
        expect(
          (container.child! as RenderConstrainedBox).additionalConstraints.widthConstraints(),
          const BoxConstraints.tightFor(width: 3.0),
        );
      } finally {
        debugOnRebuildDirtyWidget = previousCallback;
        debugPrint = previousPrint;
        debugPrintRebuildDirtyWidgets = previousLogging;
        root.update(RenderObjectToWidgetAdapter<RenderBox>(container: container));
        owner.finalizeTree();
        container.dispose();
        focusManager.dispose();
      }
    });
  }

  testWidgets('identical const widget is skipped', (WidgetTester tester) async {
    const box = ColoredBox(color: _blue);
    await tester.pumpWidget(box);
    final calls = <Element>[];
    final RebuildDirtyWidgetCallback? previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
      if (element.widget is ColoredBox) {
        calls.add(element);
      }
    };
    try {
      await tester.pumpWidget(box);
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(calls, isEmpty);
  });

  testWidgets('inherited dependency rebuild reports once', (WidgetTester tester) async {
    const Widget child = Padding(
      padding: EdgeInsetsDirectional.only(start: 12.0),
      child: SizedBox(),
    );
    await tester.pumpWidget(const Directionality(textDirection: TextDirection.ltr, child: child));
    final calls = <Element>[];
    final RebuildDirtyWidgetCallback? previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
      if (element.widget is Padding) {
        calls.add(element);
      }
    };
    try {
      await tester.pumpWidget(const Directionality(textDirection: TextDirection.rtl, child: child));
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(calls, hasLength(1));
    expect(
      tester.renderObject<RenderPadding>(find.byType(Padding)).textDirection,
      TextDirection.rtl,
    );
  });

  testWidgets('stateless mount and update report', (WidgetTester tester) async {
    final calls = <Element>[];
    final RebuildDirtyWidgetCallback? previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
      if (element.widget is Builder) {
        calls.add(element);
      }
    };
    try {
      await tester.pumpWidget(Builder(builder: (BuildContext context) => const SizedBox()));
      expect(calls, hasLength(1));
      calls.clear();
      await tester.pumpWidget(Builder(builder: (BuildContext context) => const SizedBox()));
      expect(calls, hasLength(1));
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
  });

  testWidgets('stateless logging reports mount and update', (WidgetTester tester) async {
    final messages = <String>[];
    final DebugPrintCallback previous = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null && message.contains('Builder')) {
        messages.add(message);
      }
    };
    debugPrintRebuildDirtyWidgets = true;
    try {
      await tester.pumpWidget(Builder(builder: (BuildContext context) => const SizedBox()));
      expect(messages, hasLength(1));
      expect(messages.single, startsWith('Building Builder'));
      messages.clear();
      await tester.pumpWidget(Builder(builder: (BuildContext context) => const SizedBox()));
      expect(messages, hasLength(1));
      expect(messages.single, startsWith('Rebuilding Builder'));
    } finally {
      debugPrintRebuildDirtyWidgets = false;
      debugPrint = previous;
    }
  });
}
