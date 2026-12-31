// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// reduced-test-set:
//   This file is run as part of a reduced test set in CI on Mac and Windows
//   machines.
@Tags(<String>['reduced-test-set'])
@TestOn('!chrome')
library;

import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker/leak_tracker.dart';

import '../impeller_test_helpers.dart';
import 'button_tester.dart';
import 'widget_inspector_test_utils.dart';

// Start of block of code where widget creation location line numbers and
// columns will impact whether tests pass.

class ClockDemo extends StatelessWidget {
  const ClockDemo({super.key});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          const Text('World Clock'),
          makeClock('Local', DateTime.now().timeZoneOffset.inHours),
          makeClock('UTC', 0),
          makeClock('New York, NY', -4),
          makeClock('Chicago, IL', -5),
          makeClock('Denver, CO', -6),
          makeClock('Los Angeles, CA', -7),
        ],
      ),
    );
  }

  Widget makeClock(String label, int utcOffset) {
    return Stack(
      children: <Widget>[
        const Icon(IconData(0xe6ce, fontFamily: 'MaterialIcons')),
        Text(label),
        ClockText(utcOffset: utcOffset),
      ],
    );
  }
}

class ClockText extends StatefulWidget {
  const ClockText({super.key, this.utcOffset = 0});

  final int utcOffset;

  @override
  State<ClockText> createState() => _ClockTextState();
}

class _ClockTextState extends State<ClockText> {
  DateTime? currentTime = DateTime.now();

  void updateTime() {
    setState(() {
      currentTime = DateTime.now();
    });
  }

  void stopClock() {
    setState(() {
      currentTime = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (currentTime == null) {
      return const Text('stopped');
    }
    return Text(currentTime!.toUtc().add(Duration(hours: widget.utcOffset)).toIso8601String());
  }
}

class TestHiddenWidget extends StatelessWidget {
  const TestHiddenWidget({super.key});

  @override
  Widget build(BuildContext context) => Container();
}

class TestVisibleWidget extends StatelessWidget {
  const TestVisibleWidget({super.key});

  @override
  Widget build(BuildContext context) => Container();
}

// End of block of code where widget creation location line numbers and
// columns will impact whether tests pass.

// Class to enable building trees of nodes with cycles between properties of
// nodes and the properties of those properties.
// This exposed a bug in code serializing DiagnosticsNode objects that did not
// handle these sorts of cycles robustly.
class CyclicDiagnostic extends DiagnosticableTree {
  CyclicDiagnostic(this.name);

  // Field used to create cyclic relationships.
  CyclicDiagnostic? related;
  final List<DiagnosticsNode> children = <DiagnosticsNode>[];

  final String name;

  @override
  String toStringShort() => '${objectRuntimeType(this, 'CyclicDiagnostic')}-$name';

  // We have to override toString to avoid the toString call itself triggering a
  // stack overflow.
  @override
  String toString({DiagnosticLevel minLevel = DiagnosticLevel.info}) {
    return toStringShort();
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<CyclicDiagnostic>('related', related));
  }

  @override
  List<DiagnosticsNode> debugDescribeChildren() => children;
}

class _CreationLocation {
  _CreationLocation({
    required this.id,
    required this.file,
    required this.line,
    required this.column,
    required this.name,
  });

  final int id;
  final String file;
  final int line;
  final int column;
  String? name;
}

class RenderRepaintBoundaryWithDebugPaint extends RenderRepaintBoundary {
  @override
  void debugPaintSize(PaintingContext context, Offset offset) {
    super.debugPaintSize(context, offset);
    assert(() {
      // Draw some debug paint UI interleaving creating layers and drawing
      // directly to the context's canvas.
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = const Color(0xFFFF0000);
      {
        final pictureLayer = PictureLayer(Offset.zero & size);
        final recorder = ui.PictureRecorder();
        final pictureCanvas = Canvas(recorder);
        pictureCanvas.drawCircle(Offset.zero, 20.0, paint);
        pictureLayer.picture = recorder.endRecording();
        context.addLayer(
          OffsetLayer()
            ..offset = offset
            ..append(pictureLayer),
        );
      }
      context.canvas.drawLine(offset, offset.translate(size.width, size.height), paint);
      {
        final pictureLayer = PictureLayer(Offset.zero & size);
        final recorder = ui.PictureRecorder();
        final pictureCanvas = Canvas(recorder);
        pictureCanvas.drawCircle(const Offset(20.0, 20.0), 20.0, paint);
        pictureLayer.picture = recorder.endRecording();
        context.addLayer(
          OffsetLayer()
            ..offset = offset
            ..append(pictureLayer),
        );
      }
      paint.color = const Color(0xFF0000FF);
      context.canvas.drawLine(offset, offset.translate(size.width * 0.5, size.height * 0.5), paint);
      return true;
    }());
  }
}

class RepaintBoundaryWithDebugPaint extends RepaintBoundary {
  /// Creates a widget that isolates repaints.
  const RepaintBoundaryWithDebugPaint({super.key, super.child});

  @override
  RenderRepaintBoundary createRenderObject(BuildContext context) {
    return RenderRepaintBoundaryWithDebugPaint();
  }
}

Widget _applyConstructor(Widget Function() constructor) => constructor();

class _TrivialWidget extends StatelessWidget {
  const _TrivialWidget() : super(key: const Key('singleton'));
  @override
  Widget build(BuildContext context) => const Text('Hello, world!');
}

int getChildLayerCount(OffsetLayer layer) {
  Layer? child = layer.firstChild;
  var count = 0;
  while (child != null) {
    count++;
    child = child.nextSibling;
  }
  return count;
}

extension TextFromString on String {
  @widgetFactory
  Widget text() {
    return Text(this);
  }
}

final List<Object> _weakValueTests = <Object>[
  1,
  1.0,
  'hello',
  true,
  false,
  Object(),
  <int>[3, 4],
  DateTime(2023),
];

void main() {
  group('$InspectorReferenceData', () {
    for (final Object item in _weakValueTests) {
      test('can be created for any type but $Record, $item', () async {
        final weakValue = InspectorReferenceData(item, 'id');
        expect(weakValue.value, item);
      });
    }

    test('throws for $Record', () async {
      expect(() => InspectorReferenceData((1, 2), 'id'), throwsA(isA<ArgumentError>()));
    });
  });

  group('$WeakMap', () {
    for (final Object item in _weakValueTests) {
      test('assigns and removes value, $item', () async {
        final weakMap = WeakMap<Object, Object>();
        weakMap[item] = 1;
        expect(weakMap[item], 1);
        expect(weakMap.remove(item), 1);
        expect(weakMap[item], null);
      });
    }

    for (final Object item in _weakValueTests) {
      test('returns null for absent value, $item', () async {
        final weakMap = WeakMap<Object, Object>();
        expect(weakMap[item], null);
      });
    }
  });

  _TestWidgetInspectorService.runTests();

  testWidgets('WidgetInspector does not crash at zero area', (WidgetTester tester) async {
    tester.view.physicalSize = Size.zero;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const TestWidgetsApp(
        home: Center(
          child: WidgetInspector(
            tapBehaviorButtonBuilder: null,
            exitWidgetSelectionButtonBuilder: null,
            moveExitWidgetSelectionButtonBuilder: null,
            child: Placeholder(),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(WidgetInspector)), Size.zero);
  });
}

class _TestWidgetInspectorService extends TestWidgetInspectorService {
  // These tests need access to protected members of WidgetInspectorService.
  static void runTests() {
    final service = TestWidgetInspectorService();
    WidgetInspectorService.instance = service;
    tearDown(() async {
      service.resetAllState();

      final TestWidgetsFlutterBinding binding = TestWidgetsFlutterBinding.instance;
      binding.debugShowWidgetInspectorOverride = false;
      binding.debugExcludeRootWidgetInspector = false;

      if (WidgetInspectorService.instance.isWidgetCreationTracked()) {
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.trackRebuildDirtyWidgets.name,
          <String, String>{'enabled': 'false'},
        );
      }
    });

    Future<void> pumpWidgetTreeWithABC(WidgetTester tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Text('a', textDirection: TextDirection.ltr),
              Text('b', textDirection: TextDirection.ltr),
              Text('c', textDirection: TextDirection.ltr),
              DisableWidgetInspectorScope(
                child: Column(
                  children: <Widget>[
                    TestHiddenWidget(),
                    EnableWidgetInspectorScope(child: TestVisibleWidget()),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    /// Returns the first [DiagnosticsNode] that isn't in a [DisableWidgetInspectorScope] and isn't
    /// an [EnableWidgetInspectorScope].
    DiagnosticsNode? getFirstVisibleNode(
      DiagnosticsNode node, [
      bool inDisableInspectorWidgetScope = false,
    ]) {
      final Object? value = node.value;
      if (value is Element) {
        if (value.widget is DisableWidgetInspectorScope || inDisableInspectorWidgetScope) {
          final List<DiagnosticsNode> children = node.getChildren();
          for (final child in children) {
            final DiagnosticsNode? result = getFirstVisibleNode(
              child,
              value.widget is! EnableWidgetInspectorScope,
            );
            if (result != null) {
              return result;
            }
          }
          return null;
        }
      }
      return node;
    }

    Element findElementABC(String letter) {
      assert(<String>['a', 'b', 'c'].contains(letter));
      return find.text(letter).evaluate().first;
    }

    test('objectToDiagnosticsNode returns null for non-diagnosticable', () {
      expect(WidgetInspectorService.objectToDiagnosticsNode(Alignment.bottomCenter), isNull);
    });

    test('WidgetInspector does not hold objects from GC', () async {
      List<DateTime>? someObject = <DateTime>[DateTime.now(), DateTime.now()];
      final String? id = service.toId(someObject, 'group_name');

      expect(id, isNotNull);

      final ref = WeakReference<Object>(someObject);
      someObject = null;

      // 1 should be enough for [fullGcCycles], but it is 3 to make sure tests are not flaky.
      await forceGC(fullGcCycles: 3);

      expect(ref.target, null);
    });

    testWidgets('WidgetInspector smoke test', (WidgetTester tester) async {
      // This is a smoke test to verify that adding the inspector doesn't crash.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Text('a', textDirection: TextDirection.ltr),
              Text('b', textDirection: TextDirection.ltr),
              Text('c', textDirection: TextDirection.ltr),
            ],
          ),
        ),
      );

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            exitWidgetSelectionButtonBuilder: null,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: Stack(
              children: <Widget>[
                Text('a', textDirection: TextDirection.ltr),
                Text('b', textDirection: TextDirection.ltr),
                Text('c', textDirection: TextDirection.ltr),
              ],
            ),
          ),
        ),
      );

      expect(true, isTrue); // Expect that we reach here without crashing.
    });

    testWidgets('WidgetInspector interaction test', (WidgetTester tester) async {
      // Enable widget selection mode.
      WidgetInspectorService.instance.isSelectMode = true;

      final log = <String>[];
      late GlobalKey exitWidgetSelectionButtonKey;
      final GlobalKey inspectorKey = GlobalKey();
      final GlobalKey topButtonKey = GlobalKey();
      final GlobalKey bottomButtonKey = GlobalKey();

      Widget exitWidgetSelectionButtonBuilder(
        BuildContext context, {
        required VoidCallback onPressed,
        required String semanticsLabel,
        required GlobalKey key,
      }) {
        exitWidgetSelectionButtonKey = key;
        return TestButton(
          onPressed: onPressed,
          key: key,
          behavior: HitTestBehavior.opaque,
          child: const SizedBox(width: 48.0, height: 48.0),
        );
      }

      String paragraphText(RenderParagraph paragraph) {
        final textSpan = paragraph.text as TextSpan;
        return textSpan.text!;
      }

      Future<void> tapAndVerifyWidgetSelection(
        Finder widgetFinder, {
        required bool isSelected,
        required GlobalKey widgetKey,
      }) async {
        // Tap on the widget.
        await tester.tap(widgetFinder, warnIfMissed: false);
        await tester.pump();

        // Verify the tap was intercepted by the Widget Inspector.
        final RenderObject renderObject = find.byKey(widgetKey).evaluate().first.renderObject!;
        expect(WidgetInspectorService.instance.selection.candidates, contains(renderObject));
      }

      Future<void> panAndVerifyWidgetSelection({
        required Finder startAt,
        required Finder endAt,
        required bool isSelected,
        required GlobalKey widgetKey,
      }) async {
        // Pan to the widget.
        final ui.Offset start = tester.getCenter(startAt);
        final ui.Offset end = tester.getCenter(endAt);
        await tester.dragFrom(
          tester.getCenter(startAt),
          Offset(end.dx - start.dx, end.dy - start.dy),
        );
        await tester.pump();

        // Verify the pan end was intercepted by the Widget Inspector.
        final RenderObject renderObject = find.byKey(widgetKey).evaluate().first.renderObject!;
        expect(WidgetInspectorService.instance.selection.candidates, contains(renderObject));
      }

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            key: inspectorKey,
            exitWidgetSelectionButtonBuilder: exitWidgetSelectionButtonBuilder,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: ListView(
              children: <Widget>[
                TestButton(
                  onPressed: () {
                    log.add('top');
                  },
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox(key: topButtonKey, height: 48.0, child: const Text('TOP')),
                ),
                TestButton(
                  onPressed: () {
                    log.add('bottom');
                  },
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox(key: bottomButtonKey, height: 48.0, child: const Text('BOTTOM')),
                ),
              ],
            ),
          ),
        ),
      );

      expect(WidgetInspectorService.instance.selection.current, isNull);

      // Tap on the top button and verify it's selected in the Inspector.
      await tapAndVerifyWidgetSelection(
        find.text('TOP'),
        isSelected: true,
        widgetKey: topButtonKey,
      );
      expect(log, equals(<String>[]));
      expect(
        paragraphText(WidgetInspectorService.instance.selection.current! as RenderParagraph),
        equals('TOP'),
      );

      // Tap on the bottom button and verify it's selected in the Inspector.
      await tapAndVerifyWidgetSelection(
        find.text('BOTTOM'),
        isSelected: true,
        widgetKey: bottomButtonKey,
      );
      expect(
        paragraphText(WidgetInspectorService.instance.selection.current! as RenderParagraph),
        equals('BOTTOM'),
      );
      expect(log, equals(<String>[]));

      // Now pan to the top button and verify it's selected in the Inspector.
      await panAndVerifyWidgetSelection(
        startAt: find.text('BOTTOM'),
        endAt: find.text('TOP'),
        isSelected: true,
        widgetKey: topButtonKey,
      );
      expect(
        paragraphText(WidgetInspectorService.instance.selection.current! as RenderParagraph),
        equals('TOP'),
      );
      expect(log, equals(<String>[]));

      // Now pan to the bottom button and verify it's selected in the Inspector.
      await panAndVerifyWidgetSelection(
        startAt: find.text('TOP'),
        endAt: find.text('BOTTOM'),
        isSelected: true,
        widgetKey: bottomButtonKey,
      );
      expect(
        paragraphText(WidgetInspectorService.instance.selection.current! as RenderParagraph),
        equals('BOTTOM'),
      );
      expect(log, equals(<String>[]));

      // Now exit selection mode by tapping the Exit Selection Mode button.
      await tester.tap(find.byKey(exitWidgetSelectionButtonKey));
      await tester.pump();

      // Ensure the inspector selection is now cleared.
      expect(WidgetInspectorService.instance.selection.current, isNull);
    });

    testWidgets('WidgetInspector non-invertible transform regression test', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            exitWidgetSelectionButtonBuilder: null,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: Transform(
              transform: Matrix4.identity()..scale(0.0),
              child: const Stack(
                children: <Widget>[
                  Text('a', textDirection: TextDirection.ltr),
                  Text('b', textDirection: TextDirection.ltr),
                  Text('c', textDirection: TextDirection.ltr),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(Transform), warnIfMissed: false);

      expect(true, isTrue); // Expect that we reach here without crashing.
    });

    testWidgets('WidgetInspector scroll test', (WidgetTester tester) async {
      // Enable widget selection mode.
      WidgetInspectorService.instance.isSelectMode = true;

      final Key childKey = UniqueKey();
      final GlobalKey inspectorKey = GlobalKey();
      late GlobalKey exitWidgetSelectionButtonKey;

      Widget exitWidgetSelectionButtonBuilder(
        BuildContext context, {
        required VoidCallback onPressed,
        required String semanticsLabel,
        required GlobalKey key,
      }) {
        exitWidgetSelectionButtonKey = key;
        return TestButton(
          onPressed: onPressed,
          key: key,
          behavior: HitTestBehavior.opaque,
          child: const SizedBox(width: 48.0, height: 48.0),
        );
      }

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            key: inspectorKey,
            exitWidgetSelectionButtonBuilder: exitWidgetSelectionButtonBuilder,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: ListView(
              dragStartBehavior: DragStartBehavior.down,
              children: <Widget>[Container(key: childKey, height: 5000.0)],
            ),
          ),
        ),
      );
      expect(tester.getTopLeft(find.byKey(childKey)).dy, equals(0.0));

      await tester.fling(
        find.byType(ListView),
        const Offset(0.0, -200.0),
        200.0,
        warnIfMissed: false,
      );
      await tester.pump();

      // Fling does nothing as are in inspect mode.
      expect(tester.getTopLeft(find.byKey(childKey)).dy, equals(0.0));

      await tester.fling(
        find.byType(ListView),
        const Offset(200.0, 0.0),
        200.0,
        warnIfMissed: false,
      );
      await tester.pump();

      // Fling still does nothing as are in inspect mode.
      expect(tester.getTopLeft(find.byKey(childKey)).dy, equals(0.0));

      await tester.tap(find.byType(ListView), warnIfMissed: false);
      await tester.pump();
      expect(WidgetInspectorService.instance.selection.current, isNotNull);

      // Now exit selection mode by tapping the Exit Selection Mode button.
      await tester.tap(find.byKey(exitWidgetSelectionButtonKey));
      await tester.pump();

      // Now out of inspect mode due to clicking the Exit Selection Mode button.
      await tester.fling(find.byType(ListView), const Offset(0.0, -200.0), 200.0);
      await tester.pump();

      expect(tester.getTopLeft(find.byKey(childKey)).dy, equals(-200.0));

      await tester.fling(find.byType(ListView), const Offset(0.0, 200.0), 200.0);
      await tester.pump();

      expect(tester.getTopLeft(find.byKey(childKey)).dy, equals(0.0));
    });

    testWidgets('WidgetInspector long press', (WidgetTester tester) async {
      // Enable widget selection mode.
      WidgetInspectorService.instance.isSelectMode = true;

      var didLongPress = false;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            exitWidgetSelectionButtonBuilder: null,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: GestureDetector(
              onLongPress: () {
                expect(didLongPress, isFalse);
                didLongPress = true;
              },
              child: const Text('target', textDirection: TextDirection.ltr),
            ),
          ),
        ),
      );

      await tester.longPress(find.text('target'), warnIfMissed: false);
      // The inspector will swallow the long press.
      expect(didLongPress, isFalse);
    });

    testWidgets('WidgetInspector offstage', (WidgetTester tester) async {
      // Enable widget selection mode.
      WidgetInspectorService.instance.isSelectMode = true;

      final GlobalKey inspectorKey = GlobalKey();
      final GlobalKey clickTarget = GlobalKey();

      Widget createSubtree({double? width, Key? key}) {
        return Stack(
          children: <Widget>[
            Positioned(
              key: key,
              left: 0.0,
              top: 0.0,
              width: width,
              height: 100.0,
              child: Text(width.toString(), textDirection: TextDirection.ltr),
            ),
          ],
        );
      }

      late final OverlayEntry entry1;
      addTearDown(
        () => entry1
          ..remove()
          ..dispose(),
      );
      late final OverlayEntry entry2;
      addTearDown(
        () => entry2
          ..remove()
          ..dispose(),
      );
      late final OverlayEntry entry3;
      addTearDown(
        () => entry3
          ..remove()
          ..dispose(),
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            key: inspectorKey,
            exitWidgetSelectionButtonBuilder: null,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: Overlay(
              initialEntries: <OverlayEntry>[
                entry1 = OverlayEntry(
                  maintainState: true,
                  builder: (BuildContext _) => createSubtree(width: 94.0),
                ),
                entry2 = OverlayEntry(
                  opaque: true,
                  maintainState: true,
                  builder: (BuildContext _) => createSubtree(width: 95.0),
                ),
                entry3 = OverlayEntry(
                  maintainState: true,
                  builder: (BuildContext _) => createSubtree(width: 96.0, key: clickTarget),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.longPress(find.byKey(clickTarget), warnIfMissed: false);
      // The object with width 95.0 wins over the object with width 94.0 because
      // the subtree with width 94.0 is offstage.
      expect(WidgetInspectorService.instance.selection.current?.semanticBounds.width, equals(95.0));

      // Exactly 2 out of the 3 text elements should be in the candidate list of
      // objects to select as only 2 are onstage.
      expect(
        WidgetInspectorService.instance.selection.candidates.whereType<RenderParagraph>().length,
        equals(2),
      );
    });

    testWidgets('WidgetInspector with Transform above', (WidgetTester tester) async {
      // Enable widget selection mode.
      WidgetInspectorService.instance.isSelectMode = true;

      final GlobalKey childKey = GlobalKey();
      final GlobalKey repaintBoundaryKey = GlobalKey();

      final mainTransform = Matrix4.identity()
        ..translate(50.0, 30.0)
        ..scale(0.8, 0.8)
        ..translate(100.0, 50.0);

      await tester.pumpWidget(
        RepaintBoundary(
          key: repaintBoundaryKey,
          child: ColoredBox(
            color: const Color(0xFF9E9E9E),
            child: Transform(
              transform: mainTransform,
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: WidgetInspector(
                  exitWidgetSelectionButtonBuilder: null,
                  moveExitWidgetSelectionButtonBuilder: null,
                  tapBehaviorButtonBuilder: null,
                  child: ColoredBox(
                    color: const Color(0xFFFFFFFF),
                    child: Center(
                      child: Container(
                        key: childKey,
                        height: 100.0,
                        width: 50.0,
                        color: const Color(0xFFF44336),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(childKey), warnIfMissed: false);
      await tester.pump();

      await expectLater(
        find.byKey(repaintBoundaryKey),
        matchesGoldenFile('inspector.overlay_positioning_with_transform.png'),
      );
    });

    testWidgets('Multiple widget inspectors', (WidgetTester tester) async {
      // Enable widget selection mode.
      WidgetInspectorService.instance.isSelectMode = true;

      // This test verifies that interacting with different inspectors
      // works correctly. This use case may be an app that displays multiple
      // apps inside (i.e. a storyboard).
      final GlobalKey selectButton1Key = GlobalKey();
      final GlobalKey selectButton2Key = GlobalKey();

      final GlobalKey inspector1Key = GlobalKey();
      final GlobalKey inspector2Key = GlobalKey();

      final GlobalKey child1Key = GlobalKey();
      final GlobalKey child2Key = GlobalKey();

      ExitWidgetSelectionButtonBuilder exitWidgetSelectionButtonBuilder(Key key) {
        return (
          BuildContext context, {
          required VoidCallback onPressed,
          required String semanticsLabel,
          required GlobalKey key,
        }) {
          return TestButton(
            onPressed: onPressed,
            key: key,
            behavior: HitTestBehavior.opaque,
            child: const SizedBox(width: 48.0, height: 48.0),
          );
        };
      }

      String paragraphText(RenderParagraph paragraph) {
        final textSpan = paragraph.text as TextSpan;
        return textSpan.text!;
      }

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: <Widget>[
              Flexible(
                child: WidgetInspector(
                  key: inspector1Key,
                  exitWidgetSelectionButtonBuilder: exitWidgetSelectionButtonBuilder(
                    selectButton1Key,
                  ),
                  moveExitWidgetSelectionButtonBuilder: null,
                  tapBehaviorButtonBuilder: null,
                  child: Container(key: child1Key, child: const Text('Child 1')),
                ),
              ),
              Flexible(
                child: WidgetInspector(
                  key: inspector2Key,
                  exitWidgetSelectionButtonBuilder: exitWidgetSelectionButtonBuilder(
                    selectButton2Key,
                  ),
                  moveExitWidgetSelectionButtonBuilder: null,
                  tapBehaviorButtonBuilder: null,
                  child: Container(key: child2Key, child: const Text('Child 2')),
                ),
              ),
            ],
          ),
        ),
      );

      await tester.tap(find.text('Child 1'), warnIfMissed: false);
      await tester.pump();
      expect(
        paragraphText(WidgetInspectorService.instance.selection.current! as RenderParagraph),
        equals('Child 1'),
      );

      await tester.tap(find.text('Child 2'), warnIfMissed: false);
      await tester.pump();
      expect(
        paragraphText(WidgetInspectorService.instance.selection.current! as RenderParagraph),
        equals('Child 2'),
      );
    });

    testWidgets("WidgetInspector isn't inserted into the widget tree when "
        'debugWillManuallyInjectWidgetInspector is set', (WidgetTester tester) async {
      final TestWidgetsFlutterBinding binding = TestWidgetsFlutterBinding.ensureInitialized();
      // Disable automatic insertion of WidgetInspector into the widget tree by WidgetsApp.
      binding.debugExcludeRootWidgetInspector = true;

      await tester.pumpWidget(
        WidgetsApp(color: const Color(0xFFFF0000), builder: (_, _) => const Text('Foo')),
      );

      // Verify that the widget inspector is disabled and there's no instances of WidgetInspector
      // in the tree.
      final Finder widgetInspectorFinder = find.byType(WidgetInspector);
      expect(binding.debugShowWidgetInspectorOverride, false);
      expect(widgetInspectorFinder, findsNothing);

      // Enable the widget inspector and verify WidgetInspector hasn't been inserted into the tree.
      binding.debugShowWidgetInspectorOverride = true;
      await tester.pump();
      expect(widgetInspectorFinder, findsNothing);
    });

    testWidgets(
      'On-device selection test',
      (WidgetTester tester) async {
        // Enable widget selection mode.
        WidgetInspectorService.instance.isSelectMode = true;

        final GlobalKey inspectorKey = GlobalKey();
        setupDefaultPubRootDirectory(service);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: WidgetInspector(
              key: inspectorKey,
              exitWidgetSelectionButtonBuilder: null,
              tapBehaviorButtonBuilder: null,
              moveExitWidgetSelectionButtonBuilder: null,
              child: const Text('Child 1'),
            ),
          ),
        );
        final Finder child = find.text('Child 1');
        final Element childElement = child.evaluate().first;

        await tester.tap(child, warnIfMissed: false);

        await tester.pump();

        // ensure that developer.inspect was called on the widget
        final List<Object?> objectsInspected = service.inspectedObjects();
        expect(objectsInspected, equals(<RenderObject?>[childElement.renderObject]));

        // ensure that a navigate event was sent for the renderObject
        final List<Map<Object, Object?>> navigateEventsPosted = service.dispatchedEvents(
          'navigate',
          stream: 'ToolEvent',
        );
        expect(navigateEventsPosted.length, equals(1));
        final Map<Object, Object?> event = navigateEventsPosted[0];
        final file = event['fileUri']! as String;
        final line = event['line']! as int;
        final column = event['column']! as int;
        expect(file, endsWith('widget_inspector_test.dart'));
        // We don't hardcode the actual lines the widgets are created on as that
        // would make this test fragile.
        expect(line, isNotNull);
        // Column numbers are more stable than line numbers.
        expect(column, equals(28));
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    group('On-device inspector buttons', () {
      Widget exitWidgetSelectionButtonBuilder(
        BuildContext context, {
        required VoidCallback onPressed,
        required String semanticsLabel,
        required GlobalKey key,
      }) {
        return TestButton(onPressed: onPressed, key: key, child: const Text('EXIT SELECT MODE'));
      }

      Widget moveWidgetSelectionButtonBuilder(
        BuildContext context, {
        required VoidCallback onPressed,
        required String semanticsLabel,
        bool usesDefaultAlignment = true,
      }) {
        return TestButton(
          onPressed: onPressed,
          child: Text(usesDefaultAlignment ? 'MOVE RIGHT' : 'MOVE LEFT'),
        );
      }

      Widget tapBehaviorButtonBuilder(
        BuildContext context, {
        required VoidCallback onPressed,
        required String semanticsLabel,
        required bool selectionOnTapEnabled,
      }) {
        return TestButton(
          onPressed: onPressed,
          child: Text(selectionOnTapEnabled ? 'SELECTION ON TAP' : 'APP INTERACTION ON TAP'),
        );
      }

      Finder buttonFinder(String buttonText) {
        return find.ancestor(of: find.text(buttonText), matching: find.byType(TestButton));
      }

      int navigateEventsCount() => service.dispatchedEvents('navigate', stream: 'ToolEvent').length;

      testWidgets(
        'Exit select mode button',
        (WidgetTester tester) async {
          // Enable widget selection mode.
          WidgetInspectorService.instance.isSelectMode = true;

          final GlobalKey inspectorKey = GlobalKey();
          setupDefaultPubRootDirectory(service);

          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: WidgetInspector(
                key: inspectorKey,
                exitWidgetSelectionButtonBuilder: exitWidgetSelectionButtonBuilder,
                tapBehaviorButtonBuilder: null,
                moveExitWidgetSelectionButtonBuilder: null,
                child: const Column(children: <Widget>[Text('Child 1'), Text('Child 2')]),
              ),
            ),
          );

          // tap on child 1
          final Finder child1 = find.text('Child 1');
          await tester.tap(child1, warnIfMissed: false);
          await tester.pump();

          // ensure that developer.inspect was called on child 1
          expect(
            service.inspectedObjects(),
            equals(<RenderObject?>[child1.evaluate().first.renderObject]),
          );

          // ensure that there was a single navigate event
          expect(navigateEventsCount(), equals(1));

          // tap the exit selection mode button
          final Finder exitButton = buttonFinder('EXIT SELECT MODE');
          expect(exitButton, findsOneWidget);
          await tester.tap(exitButton);
          await tester.pump();

          // tap on child 2
          final Finder child2 = find.text('Child 2');
          await tester.tap(child2, warnIfMissed: false);
          await tester.pump();

          // ensure that developer.inspect was still only called on child 1
          expect(
            service.inspectedObjects(),
            equals(<RenderObject?>[child1.evaluate().first.renderObject]),
          );

          // ensure that there is still only a single navigate event
          expect(navigateEventsCount(), equals(1));
        },
        // [intended] Test requires --track-widget-creation flag.
        skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
      );

      testWidgets(
        '[LTR] Move button group to the right then left',
        (WidgetTester tester) async {
          WidgetInspectorService.instance.isSelectMode = true;
          final GlobalKey inspectorKey = GlobalKey();
          setupDefaultPubRootDirectory(service);

          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: WidgetInspector(
                key: inspectorKey,
                exitWidgetSelectionButtonBuilder: exitWidgetSelectionButtonBuilder,
                moveExitWidgetSelectionButtonBuilder: moveWidgetSelectionButtonBuilder,
                tapBehaviorButtonBuilder: null,
                child: const Text('APP'),
              ),
            ),
          );

          final Finder exitButton = buttonFinder('EXIT SELECT MODE');
          expect(exitButton, findsOneWidget);
          final Finder moveRightButton = buttonFinder('MOVE RIGHT');
          expect(moveRightButton, findsOneWidget);
          final double initialExitButtonX = tester.getCenter(exitButton).dx;

          await tester.tap(moveRightButton);
          await tester.pump();

          final Finder moveLeftButton = buttonFinder('MOVE LEFT');
          expect(moveLeftButton, findsOneWidget);
          final double movedExitButtonX = tester.getCenter(exitButton).dx;

          expect(initialExitButtonX, lessThan(movedExitButtonX), reason: 'LTR: should move right');

          await tester.tap(moveLeftButton);
          await tester.pump();

          final double finalExitButtonX = tester.getCenter(exitButton).dx;
          expect(finalExitButtonX, equals(initialExitButtonX));
        },
        // [intended] Test requires --track-widget-creation flag.
        skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
      );

      testWidgets(
        '[RTL] Move button group to the left then right',
        (WidgetTester tester) async {
          WidgetInspectorService.instance.isSelectMode = true;
          final GlobalKey inspectorKey = GlobalKey();
          setupDefaultPubRootDirectory(service);

          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.rtl,
              child: WidgetInspector(
                key: inspectorKey,
                exitWidgetSelectionButtonBuilder: exitWidgetSelectionButtonBuilder,
                moveExitWidgetSelectionButtonBuilder: moveWidgetSelectionButtonBuilder,
                tapBehaviorButtonBuilder: null,
                child: const Text('APP'),
              ),
            ),
          );

          final Finder exitButton = buttonFinder('EXIT SELECT MODE');
          expect(exitButton, findsOneWidget);
          final Finder moveRightButton = buttonFinder('MOVE RIGHT');
          expect(moveRightButton, findsOneWidget);
          final double initialExitButtonX = tester.getCenter(exitButton).dx;

          await tester.tap(moveRightButton);
          await tester.pump();

          final Finder moveLeftButton = buttonFinder('MOVE LEFT');
          expect(moveLeftButton, findsOneWidget);
          final double movedExitButtonX = tester.getCenter(exitButton).dx;

          expect(
            initialExitButtonX,
            greaterThan(movedExitButtonX),
            reason: 'RTL: should move left',
          );

          await tester.tap(moveLeftButton);
          await tester.pump();

          final double finalExitButtonX = tester.getCenter(exitButton).dx;
          expect(finalExitButtonX, equals(initialExitButtonX));
        },
        // [intended] Test requires --track-widget-creation flag.
        skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
      );

      testWidgets(
        'Tap behavior button',
        (WidgetTester tester) async {
          // Enable widget selection mode.
          WidgetInspectorService.instance.isSelectMode = true;

          // Pump the test widget.
          final GlobalKey inspectorKey = GlobalKey();
          setupDefaultPubRootDirectory(service);
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: WidgetInspector(
                key: inspectorKey,
                exitWidgetSelectionButtonBuilder: exitWidgetSelectionButtonBuilder,
                tapBehaviorButtonBuilder: tapBehaviorButtonBuilder,
                moveExitWidgetSelectionButtonBuilder: null,
                child: const Row(children: <Widget>[Text('Child 1'), Text('Child 2')]),
              ),
            ),
          );

          // Verify there are no navigate events yet.
          expect(navigateEventsCount(), equals(0));

          // Tap on the first child widget.
          final Finder child1 = find.text('Child 1');
          await tester.tap(child1, warnIfMissed: false);
          await tester.pump();

          // Verify the selection matches the first child widget.
          final Element child1Element = child1.evaluate().first;
          expect(service.selection.current, equals(child1Element.renderObject));

          // Verify that a navigate event was sent.
          expect(navigateEventsCount(), equals(1));

          // Tap on the SELECTION ON TAP button.
          final Finder tapBehaviorButtonBefore = buttonFinder('SELECTION ON TAP');
          expect(tapBehaviorButtonBefore, findsOneWidget);
          await tester.tap(tapBehaviorButtonBefore);
          await tester.pump();

          // Verify the tap behavior button's UI has been updated.
          expect(tapBehaviorButtonBefore, findsNothing);
          final Finder tapBehaviorButtonAfter = buttonFinder('APP INTERACTION ON TAP');
          expect(tapBehaviorButtonAfter, findsOneWidget);

          // Tap on the second child widget.
          final Finder child2 = find.text('Child 2');
          await tester.tap(child2, warnIfMissed: false);
          await tester.pump();

          // Verify there is no selection.
          expect(service.selection.current, isNull);

          // Verify no navigate events were sent.
          expect(navigateEventsCount(), equals(1));

          // Tap on the SELECTION ON TAP button again.
          await tester.tap(tapBehaviorButtonAfter);
          await tester.pump();

          // Verify the tap behavior button's UI has been reset.
          expect(tapBehaviorButtonAfter, findsNothing);
          expect(tapBehaviorButtonBefore, findsOneWidget);

          // Tap on the second child widget again.
          await tester.tap(child2, warnIfMissed: false);
          await tester.pump();

          // Verify the selection now matches the second child widget.
          final Element child2Element = child2.evaluate().first;
          expect(service.selection.current, equals(child2Element.renderObject));

          // Verify another navigate event was sent.
          expect(navigateEventsCount(), equals(2));
        },
        // [intended] Test requires --track-widget-creation flag.
        skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
      );

      testWidgets(
        'Inspector buttons respect bottom viewPadding and do not overlap system navigation bar',
        (WidgetTester tester) async {
          WidgetInspectorService.instance.isSelectMode = true;

          const fakeBottomPadding = 50.0;
          const exitLabel = 'exit';
          const moveLabel = 'move';
          const tapLabel = 'tap';

          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: MediaQuery(
                data: const MediaQueryData(viewPadding: EdgeInsets.only(bottom: fakeBottomPadding)),
                child: WidgetInspector(
                  exitWidgetSelectionButtonBuilder: (
                    context, {
                    required key,
                    required onPressed,
                    required semanticsLabel,
                  }) => const Text(exitLabel),
                  moveExitWidgetSelectionButtonBuilder: (
                    context, {
                    required onPressed,
                    required semanticsLabel,
                    bool? usesDefaultAlignment,
                  }) => const Text(moveLabel),
                  tapBehaviorButtonBuilder: (
                    context, {
                    required onPressed,
                    required selectionOnTapEnabled,
                    required semanticsLabel,
                  }) => const Text(tapLabel),
                  child: const SizedBox(),
                ),
              ),
            ),
          );

          final Map<String, Finder> buttons = {
            'exit': find.text(exitLabel),
            'move': find.text(moveLabel),
            'tap': find.text(tapLabel),
          };

          buttons.forEach((name, finder) {
            expect(finder, findsOneWidget, reason: 'Button "$name" should exist');

            final Positioned positioned = tester.widget<Positioned>(
              find.ancestor(of: finder, matching: find.byType(Positioned)),
            );

            expect(
              positioned.bottom,
              fakeBottomPadding,
              reason: 'Button "$name" should sit exactly above bottom viewPadding',
            );
          });

          WidgetInspectorService.instance.isSelectMode = false;
        },
      );
    });

    testWidgets('test transformDebugCreator will re-order if after stack trace', (
      WidgetTester tester,
    ) async {
      final bool widgetTracked = WidgetInspectorService.instance.isWidgetCreationTracked();
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Text('a'),
              Text('b', textDirection: TextDirection.ltr),
              Text('c', textDirection: TextDirection.ltr),
            ],
          ),
        ),
      );
      final Element elementA = find.text('a').evaluate().first;
      service.setSelection(elementA, 'my-group');
      late String pubRootTest;
      if (widgetTracked) {
        final jsonObject =
            json.decode(service.getSelectedWidget(null, 'my-group')) as Map<String, Object?>;
        final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
        expect(creationLocation, isNotNull);
        final fileA = creationLocation['file']! as String;
        expect(fileA, endsWith('widget_inspector_test.dart'));
        expect(jsonObject, isNot(contains('createdByLocalProject')));
        final List<String> segments = Uri.parse(fileA).pathSegments;
        // Strip a couple subdirectories away to generate a plausible pub root
        // directory.
        pubRootTest = '/${segments.take(segments.length - 2).join('/')}';
        service.resetPubRootDirectories();
        service.addPubRootDirectories(<String>[pubRootTest]);
      }
      final builder = DiagnosticPropertiesBuilder();
      builder.add(StringProperty('dummy1', 'value'));
      builder.add(StringProperty('dummy2', 'value'));
      builder.add(DiagnosticsStackTrace('When the exception was thrown, this was the stack', null));
      builder.add(DiagnosticsDebugCreator(DebugCreator(elementA)));

      final nodes = List<DiagnosticsNode>.of(debugTransformDebugCreator(builder.properties));
      expect(nodes.length, 5);
      expect(nodes[0].runtimeType, StringProperty);
      expect(nodes[0].name, 'dummy1');
      expect(nodes[1].runtimeType, StringProperty);
      expect(nodes[1].name, 'dummy2');
      // transformed node should come in front of stack trace.
      if (widgetTracked) {
        expect(nodes[2].runtimeType, DiagnosticsBlock);
        final node = nodes[2] as DiagnosticsBlock;
        final List<DiagnosticsNode> children = node.getChildren();
        expect(children.length, 1);
        final child = children[0] as ErrorDescription;
        expect(child.valueToString(), contains(Uri.parse(pubRootTest).path));
      } else {
        expect(nodes[2].runtimeType, ErrorDescription);
        final node = nodes[2] as ErrorDescription;
        expect(
          node.valueToString().startsWith('Widget creation tracking is currently disabled.'),
          true,
        );
      }
      expect(nodes[3].runtimeType, ErrorSpacer);
      expect(nodes[4].runtimeType, DiagnosticsStackTrace);
    });

    testWidgets(
      'test transformDebugCreator will not re-order if before stack trace',
      (WidgetTester tester) async {
        final bool widgetTracked = WidgetInspectorService.instance.isWidgetCreationTracked();
        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(
              children: <Widget>[
                Text('a'),
                Text('b', textDirection: TextDirection.ltr),
                Text('c', textDirection: TextDirection.ltr),
              ],
            ),
          ),
        );
        final Element elementA = find.text('a').evaluate().first;
        late String pubRootTest;
        if (widgetTracked) {
          final jsonObject =
              json.decode(service.getSelectedWidget(null, 'my-group')) as Map<String, Object?>;
          final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
          expect(creationLocation, isNotNull);
          final fileA = creationLocation['file']! as String;
          expect(fileA, endsWith('widget_inspector_test.dart'));
          expect(jsonObject, isNot(contains('createdByLocalProject')));
          final List<String> segments = Uri.parse(fileA).pathSegments;
          // Strip a couple subdirectories away to generate a plausible pub root
          // directory.
          pubRootTest = '/${segments.take(segments.length - 2).join('/')}';
          service.resetPubRootDirectories();
          service.addPubRootDirectories(<String>[pubRootTest]);
        }
        final builder = DiagnosticPropertiesBuilder();
        builder.add(StringProperty('dummy1', 'value'));
        builder.add(DiagnosticsDebugCreator(DebugCreator(elementA)));
        builder.add(StringProperty('dummy2', 'value'));
        builder.add(
          DiagnosticsStackTrace('When the exception was thrown, this was the stack', null),
        );

        final nodes = List<DiagnosticsNode>.of(debugTransformDebugCreator(builder.properties));
        expect(nodes.length, 5);
        expect(nodes[0].runtimeType, StringProperty);
        expect(nodes[0].name, 'dummy1');
        // transformed node stays at original place.
        if (widgetTracked) {
          expect(nodes[1].runtimeType, DiagnosticsBlock);
          final node = nodes[1] as DiagnosticsBlock;
          final List<DiagnosticsNode> children = node.getChildren();
          expect(children.length, 1);
          final child = children[0] as ErrorDescription;
          expect(child.valueToString(), contains(Uri.parse(pubRootTest).path));
        } else {
          expect(nodes[1].runtimeType, ErrorDescription);
          final node = nodes[1] as ErrorDescription;
          expect(
            node.valueToString().startsWith('Widget creation tracking is currently disabled.'),
            true,
          );
        }
        expect(nodes[2].runtimeType, ErrorSpacer);
        expect(nodes[3].runtimeType, StringProperty);
        expect(nodes[3].name, 'dummy2');
        expect(nodes[4].runtimeType, DiagnosticsStackTrace);
      },
      // [intended] Test requires --no-track-widget-creation flag.
      skip: WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets(
      'test transformDebugCreator will add DevToolsDeepLinkProperty for overflow errors',
      (WidgetTester tester) async {
        activeDevToolsServerAddress = 'http://127.0.0.1:9100';
        connectedVmServiceUri = 'http://127.0.0.1:55269/798ay5al_FM=/';

        setupDefaultPubRootDirectory(service);

        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(
              children: <Widget>[
                Text('a'),
                Text('b', textDirection: TextDirection.ltr),
                Text('c', textDirection: TextDirection.ltr),
              ],
            ),
          ),
        );
        final Element elementA = find.text('a').evaluate().first;

        final builder = DiagnosticPropertiesBuilder();
        builder.add(ErrorSummary('A RenderFlex overflowed by 273 pixels on the bottom'));
        builder.add(DiagnosticsDebugCreator(DebugCreator(elementA)));
        builder.add(StringProperty('dummy2', 'value'));

        final nodes = List<DiagnosticsNode>.of(debugTransformDebugCreator(builder.properties));
        expect(nodes.length, 6);
        expect(nodes[0].runtimeType, ErrorSummary);
        expect(nodes[1].runtimeType, DiagnosticsBlock);
        expect(nodes[2].runtimeType, ErrorSpacer);
        expect(nodes[3].runtimeType, DevToolsDeepLinkProperty);
        expect(nodes[4].runtimeType, ErrorSpacer);
        expect(nodes[5].runtimeType, StringProperty);
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets(
      'test transformDebugCreator will not add DevToolsDeepLinkProperty for non-overflow errors',
      (WidgetTester tester) async {
        activeDevToolsServerAddress = 'http://127.0.0.1:9100';
        connectedVmServiceUri = 'http://127.0.0.1:55269/798ay5al_FM=/';
        setupDefaultPubRootDirectory(service);

        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(
              children: <Widget>[
                Text('a'),
                Text('b', textDirection: TextDirection.ltr),
                Text('c', textDirection: TextDirection.ltr),
              ],
            ),
          ),
        );
        final Element elementA = find.text('a').evaluate().first;

        final builder = DiagnosticPropertiesBuilder();
        builder.add(ErrorSummary('some other error'));
        builder.add(DiagnosticsDebugCreator(DebugCreator(elementA)));
        builder.add(StringProperty('dummy2', 'value'));

        final nodes = List<DiagnosticsNode>.of(debugTransformDebugCreator(builder.properties));
        expect(nodes.length, 4);
        expect(nodes[0].runtimeType, ErrorSummary);
        expect(nodes[1].runtimeType, DiagnosticsBlock);
        expect(nodes[2].runtimeType, ErrorSpacer);
        expect(nodes[3].runtimeType, StringProperty);
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets(
      'test transformDebugCreator will not add DevToolsDeepLinkProperty if devtoolsServerAddress is unavailable',
      (WidgetTester tester) async {
        activeDevToolsServerAddress = null;
        connectedVmServiceUri = 'http://127.0.0.1:55269/798ay5al_FM=/';
        setupDefaultPubRootDirectory(service);

        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(
              children: <Widget>[
                Text('a'),
                Text('b', textDirection: TextDirection.ltr),
                Text('c', textDirection: TextDirection.ltr),
              ],
            ),
          ),
        );
        final Element elementA = find.text('a').evaluate().first;

        final builder = DiagnosticPropertiesBuilder();
        builder.add(ErrorSummary('A RenderFlex overflowed by 273 pixels on the bottom'));
        builder.add(DiagnosticsDebugCreator(DebugCreator(elementA)));
        builder.add(StringProperty('dummy2', 'value'));

        final nodes = List<DiagnosticsNode>.of(debugTransformDebugCreator(builder.properties));
        expect(nodes.length, 4);
        expect(nodes[0].runtimeType, ErrorSummary);
        expect(nodes[1].runtimeType, DiagnosticsBlock);
        expect(nodes[2].runtimeType, ErrorSpacer);
        expect(nodes[3].runtimeType, StringProperty);
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    // TODO(CoderDake): Clean up pubRootDirectory tests https://github.com/flutter/flutter/issues/107186
    group('pubRootDirectory', () {
      const directoryA = '/a/b/c';
      const directoryB = '/d/e/f';
      const directoryC = '/g/h/i';

      setUp(() {
        service.resetPubRootDirectories();
      });

      group('addPubRootDirectories', () {
        test('can add multiple directories', () async {
          const directories = <String>[directoryA, directoryB];
          service.addPubRootDirectories(directories);

          final List<String> pubRoots = await service.currentPubRootDirectories;
          expect(pubRoots, unorderedEquals(directories));
        });

        test('can add multiple directories separately', () async {
          service.addPubRootDirectories(<String>[directoryA]);
          service.addPubRootDirectories(<String>[directoryB]);
          service.addPubRootDirectories(<String>[]);

          final List<String> pubRoots = await service.currentPubRootDirectories;
          expect(pubRoots, unorderedEquals(<String>[directoryA, directoryB]));
        });

        test('handles duplicates', () async {
          const directories = <String>[directoryA, 'file://$directoryA', directoryB, directoryB];
          service.addPubRootDirectories(directories);

          final List<String> pubRoots = await service.currentPubRootDirectories;
          expect(pubRoots, unorderedEquals(<String>[directoryA, directoryB]));
        });
      });

      group('removePubRootDirectories', () {
        setUp(() {
          service.resetPubRootDirectories();
          service.addPubRootDirectories(<String>[directoryA, directoryB, directoryC]);
        });

        test('removes multiple directories', () async {
          service.removePubRootDirectories(<String>[directoryA, directoryB]);

          final List<String> pubRoots = await service.currentPubRootDirectories;
          expect(pubRoots, equals(<String>[directoryC]));
        });

        test('removes multiple directories separately', () async {
          service.removePubRootDirectories(<String>[directoryA]);
          service.removePubRootDirectories(<String>[directoryB]);
          service.removePubRootDirectories(<String>[]);

          final List<String> pubRoots = await service.currentPubRootDirectories;
          expect(pubRoots, equals(<String>[directoryC]));
        });

        test('handles duplicates', () async {
          service.removePubRootDirectories(<String>[
            'file://$directoryA',
            directoryA,
            directoryB,
            directoryB,
          ]);

          final List<String> pubRoots = await service.currentPubRootDirectories;
          expect(pubRoots, equals(<String>[directoryC]));
        });

        test("does nothing if the directories doesn't exist ", () async {
          service.removePubRootDirectories(<String>['/x/y/z']);

          final List<String> pubRoots = await service.currentPubRootDirectories;
          expect(pubRoots, unorderedEquals(<String>[directoryA, directoryB, directoryC]));
        });
      });
    });

    group('Widget Inspector Service API', () {
      group('Does not require flag --track-widget-location', () {
        test('null id', () {
          service.disposeAllGroups();
          expect(service.toObject(null), isNull);
          expect(service.toId(null, 'test-group'), isNull);
        });

        test('dispose group', () {
          service.disposeAllGroups();
          final a = Object();
          const group1 = 'group-1';
          const group2 = 'group-2';
          const group3 = 'group-3';
          final String? aId = service.toId(a, group1);
          expect(service.toId(a, group2), equals(aId));
          expect(service.toId(a, group3), equals(aId));
          service.disposeGroup(group1);
          service.disposeGroup(group2);
          expect(service.toObject(aId), equals(a));
          service.disposeGroup(group3);
          expect(() => service.toObject(aId), throwsFlutterError);
        });

        test('dispose id', () {
          service.disposeAllGroups();
          final a = Object();
          final b = Object();
          const group1 = 'group-1';
          const group2 = 'group-2';
          final String? aId = service.toId(a, group1);
          final String? bId = service.toId(b, group1);
          expect(service.toId(a, group2), equals(aId));
          service.disposeId(bId, group1);
          expect(() => service.toObject(bId), throwsFlutterError);
          service.disposeId(aId, group1);
          expect(service.toObject(aId), equals(a));
          service.disposeId(aId, group2);
          expect(() => service.toObject(aId), throwsFlutterError);
        });

        test('toObjectForSourceLocation', () {
          const group = 'test-group';
          const widget = Text('a', textDirection: TextDirection.ltr);
          service.disposeAllGroups();
          final String id = service.toId(widget, group)!;
          expect(service.toObjectForSourceLocation(id), equals(widget));
          final Element element = widget.createElement();
          final String elementId = service.toId(element, group)!;
          expect(service.toObjectForSourceLocation(elementId), equals(widget));
          expect(element, isNot(equals(widget)));
          service.disposeGroup(group);
          expect(() => service.toObjectForSourceLocation(elementId), throwsFlutterError);
        });

        test('object id test', () {
          const a = Text('a', textDirection: TextDirection.ltr);
          const b = Text('b', textDirection: TextDirection.ltr);
          const c = Text('c', textDirection: TextDirection.ltr);
          const d = Text('d', textDirection: TextDirection.ltr);

          const group1 = 'group-1';
          const group2 = 'group-2';
          const group3 = 'group-3';
          service.disposeAllGroups();

          final String? aId = service.toId(a, group1);
          final String? bId = service.toId(b, group2);
          final String? cId = service.toId(c, group3);
          final String? dId = service.toId(d, group1);
          // Make sure we get a consistent id if we add the object to a group multiple
          // times.
          expect(aId, equals(service.toId(a, group1)));
          expect(service.toObject(aId), equals(a));
          expect(service.toObject(aId), isNot(equals(b)));
          expect(service.toObject(bId), equals(b));
          expect(service.toObject(cId), equals(c));
          expect(service.toObject(dId), equals(d));
          // Make sure we get a consistent id even if we add the object to a different
          // group.
          expect(aId, equals(service.toId(a, group3)));
          expect(aId, isNot(equals(bId)));
          expect(aId, isNot(equals(cId)));

          service.disposeGroup(group3);
        });

        testWidgets('maybeSetSelection', (WidgetTester tester) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          final Element elementB = findElementABC('b');

          service.disposeAllGroups();
          service.selection.clear();
          var selectionChangedCount = 0;
          service.selectionChangedCallback = () => selectionChangedCount++;
          service.setSelection('invalid selection');
          expect(selectionChangedCount, equals(0));
          expect(service.selection.currentElement, isNull);
          service.setSelection(elementA);
          expect(selectionChangedCount, equals(1));
          expect(service.selection.currentElement, equals(elementA));
          expect(service.selection.current, equals(elementA.renderObject));

          service.setSelection(elementB.renderObject);
          expect(selectionChangedCount, equals(2));
          expect(service.selection.current, equals(elementB.renderObject));
          expect(
            service.selection.currentElement,
            equals((elementB.renderObject!.debugCreator! as DebugCreator).element),
          );

          service.setSelection('invalid selection');
          expect(selectionChangedCount, equals(2));
          expect(service.selection.current, equals(elementB.renderObject));

          service.setSelectionById(service.toId(elementA, 'my-group'));
          expect(selectionChangedCount, equals(3));
          expect(service.selection.currentElement, equals(elementA));
          expect(service.selection.current, equals(elementA.renderObject));

          service.setSelectionById(service.toId(elementA, 'my-group'));
          expect(selectionChangedCount, equals(3));
          expect(service.selection.currentElement, equals(elementA));
        });

        testWidgets('defunct selection regression test', (WidgetTester tester) async {
          await tester.pumpWidget(
            const Directionality(
              textDirection: TextDirection.ltr,
              child: Stack(children: <Widget>[Text('a', textDirection: TextDirection.ltr)]),
            ),
          );
          final Element elementA = find.text('a').evaluate().first;

          service.setSelection(elementA);
          expect(service.selection.currentElement, equals(elementA));
          expect(service.selection.current, equals(elementA.renderObject));

          await tester.pumpWidget(
            const SizedBox(child: Text('b', textDirection: TextDirection.ltr)),
          );
          // Selection is now empty as the element is defunct.
          expect(service.selection.currentElement, equals(null));
          expect(service.selection.current, equals(null));

          // Verify that getting the debug creation location of the defunct element
          // does not crash.
          expect(debugIsLocalCreationLocation(elementA), isFalse);

          // Verify that generating json for a defunct element does not crash.
          expect(
            elementA.toDiagnosticsNode().toJsonMap(
              InspectorSerializationDelegate(service: service, includeProperties: true),
            ),
            isNotNull,
          );

          final Element elementB = find.text('b').evaluate().first;
          service.setSelection(elementB);
          expect(service.selection.currentElement, equals(elementB));
          expect(service.selection.current, equals(elementB.renderObject));

          // Set selection back to a defunct element.
          service.setSelection(elementA);

          expect(service.selection.currentElement, equals(null));
          expect(service.selection.current, equals(null));
        });

        testWidgets('getParentChain', (WidgetTester tester) async {
          const group = 'test-group';

          await pumpWidgetTreeWithABC(tester);

          service.disposeAllGroups();
          final Element elementB = findElementABC('b');
          final String bId = service.toId(elementB, group)!;
          final Object? jsonList = json.decode(service.getParentChain(bId, group));
          expect(jsonList, isList);
          final chainElements = jsonList! as List<Object?>;
          final List<Element> expectedChain = elementB.debugGetDiagnosticChain().reversed.toList();
          // Sanity check that the chain goes back to the root.
          expect(expectedChain.first, tester.binding.rootElement);

          expect(chainElements.length, equals(expectedChain.length));
          for (var i = 0; i < expectedChain.length; i += 1) {
            expect(chainElements[i], isMap);
            final chainNode = chainElements[i]! as Map<String, Object?>;
            final Element element = expectedChain[i];
            expect(chainNode['node'], isMap);
            final jsonNode = chainNode['node']! as Map<String, Object?>;
            expect(service.toObject(jsonNode['valueId']! as String), equals(element));

            expect(chainNode['children'], isList);
            final jsonChildren = chainNode['children']! as List<Object?>;
            final childrenElements = <Element>[];
            element.visitChildren(childrenElements.add);
            expect(jsonChildren.length, equals(childrenElements.length));
            if (i + 1 == expectedChain.length) {
              expect(chainNode['childIndex'], isNull);
            } else {
              expect(
                chainNode['childIndex'],
                equals(childrenElements.indexOf(expectedChain[i + 1])),
              );
            }
            for (var j = 0; j < childrenElements.length; j += 1) {
              expect(jsonChildren[j], isMap);
              final childJson = jsonChildren[j]! as Map<String, Object?>;
              expect(
                service.toObject(childJson['valueId']! as String),
                equals(childrenElements[j]),
              );
            }
          }
        });

        test('getProperties', () {
          const Diagnosticable diagnosticable = Text('a', textDirection: TextDirection.ltr);
          const group = 'group';
          service.disposeAllGroups();
          final String id = service.toId(diagnosticable, group)!;
          final propertiesJson = json.decode(service.getProperties(id, group)) as List<Object?>;
          final List<DiagnosticsNode> properties = diagnosticable
              .toDiagnosticsNode()
              .getProperties();
          expect(properties, isNotEmpty);
          expect(propertiesJson.length, equals(properties.length));
          for (var i = 0; i < propertiesJson.length; ++i) {
            final propertyJson = propertiesJson[i]! as Map<String, Object?>;
            expect(
              service.toObject(propertyJson['valueId'] as String?),
              equals(properties[i].value),
            );
          }
        });

        testWidgets('getChildren', (WidgetTester tester) async {
          const group = 'test-group';

          await pumpWidgetTreeWithABC(tester);

          final DiagnosticsNode diagnostic = find
              .byType(Stack)
              .evaluate()
              .first
              .toDiagnosticsNode();
          service.disposeAllGroups();
          final String id = service.toId(diagnostic, group)!;
          final propertiesJson = json.decode(service.getChildren(id, group)) as List<Object?>;
          final List<DiagnosticsNode> children = diagnostic.getChildren();
          expect(children.length, equals(4));
          expect(propertiesJson.length, equals(children.length));

          for (var i = 0; i < propertiesJson.length; ++i) {
            final propertyJson = propertiesJson[i]! as Map<String, Object?>;
            expect(
              service.toObject(propertyJson['valueId']! as String),
              equals(getFirstVisibleNode(children[i])?.value),
            );
          }
        });
      });

      group(
        'Requires flag --track-widget-creation',
        () {
          late final String pubRootTest;

          setUpAll(() {
            pubRootTest = generateTestPubRootDirectory(service);
          });

          setUp(() {
            service.disposeAllGroups();
            service.resetPubRootDirectories();
          });

          group('addPubRootDirectories', () {
            testWidgets(
              'does not have createdByLocalProject when there are no pubRootDirectories',
              (WidgetTester tester) async {
                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');
                service.setSelection(elementA, 'my-group');

                final jsonObject = json.decode(
                  service.getSelectedWidget(null, 'my-group'),
                ) as Map<String, Object?>;
                final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;

                expect(creationLocation, isNotNull);
                final fileA = creationLocation['file']! as String;
                expect(fileA, endsWith('widget_inspector_test.dart'));
                expect(jsonObject, isNot(contains('createdByLocalProject')));
              },
            );

            testWidgets(
              'has createdByLocalProject when the element is part of the pubRootDirectory',
              (WidgetTester tester) async {
                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');

                service.addPubRootDirectories(<String>[pubRootTest]);

                service.setSelection(elementA, 'my-group');
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  contains('createdByLocalProject'),
                );
              },
            );

            testWidgets(
              'does not have createdByLocalProject when widget package directory is a suffix of a pubRootDirectory',
              (WidgetTester tester) async {
                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');
                service.setSelection(elementA, 'my-group');

                service.addPubRootDirectories(<String>['/invalid/$pubRootTest']);
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  isNot(contains('createdByLocalProject')),
                );
              },
            );

            testWidgets(
              'has createdByLocalProject when the pubRootDirectory is prefixed with file://',
              (WidgetTester tester) async {
                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');
                service.setSelection(elementA, 'my-group');

                service.addPubRootDirectories(<String>['file://$pubRootTest']);
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  contains('createdByLocalProject'),
                );
              },
            );

            testWidgets(
              'does not have createdByLocalProject when thePubRootDirectory has a different suffix',
              (WidgetTester tester) async {
                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');
                service.setSelection(elementA, 'my-group');

                service.addPubRootDirectories(<String>['$pubRootTest/different']);
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  isNot(contains('createdByLocalProject')),
                );
              },
            );

            testWidgets(
              'has createdByLocalProject even if another pubRootDirectory does not match',
              (WidgetTester tester) async {
                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');
                service.setSelection(elementA, 'my-group');

                service.addPubRootDirectories(<String>['/invalid/$pubRootTest', pubRootTest]);
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  contains('createdByLocalProject'),
                );
              },
            );

            testWidgets(
              'widget is part of core framework and is the child of a widget in the package pubRootDirectories',
              (WidgetTester tester) async {
                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');
                final Element richText = find
                    .descendant(of: find.text('a'), matching: find.byType(RichText))
                    .evaluate()
                    .first;
                service.setSelection(richText, 'my-group');
                service.addPubRootDirectories(<String>[pubRootTest]);

                final jsonObject = json.decode(
                  service.getSelectedWidget(null, 'my-group'),
                ) as Map<String, Object?>;
                expect(jsonObject, isNot(contains('createdByLocalProject')));
                final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
                expect(creationLocation, isNotNull);
                // This RichText widget is created by the build method of the Text widget
                // thus the creation location is in text.dart not basic.dart
                final List<String> pathSegmentsFramework = Uri.parse(
                  creationLocation['file']! as String,
                ).pathSegments;
                expect(
                  pathSegmentsFramework.join('/'),
                  endsWith('/flutter/lib/src/widgets/text.dart'),
                );

                // Strip off /src/widgets/text.dart.
                final pubRootFramework =
                    '/${pathSegmentsFramework.take(pathSegmentsFramework.length - 3).join('/')}';
                service.resetPubRootDirectories();
                service.addPubRootDirectories(<String>[pubRootFramework]);
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  contains('createdByLocalProject'),
                );
                service.setSelection(elementA, 'my-group');
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  isNot(contains('createdByLocalProject')),
                );

                service.setPubRootDirectories(<String>[pubRootFramework, pubRootTest]);
                service.setSelection(elementA, 'my-group');
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  contains('createdByLocalProject'),
                );
                service.setSelection(richText, 'my-group');
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  contains('createdByLocalProject'),
                );
              },
            );
          });

          group('createdByLocalProject', () {
            setUp(() {
              service.resetPubRootDirectories();
            });

            testWidgets('reacts to add and removing pubRootDirectories', (
              WidgetTester tester,
            ) async {
              await pumpWidgetTreeWithABC(tester);
              final Element elementA = findElementABC('a');

              service.addPubRootDirectories(<String>[
                pubRootTest,
                'file://$pubRootTest',
                '/unrelated/$pubRootTest',
              ]);

              service.setSelection(elementA, 'my-group');
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                contains('createdByLocalProject'),
              );

              service.removePubRootDirectories(<String>[pubRootTest]);

              service.setSelection(elementA, 'my-group');
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                isNot(contains('createdByLocalProject')),
              );
            });

            testWidgets('does not match when the package directory does not match', (
              WidgetTester tester,
            ) async {
              await pumpWidgetTreeWithABC(tester);
              final Element elementA = findElementABC('a');
              service.setSelection(elementA, 'my-group');

              service.addPubRootDirectories(<String>[
                '$pubRootTest/different',
                '/unrelated/$pubRootTest',
              ]);
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                isNot(contains('createdByLocalProject')),
              );
            });

            testWidgets(
              'has createdByLocalProject when the pubRootDirectory is prefixed with file://',
              (WidgetTester tester) async {
                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');
                service.setSelection(elementA, 'my-group');

                service.addPubRootDirectories(<String>['file://$pubRootTest']);
                expect(
                  json.decode(service.getSelectedWidget(null, 'my-group')),
                  contains('createdByLocalProject'),
                );
              },
            );

            testWidgets('can handle consecutive calls to add', (WidgetTester tester) async {
              await pumpWidgetTreeWithABC(tester);
              final Element elementA = findElementABC('a');
              service.setSelection(elementA, 'my-group');

              service.addPubRootDirectories(<String>[pubRootTest]);
              service.addPubRootDirectories(<String>['/invalid/$pubRootTest']);
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                contains('createdByLocalProject'),
              );
            });
            testWidgets('can handle removing an unrelated pubRootDirectory', (
              WidgetTester tester,
            ) async {
              await pumpWidgetTreeWithABC(tester);
              final Element elementA = findElementABC('a');
              service.setSelection(elementA, 'my-group');

              service.addPubRootDirectories(<String>[pubRootTest, '/invalid/$pubRootTest']);
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                contains('createdByLocalProject'),
              );

              service.removePubRootDirectories(<String>['/invalid/$pubRootTest']);
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                contains('createdByLocalProject'),
              );
            });

            testWidgets('can handle parent widget being part of a separate package', (
              WidgetTester tester,
            ) async {
              await pumpWidgetTreeWithABC(tester);
              final Element elementA = findElementABC('a');
              final Element richText = find
                  .descendant(of: find.text('a'), matching: find.byType(RichText))
                  .evaluate()
                  .first;
              service.setSelection(richText, 'my-group');
              service.addPubRootDirectories(<String>[pubRootTest]);

              final jsonObject =
                  json.decode(service.getSelectedWidget(null, 'my-group')) as Map<String, Object?>;
              expect(jsonObject, isNot(contains('createdByLocalProject')));
              final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
              expect(creationLocation, isNotNull);
              // This RichText widget is created by the build method of the Text widget
              // thus the creation location is in text.dart not basic.dart
              final List<String> pathSegmentsFramework = Uri.parse(
                creationLocation['file']! as String,
              ).pathSegments;
              expect(
                pathSegmentsFramework.join('/'),
                endsWith('/flutter/lib/src/widgets/text.dart'),
              );

              // Strip off /src/widgets/text.dart.
              final pubRootFramework =
                  '/${pathSegmentsFramework.take(pathSegmentsFramework.length - 3).join('/')}';
              service.resetPubRootDirectories();
              service.addPubRootDirectories(<String>[pubRootFramework]);
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                contains('createdByLocalProject'),
              );
              service.setSelection(elementA, 'my-group');
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                isNot(contains('createdByLocalProject')),
              );

              service.resetPubRootDirectories();
              service.addPubRootDirectories(<String>[pubRootFramework, pubRootTest]);
              service.setSelection(elementA, 'my-group');
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                contains('createdByLocalProject'),
              );
              service.setSelection(richText, 'my-group');
              expect(
                json.decode(service.getSelectedWidget(null, 'my-group')),
                contains('createdByLocalProject'),
              );
            });
          });

          testWidgets('creationLocation', (WidgetTester tester) async {
            await tester.pumpWidget(
              Directionality(
                textDirection: TextDirection.ltr,
                child: Stack(
                  children: <Widget>[
                    const Text('a'),
                    const Text('b', textDirection: TextDirection.ltr),
                    'c'.text(),
                  ],
                ),
              ),
            );
            final Element elementA = find.text('a').evaluate().first;
            final Element elementB = find.text('b').evaluate().first;
            final Element elementC = find.text('c').evaluate().first;

            service.disposeAllGroups();
            service.resetPubRootDirectories();
            service.setSelection(elementA, 'my-group');
            final jsonA =
                json.decode(service.getSelectedWidget(null, 'my-group')) as Map<String, Object?>;
            final creationLocationA = jsonA['creationLocation']! as Map<String, Object?>;
            expect(creationLocationA, isNotNull);
            final fileA = creationLocationA['file']! as String;
            final lineA = creationLocationA['line']! as int;
            final columnA = creationLocationA['column']! as int;
            final nameA = creationLocationA['name']! as String;
            expect(nameA, equals('Text'));

            service.setSelection(elementB, 'my-group');
            final jsonB =
                json.decode(service.getSelectedWidget(null, 'my-group')) as Map<String, Object?>;
            final creationLocationB = jsonB['creationLocation']! as Map<String, Object?>;
            expect(creationLocationB, isNotNull);
            final fileB = creationLocationB['file']! as String;
            final lineB = creationLocationB['line']! as int;
            final columnB = creationLocationB['column']! as int;
            final nameB = creationLocationB['name'] as String?;
            expect(nameB, equals('Text'));

            service.setSelection(elementC, 'my-group');
            final jsonC =
                json.decode(service.getSelectedWidget(null, 'my-group')) as Map<String, Object?>;
            final creationLocationC = jsonC['creationLocation']! as Map<String, Object?>;
            expect(creationLocationC, isNotNull);
            final fileC = creationLocationC['file']! as String;
            final lineC = creationLocationC['line']! as int;
            final columnC = creationLocationC['column']! as int;
            final nameC = creationLocationC['name'] as String?;
            expect(nameC, equals('TextFromString|text'));

            expect(fileA, endsWith('widget_inspector_test.dart'));
            expect(fileA, equals(fileB));
            expect(fileA, equals(fileC));
            // We don't hardcode the actual lines the widgets are created on as that
            // would make this test fragile.
            expect(lineA + 1, equals(lineB));
            expect(lineB + 1, equals(lineC));
            // Column numbers are more stable than line numbers.
            expect(columnA, equals(27));
            expect(columnA, equals(columnB));
            expect(columnC, equals(25));
          });

          group('setSelection notifiers', () {
            setUp(() {
              service.disposeAllGroups();
              setupDefaultPubRootDirectory(service);
            });

            void verifyDeveloperInspectCalled<T>(T object) {
              // Ensure that developer.inspect was called on the widget.
              final List<Object?> objectsInspected = service.inspectedObjects();
              expect(objectsInspected, equals(<T>[object]));
            }

            void verifyNavigateEvent({
              required String expectedFileEnding,
              required int? expectedColumn,
            }) {
              // Ensure that a navigate event was sent for the element.
              final List<Map<Object, Object?>> navigateEventsPosted = service.dispatchedEvents(
                'navigate',
                stream: 'ToolEvent',
              );
              expect(navigateEventsPosted.length, equals(1));
              final Map<Object, Object?> event = navigateEventsPosted[0];

              // Verify the file URI.
              final file = event['fileUri']! as String;
              expect(file, endsWith(expectedFileEnding));

              // Verify the column number.
              final column = event['column']! as int;
              expect(column, expectedColumn == null ? isNotNull : equals(expectedColumn));

              // Verify the line number is not null. Note: We don't hardcode the
              // actual lines the widgets are created on as that would make this
              // test fragile.
              final line = event['line']! as int;
              expect(line, isNotNull);
            }

            testWidgets('for an Element in the local project', (WidgetTester tester) async {
              await pumpWidgetTreeWithABC(tester);
              final Element elementA = find.text('a').evaluate().first;

              // Select the widget.
              service.setSelection(elementA, 'my-group');

              // Verify the correct events were dispatched in response.
              verifyDeveloperInspectCalled<Element>(elementA);
              verifyNavigateEvent(
                expectedFileEnding: 'widget_inspector_test.dart',
                expectedColumn: 15,
              );
            });

            testWidgets('for an Element outside the local project', (WidgetTester tester) async {
              await pumpWidgetTreeWithABC(tester);
              // Note: RichText is an implementation widget of Text.
              final Element richTextElement = find.byType(RichText).first.evaluate().first;

              // Select the widget.
              service.setSelection(richTextElement, 'my-group');

              // Verify the correct events were dispatched in response.
              verifyDeveloperInspectCalled<Element>(richTextElement);
              verifyNavigateEvent(
                expectedFileEnding: 'text.dart',
                expectedColumn: null, // Including column is too fragile.
              );
            });

            testWidgets('for a Render Object outside the local project', (
              WidgetTester tester,
            ) async {
              await pumpWidgetTreeWithABC(tester);
              final Element elementA = find.text('a').evaluate().first;

              // Select the render object for the widget.
              service.setSelection(elementA.renderObject, 'my-group');

              // Verify the correct events were dispatched in response.
              verifyDeveloperInspectCalled<RenderObject>(elementA.renderObject!);
              verifyNavigateEvent(
                // The Text widget does not have a render object, the backing
                // render object is provided by RichText which is defined in
                // text.dart.
                expectedFileEnding: 'text.dart',
                expectedColumn: null, // Including column is too fragile.
              );
            });

            testWidgets('for a RenderObject in the local project', (WidgetTester tester) async {
              await pumpWidgetTreeWithABC(tester);
              final Element stackElement = find.byType(Stack).evaluate().first;

              // Select the render object for the widget.
              service.setSelection(stackElement.renderObject, 'my-group');

              // Verify the correct events were dispatched in response.
              verifyDeveloperInspectCalled<RenderObject>(stackElement.renderObject!);
              verifyNavigateEvent(
                expectedFileEnding: 'widget_inspector_test.dart',
                expectedColumn: 18,
              );
            });
          });

          group('Widget Tree APIs', () {
            /// Gets the widget using [WidgetInspectorServiceExtensions.getSelectedWidget]
            /// for the given [element].
            Future<Map<String, dynamic>> selectedWidgetResponseForElement(Element element) async {
              service
                ..disposeAllGroups()
                ..resetPubRootDirectories()
                ..setSelection(element, 'my-group');

              return (await service.testExtension(
                    WidgetInspectorServiceExtensions.getSelectedWidget.name,
                    <String, String>{'objectGroup': 'my-group'},
                  ))!
                  as Map<String, dynamic>;
            }

            /// Verifies the creation location is expected for the given
            /// [responseJson].
            Map<String, Object?> verifyAndReturnCreationLocation(
              Map<String, dynamic> responseJson,
            ) {
              final creationLocation = responseJson['creationLocation']! as Map<String, Object?>;
              expect(creationLocation, isNotNull);
              return creationLocation;
            }

            /// Verifies the test file is expected for the given
            /// [creationLocation].
            String verifyAndReturnTestFile(Map<String, Object?> creationLocation) {
              final testFile = creationLocation['file']! as String;
              expect(testFile, endsWith('widget_inspector_test.dart'));
              return testFile;
            }

            /// Adds a pub root directory for the given [testFile].
            void addPubRootDirectoryFor(String testFile) {
              final List<String> segments = Uri.parse(testFile).pathSegments;
              // Strip a couple subdirectories away to generate a plausible pub
              // root directory.
              final pubRootTest = '/${segments.take(segments.length - 2).join('/')}';
              service
                ..resetPubRootDirectories()
                ..addPubRootDirectories(<String>[pubRootTest]);
            }

            /// Gets the children nodes from the JSON response.
            List<Object?> childrenFromJsonResponse(Map<String, Object?> json) {
              return (json['children'] as List<Object?>?) ?? <Object?>[];
            }

            /// Gets the children nodes using a call to
            /// [WidgetInspectorServiceExtensions.getChildrenSummaryTree].
            Future<List<Object?>> childrenFromGetChildrenSummaryTree(
              String valueId,
              String group,
            ) async {
              return (await service.testExtension(
                    WidgetInspectorServiceExtensions.getChildrenSummaryTree.name,
                    <String, String>{'arg': valueId, 'objectGroup': group},
                  ))!
                  as List<Object?>;
            }

            /// Returns whether the child was created by the local project.
            bool wasCreatedByLocalProject(Map<String, Object?> childJson) {
              return childJson['createdByLocalProject'] == true;
            }

            /// Returns whether the child is missing the "type" field.
            ///
            /// This should always be true for nodes in the widget tree without
            /// full details.
            bool isMissingType(Map<String, Object?> childJson) {
              return childJson['type'] == null;
            }

            /// Returns whether the child has a description matching [description].
            bool hasDescription(Map<String, Object?> childJson, {required String description}) {
              return childJson['description'] == description;
            }

            /// Returns whether the child has a text preview matching [preview].
            bool hasTextPreview(Map<String, Object?> childJson, {required String preview}) {
              return childJson['textPreview'] == preview;
            }

            /// Verifies that the children from the JSON response are identical to
            /// those from [WidgetInspectorServiceExtensions.getChildrenSummaryTree].
            Future<void> verifyChildrenMatchOtherApi(
              Map<String, Object?> jsonResponse, {
              required String group,
              bool checkForPreviews = false,
            }) async {
              List<Object?> children = childrenFromJsonResponse(jsonResponse);
              List<Object?> childrenFromOtherApi = await childrenFromGetChildrenSummaryTree(
                jsonResponse['valueId']! as String,
                group,
              );

              // Verify that the number of children are the same,
              expect(children.length, equals(1));
              expect(children.length, equals(childrenFromOtherApi.length));

              // Get the first child.
              var child = children[0]! as Map<String, Object?>;
              var childFromOtherApi = childrenFromOtherApi[0]! as Map<String, Object?>;

              // Verify the first child is the same.
              expect(child['description'], startsWith('Directionality'));
              expect(child['description'], equals(childFromOtherApi['description']));
              expect(child['valueId'], equals(childFromOtherApi['valueId']));

              // Get the first child's children.
              children = childrenFromJsonResponse(child);
              childrenFromOtherApi = await childrenFromGetChildrenSummaryTree(
                childFromOtherApi['valueId']! as String,
                group,
              );

              // Verify the first child's children are the same length.
              expect(children.length, equals(1));
              expect(children.length, equals(childrenFromOtherApi.length));

              // Get the first child's first child.
              child = children[0]! as Map<String, Object?>;
              childFromOtherApi = childrenFromOtherApi[0]! as Map<String, Object?>;

              // Verify the first child's first child is the same.
              expect(child['description'], startsWith('Stack'));
              expect(child['description'], equals(childFromOtherApi['description']));
              expect(child['valueId'], equals(childFromOtherApi['valueId']));

              // Get the first child's first child's children.
              children = childrenFromJsonResponse(child);
              childrenFromOtherApi = await childrenFromGetChildrenSummaryTree(
                childFromOtherApi['valueId']! as String,
                group,
              );

              // Verify the first child's first child's children are the same
              // length.
              expect(children.length, equals(4));
              expect(children.length, equals(childrenFromOtherApi.length));

              // Get the first child's first child's third child.
              child = children[2]! as Map<String, Object?>;
              childFromOtherApi = childrenFromOtherApi[2]! as Map<String, Object?>;

              // Verify the first child's first child's third child are the same.
              expect(child['description'], startsWith('Text'));
              expect(child['description'], childFromOtherApi['description']);
              expect(child['valueId'], equals(childFromOtherApi['valueId']));

              // If the tree was requested with previews, then check that the
              // child has the `textPreview` key:
              if (checkForPreviews) {
                expect(hasTextPreview(child, preview: 'c'), isTrue);
              }

              // Get the first child's first child's third child's children.
              children = childrenFromJsonResponse(child);
              childrenFromOtherApi = await childrenFromGetChildrenSummaryTree(
                childFromOtherApi['valueId']! as String,
                group,
              );

              // Verify first child's first child's third child's has no children.
              expect(children.length, equals(0));
              expect(childrenFromOtherApi.length, equals(children.length));
            }

            bool allChildrenSatisfyCondition(
              Map<String, Object?> treeRoot, {
              required bool Function(Map<String, Object?> child) condition,
            }) {
              final List<Object?> children = childrenFromJsonResponse(treeRoot);
              for (var childIdx = 0; childIdx < children.length; childIdx++) {
                final child = children[childIdx]! as Map<String, Object?>;
                if (!condition(child)) {
                  return false;
                }
                if (!allChildrenSatisfyCondition(child, condition: condition)) {
                  return false;
                }
              }

              return true;
            }

            bool oneChildSatisfiesCondition(
              Map<String, Object?> treeRoot, {
              required bool Function(Map<String, Object?> child) condition,
            }) {
              final List<Object?> children = childrenFromJsonResponse(treeRoot);
              for (var childIdx = 0; childIdx < children.length; childIdx++) {
                final child = children[childIdx]! as Map<String, Object?>;
                if (condition(child)) {
                  return true;
                }
                if (oneChildSatisfiesCondition(child, condition: condition)) {
                  return true;
                }
              }

              return false;
            }

            /// Determines which API to call to get the summary tree.
            String getExtensionApiToCall({
              required bool useGetRootWidgetTreeApi,
              required bool withPreviews,
            }) {
              if (useGetRootWidgetTreeApi) {
                return WidgetInspectorServiceExtensions.getRootWidgetTree.name;
              } else if (withPreviews) {
                return WidgetInspectorServiceExtensions.getRootWidgetSummaryTreeWithPreviews.name;
              } else {
                return WidgetInspectorServiceExtensions.getRootWidgetSummaryTree.name;
              }
            }

            /// Determines which parameters to use for the summary tree API call.
            Map<String, String> getExtensionApiParams({
              required bool useGetRootWidgetTreeApi,
              required String groupName,
              required bool withPreviews,
            }) {
              if (useGetRootWidgetTreeApi) {
                return <String, String>{
                  'groupName': groupName,
                  'isSummaryTree': 'true',
                  'withPreviews': '$withPreviews',
                };
              } else if (withPreviews) {
                return <String, String>{'groupName': groupName};
              } else {
                return <String, String>{'objectGroup': groupName};
              }
            }

            void testWidgetInspectorScopes(Map<String, Object?> rootJson) {
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'TestVisibleWidget') &&
                        wasCreatedByLocalProject(child);
                  },
                ),
                isTrue,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'TestHiddenWidget') &&
                        wasCreatedByLocalProject(child);
                  },
                ),
                isFalse,
              );
            }

            for (final useGetRootWidgetTreeApi in <bool>[true, false]) {
              final String extensionApiNoPreviews = getExtensionApiToCall(
                useGetRootWidgetTreeApi: useGetRootWidgetTreeApi,
                withPreviews: false,
              );
              final String extensionApiWithPreviews = getExtensionApiToCall(
                useGetRootWidgetTreeApi: useGetRootWidgetTreeApi,
                withPreviews: true,
              );

              testWidgets('summary tree using ext.flutter.inspector.$extensionApiNoPreviews', (
                WidgetTester tester,
              ) async {
                const group = 'test-group';
                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');
                final Map<String, dynamic> jsonA = await selectedWidgetResponseForElement(elementA);

                service.resetPubRootDirectories();

                var rootJson =
                    (await service.testExtension(
                          extensionApiNoPreviews,
                          getExtensionApiParams(
                            useGetRootWidgetTreeApi: useGetRootWidgetTreeApi,
                            groupName: group,
                            withPreviews: false,
                          ),
                        ))!
                        as Map<String, Object?>;

                // We haven't yet properly specified which directories are summary tree
                // directories so we get an empty tree other than the root that is always
                // included.
                final Object? rootWidget = service.toObject(rootJson['valueId']! as String);
                expect(rootWidget, equals(WidgetsBinding.instance.rootElement));
                final childrenJson = rootJson['children']! as List<Object?>;
                // There are no summary tree children.
                expect(childrenJson.length, equals(0));

                final Map<String, Object?> creationLocation = verifyAndReturnCreationLocation(
                  jsonA,
                );
                final String testFile = verifyAndReturnTestFile(creationLocation);
                addPubRootDirectoryFor(testFile);

                rootJson =
                    (await service.testExtension(
                          extensionApiNoPreviews,
                          getExtensionApiParams(
                            useGetRootWidgetTreeApi: useGetRootWidgetTreeApi,
                            groupName: group,
                            withPreviews: false,
                          ),
                        ))!
                        as Map<String, Object?>;

                expect(
                  allChildrenSatisfyCondition(rootJson, condition: wasCreatedByLocalProject),
                  isTrue,
                );
                await verifyChildrenMatchOtherApi(rootJson, group: group);
              });

              testWidgets(
                'summary tree with previews using ext.flutter.inspector.$extensionApiWithPreviews',
                (WidgetTester tester) async {
                  const group = 'test-group';

                  await pumpWidgetTreeWithABC(tester);
                  final Element elementA = findElementABC('a');
                  final Map<String, dynamic> jsonA = await selectedWidgetResponseForElement(
                    elementA,
                  );

                  final Map<String, Object?> creationLocation = verifyAndReturnCreationLocation(
                    jsonA,
                  );
                  final String testFile = verifyAndReturnTestFile(creationLocation);
                  addPubRootDirectoryFor(testFile);

                  final rootJson =
                      (await service.testExtension(
                            extensionApiWithPreviews,
                            getExtensionApiParams(
                              useGetRootWidgetTreeApi: useGetRootWidgetTreeApi,
                              groupName: group,
                              withPreviews: true,
                            ),
                          ))!
                          as Map<String, Object?>;

                  expect(
                    allChildrenSatisfyCondition(rootJson, condition: wasCreatedByLocalProject),
                    isTrue,
                  );
                  await verifyChildrenMatchOtherApi(rootJson, group: group, checkForPreviews: true);
                },
              );
            }

            testWidgets('full tree using ext.flutter.inspector.getRootWidgetTree', (
              WidgetTester tester,
            ) async {
              const group = 'test-group';

              await pumpWidgetTreeWithABC(tester);
              final Element elementA = findElementABC('a');
              final Map<String, dynamic> jsonA = await selectedWidgetResponseForElement(elementA);

              final Map<String, Object?> creationLocation = verifyAndReturnCreationLocation(jsonA);
              final String testFile = verifyAndReturnTestFile(creationLocation);
              addPubRootDirectoryFor(testFile);

              final rootJson =
                  (await service.testExtension(
                        WidgetInspectorServiceExtensions.getRootWidgetTree.name,
                        <String, String>{
                          'groupName': group,
                          'isSummaryTree': 'false',
                          'withPreviews': 'false',
                        },
                      ))!
                      as Map<String, Object?>;

              expect(allChildrenSatisfyCondition(rootJson, condition: isMissingType), isFalse);
              expect(
                allChildrenSatisfyCondition(rootJson, condition: wasCreatedByLocalProject),
                isFalse,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'Text') &&
                        wasCreatedByLocalProject(child) &&
                        !hasTextPreview(child, preview: 'a');
                  },
                ),
                isTrue,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'Text') &&
                        wasCreatedByLocalProject(child) &&
                        !hasTextPreview(child, preview: 'b');
                  },
                ),
                isTrue,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'Text') &&
                        wasCreatedByLocalProject(child) &&
                        !hasTextPreview(child, preview: 'c');
                  },
                ),
                isTrue,
              );
              testWidgetInspectorScopes(rootJson);
            });

            testWidgets('tree without full details using ext.flutter.inspector.getRootWidgetTree', (
              WidgetTester tester,
            ) async {
              const group = 'test-group';

              await pumpWidgetTreeWithABC(tester);
              final Element elementA = findElementABC('a');
              final Map<String, dynamic> jsonA = await selectedWidgetResponseForElement(elementA);

              final Map<String, Object?> creationLocation = verifyAndReturnCreationLocation(jsonA);
              final String testFile = verifyAndReturnTestFile(creationLocation);
              addPubRootDirectoryFor(testFile);

              final rootJson =
                  (await service.testExtension(
                        WidgetInspectorServiceExtensions.getRootWidgetTree.name,
                        <String, String>{
                          'groupName': group,
                          'isSummaryTree': 'false',
                          'withPreviews': 'false',
                          'fullDetails': 'false',
                        },
                      ))!
                      as Map<String, Object?>;

              expect(allChildrenSatisfyCondition(rootJson, condition: isMissingType), isTrue);
              expect(
                allChildrenSatisfyCondition(rootJson, condition: wasCreatedByLocalProject),
                isFalse,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'Text') &&
                        wasCreatedByLocalProject(child) &&
                        !hasTextPreview(child, preview: 'a');
                  },
                ),
                isTrue,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'Text') &&
                        wasCreatedByLocalProject(child) &&
                        !hasTextPreview(child, preview: 'b');
                  },
                ),
                isTrue,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'Text') &&
                        wasCreatedByLocalProject(child) &&
                        !hasTextPreview(child, preview: 'c');
                  },
                ),
                isTrue,
              );
              testWidgetInspectorScopes(rootJson);
            });

            testWidgets('full tree with previews using ext.flutter.inspector.getRootWidgetTree', (
              WidgetTester tester,
            ) async {
              const group = 'test-group';

              await pumpWidgetTreeWithABC(tester);
              final Element elementA = findElementABC('a');
              final Map<String, dynamic> jsonA = await selectedWidgetResponseForElement(elementA);

              final Map<String, Object?> creationLocation = verifyAndReturnCreationLocation(jsonA);
              final String testFile = verifyAndReturnTestFile(creationLocation);
              addPubRootDirectoryFor(testFile);

              final rootJson =
                  (await service.testExtension(
                        WidgetInspectorServiceExtensions.getRootWidgetTree.name,
                        <String, String>{
                          'groupName': group,
                          'isSummaryTree': 'false',
                          'withPreviews': 'true',
                        },
                      ))!
                      as Map<String, Object?>;

              expect(allChildrenSatisfyCondition(rootJson, condition: isMissingType), isFalse);
              expect(
                allChildrenSatisfyCondition(rootJson, condition: wasCreatedByLocalProject),
                isFalse,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'Text') &&
                        wasCreatedByLocalProject(child) &&
                        hasTextPreview(child, preview: 'a');
                  },
                ),
                isTrue,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'Text') &&
                        wasCreatedByLocalProject(child) &&
                        hasTextPreview(child, preview: 'b');
                  },
                ),
                isTrue,
              );
              expect(
                oneChildSatisfiesCondition(
                  rootJson,
                  condition: (Map<String, Object?> child) {
                    return hasDescription(child, description: 'Text') &&
                        wasCreatedByLocalProject(child) &&
                        hasTextPreview(child, preview: 'c');
                  },
                ),
                isTrue,
              );
              testWidgetInspectorScopes(rootJson);
            });

            testWidgets(
              'tree without full details and with previews using ext.flutter.inspector.getRootWidgetTree',
              (WidgetTester tester) async {
                const group = 'test-group';

                await pumpWidgetTreeWithABC(tester);
                final Element elementA = findElementABC('a');
                final Map<String, dynamic> jsonA = await selectedWidgetResponseForElement(elementA);

                final Map<String, Object?> creationLocation = verifyAndReturnCreationLocation(
                  jsonA,
                );
                final String testFile = verifyAndReturnTestFile(creationLocation);
                addPubRootDirectoryFor(testFile);

                final rootJson =
                    (await service.testExtension(
                          WidgetInspectorServiceExtensions.getRootWidgetTree.name,
                          <String, String>{
                            'groupName': group,
                            'isSummaryTree': 'false',
                            'withPreviews': 'true',
                            'fullDetails': 'false',
                          },
                        ))!
                        as Map<String, Object?>;

                expect(allChildrenSatisfyCondition(rootJson, condition: isMissingType), isTrue);
                expect(
                  allChildrenSatisfyCondition(rootJson, condition: wasCreatedByLocalProject),
                  isFalse,
                );
                expect(
                  oneChildSatisfiesCondition(
                    rootJson,
                    condition: (Map<String, Object?> child) {
                      return hasDescription(child, description: 'Text') &&
                          wasCreatedByLocalProject(child) &&
                          hasTextPreview(child, preview: 'a');
                    },
                  ),
                  isTrue,
                );
                expect(
                  oneChildSatisfiesCondition(
                    rootJson,
                    condition: (Map<String, Object?> child) {
                      return hasDescription(child, description: 'Text') &&
                          wasCreatedByLocalProject(child) &&
                          hasTextPreview(child, preview: 'b');
                    },
                  ),
                  isTrue,
                );
                expect(
                  oneChildSatisfiesCondition(
                    rootJson,
                    condition: (Map<String, Object?> child) {
                      return hasDescription(child, description: 'Text') &&
                          wasCreatedByLocalProject(child) &&
                          hasTextPreview(child, preview: 'c');
                    },
                  ),
                  isTrue,
                );
                testWidgetInspectorScopes(rootJson);
              },
            );
          });

          testWidgets('ext.flutter.inspector.getSelectedSummaryWidget', (
            WidgetTester tester,
          ) async {
            const group = 'test-group';

            await pumpWidgetTreeWithABC(tester);
            final Element elementA = findElementABC('a');

            final List<DiagnosticsNode> children = elementA.debugDescribeChildren();
            expect(children.length, equals(1));
            final DiagnosticsNode richTextDiagnostic = children.first;

            service.disposeAllGroups();
            service.resetPubRootDirectories();
            service.setSelection(elementA, 'my-group');
            final jsonA =
                (await service.testExtension(
                      WidgetInspectorServiceExtensions.getSelectedWidget.name,
                      <String, String>{'objectGroup': 'my-group'},
                    ))!
                    as Map<String, Object?>;
            service.setSelection(richTextDiagnostic.value, 'my-group');

            service.resetPubRootDirectories();
            var summarySelection = await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedSummaryWidget.name,
              <String, String>{'objectGroup': group},
            ) as Map<String, Object?>?;
            // No summary selection because we haven't set the pub root directories
            // yet to indicate what directories are in the summary tree.
            expect(summarySelection, isNull);

            final creationLocation = jsonA['creationLocation']! as Map<String, Object?>;
            expect(creationLocation, isNotNull);
            final testFile = creationLocation['file']! as String;
            expect(testFile, endsWith('widget_inspector_test.dart'));
            final List<String> segments = Uri.parse(testFile).pathSegments;
            // Strip a couple subdirectories away to generate a plausible pub root
            // directory.
            final pubRootTest = '/${segments.take(segments.length - 2).join('/')}';
            service.resetPubRootDirectories();
            await service.testExtension(
              WidgetInspectorServiceExtensions.addPubRootDirectories.name,
              <String, String>{'arg0': pubRootTest},
            );

            summarySelection =
                (await service.testExtension(
                      WidgetInspectorServiceExtensions.getSelectedSummaryWidget.name,
                      <String, String>{'objectGroup': group},
                    ))!
                    as Map<String, Object?>;
            expect(summarySelection['valueId'], isNotNull);
            // We got the Text element instead of the selected RichText element
            // because only the RichText element is part of the summary tree.
            expect(service.toObject(summarySelection['valueId']! as String), elementA);

            // Verify that the regular getSelectedWidget method still returns
            // the RichText object not the Text element.
            final regularSelection =
                (await service.testExtension(
                      WidgetInspectorServiceExtensions.getSelectedWidget.name,
                      <String, String>{'objectGroup': 'my-group'},
                    ))!
                    as Map<String, Object?>;
            expect(
              service.toObject(regularSelection['valueId']! as String),
              richTextDiagnostic.value,
            );
          });

          testWidgets('ext.flutter.inspector creationLocation', (WidgetTester tester) async {
            await pumpWidgetTreeWithABC(tester);
            final Element elementA = findElementABC('a');
            final Element elementB = findElementABC('b');

            service.disposeAllGroups();
            service.resetPubRootDirectories();
            service.setSelection(elementA, 'my-group');
            final jsonA =
                (await service.testExtension(
                      WidgetInspectorServiceExtensions.getSelectedWidget.name,
                      <String, String>{'objectGroup': 'my-group'},
                    ))!
                    as Map<String, Object?>;
            final creationLocationA = jsonA['creationLocation']! as Map<String, Object?>;
            expect(creationLocationA, isNotNull);
            final fileA = creationLocationA['file']! as String;
            final lineA = creationLocationA['line']! as int;
            final columnA = creationLocationA['column']! as int;

            service.setSelection(elementB, 'my-group');
            final jsonB =
                (await service.testExtension(
                      WidgetInspectorServiceExtensions.getSelectedWidget.name,
                      <String, String>{'objectGroup': 'my-group'},
                    ))!
                    as Map<String, Object?>;
            final creationLocationB = jsonB['creationLocation']! as Map<String, Object?>;
            expect(creationLocationB, isNotNull);
            final fileB = creationLocationB['file']! as String;
            final lineB = creationLocationB['line']! as int;
            final columnB = creationLocationB['column']! as int;
            expect(fileA, endsWith('widget_inspector_test.dart'));
            expect(fileA, equals(fileB));
            // We don't hardcode the actual lines the widgets are created on as that
            // would make this test fragile.
            expect(lineA + 1, equals(lineB));
            // Column numbers are more stable than line numbers.
            expect(columnA, equals(15));
            expect(columnA, equals(columnB));
          });
        },
        // [intended] Test requires --track-widget-creation flag.
        skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
      );
    });

    group('InspectorSelection', () {
      testWidgets('receives notifications when selection changes', (WidgetTester tester) async {
        await pumpWidgetTreeWithABC(tester);
        final selection = InspectorSelection();
        addTearDown(selection.dispose);
        var count = 0;
        selection.addListener(() {
          count++;
        });
        final RenderParagraph renderObjectA = tester.renderObject<RenderParagraph>(find.text('a'));
        final RenderParagraph renderObjectB = tester.renderObject<RenderParagraph>(find.text('b'));
        final Element elementA = find.text('a').evaluate().first;

        selection.candidates = <RenderObject>[renderObjectA, renderObjectB];
        await tester.pump();
        expect(count, equals(1));

        selection.index = 1;
        await tester.pump();
        expect(count, equals(2));

        selection.clear();
        await tester.pump();
        expect(count, equals(3));

        selection.current = renderObjectA;
        await tester.pump();
        expect(count, equals(4));

        selection.currentElement = elementA;
        expect(count, equals(5));
      });

      testWidgets('clearCandidates preserves current selection', (WidgetTester tester) async {
        await pumpWidgetTreeWithABC(tester);
        final selection = InspectorSelection();
        addTearDown(selection.dispose);
        final RenderParagraph renderObjectA = tester.renderObject<RenderParagraph>(find.text('a'));
        final RenderParagraph renderObjectB = tester.renderObject<RenderParagraph>(find.text('b'));

        selection.candidates = <RenderObject>[renderObjectA, renderObjectB];
        expect(selection.current, renderObjectA);

        selection.clearCandidates();
        expect(selection.candidates, isEmpty);
        expect(selection.current, renderObjectA);
      });
    });

    testWidgets('inspector selection candidates are scoped to the active modal route', (
      WidgetTester tester,
    ) async {
      WidgetInspectorService.instance.selection.clear();

      final GlobalKey behindKey = GlobalKey();
      final GlobalKey sheetTextKey = GlobalKey();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            exitWidgetSelectionButtonBuilder: null,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: Navigator(
              onGenerateRoute: (RouteSettings settings) {
                return PageRouteBuilder<void>(
                  settings: settings,
                  pageBuilder: (BuildContext context, Animation<double> a, Animation<double> b) {
                    return Column(
                      children: <Widget>[
                        Text('behind', key: behindKey, textDirection: TextDirection.ltr),
                        GestureDetector(
                          onTap: () {
                            Navigator.of(context).push<void>(
                              PageRouteBuilder<void>(
                                pageBuilder:
                                    (
                                      BuildContext context,
                                      Animation<double> a,
                                      Animation<double> b,
                                    ) {
                                      return Center(
                                        child: Text(
                                          'in sheet',
                                          key: sheetTextKey,
                                          textDirection: TextDirection.ltr,
                                        ),
                                      );
                                    },
                              ),
                            );
                          },
                          child: const Text('open sheet', textDirection: TextDirection.ltr),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      );

      final RenderObject behindRender = tester.renderObject<RenderObject>(find.byKey(behindKey));

      await tester.tap(find.text('open sheet'), warnIfMissed: false);
      await tester.pumpAndSettle();

      WidgetInspectorService.instance.isSelectMode = true;
      await tester.tap(find.byKey(sheetTextKey), warnIfMissed: false);
      await tester.pump();
      final List<RenderObject> candidates = WidgetInspectorService.instance.selection.candidates;
      expect(candidates, isNot(contains(behindRender)));

      final RenderObject sheetRender = tester.renderObject<RenderObject>(find.byKey(sheetTextKey));
      expect(candidates, contains(sheetRender));
    });

    testWidgets('inspector selection scopes to nested navigator inside overlay route', (
      WidgetTester tester,
    ) async {
      WidgetInspectorService.instance.selection.clear();

      final GlobalKey innerTextKey = GlobalKey();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            exitWidgetSelectionButtonBuilder: null,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: Navigator(
              onGenerateRoute: (RouteSettings settings) {
                return PageRouteBuilder<void>(
                  settings: settings,
                  pageBuilder: (BuildContext context, Animation<double> a, Animation<double> b) {
                    return Column(
                      children: <Widget>[
                        GestureDetector(
                          onTap: () {
                            Navigator.of(context).push<void>(
                              PageRouteBuilder<void>(
                                pageBuilder:
                                    (
                                      BuildContext overlayContext,
                                      Animation<double> a,
                                      Animation<double> b,
                                    ) {
                                      return SizedBox(
                                        width: 300,
                                        height: 300,
                                        child: Navigator(
                                          onGenerateRoute: (RouteSettings settings) {
                                            return PageRouteBuilder<void>(
                                              settings: settings,
                                              pageBuilder:
                                                  (
                                                    BuildContext navContext,
                                                    Animation<double> a,
                                                    Animation<double> b,
                                                  ) {
                                                    return Center(
                                                      child: Text(
                                                        'nested inner',
                                                        key: innerTextKey,
                                                        textDirection: TextDirection.ltr,
                                                      ),
                                                    );
                                                  },
                                            );
                                          },
                                        ),
                                      );
                                    },
                              ),
                            );
                          },
                          child: const Text('open overlay', textDirection: TextDirection.ltr),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      );

      await tester.tap(find.text('open overlay'), warnIfMissed: false);
      await tester.pumpAndSettle();

      WidgetInspectorService.instance.isSelectMode = true;
      await tester.tap(find.byKey(innerTextKey), warnIfMissed: false);
      await tester.pump();

      final RenderObject innerRender = tester.renderObject<RenderObject>(find.byKey(innerTextKey));
      final List<RenderObject> candidates = WidgetInspectorService.instance.selection.candidates;
      expect(candidates, contains(innerRender));
    });

    testWidgets('setSelection clears stale overlay candidates', (WidgetTester tester) async {
      await pumpWidgetTreeWithABC(tester);
      final Element elementA = findElementABC('a');
      final Element elementB = findElementABC('b');
      WidgetInspectorService.instance.selection.candidates = <RenderObject>[
        elementA.renderObject!,
        elementB.renderObject!,
      ];
      expect(WidgetInspectorService.instance.selection.candidates.length, 2);

      WidgetInspectorService.instance.setSelection(elementA);
      expect(WidgetInspectorService.instance.selection.candidates, isEmpty);
      expect(WidgetInspectorService.instance.selection.currentElement, elementA);
    });

    test('ext.flutter.inspector.disposeGroup', () async {
      final a = Object();
      const group1 = 'group-1';
      const group2 = 'group-2';
      const group3 = 'group-3';
      final String? aId = service.toId(a, group1);
      expect(service.toId(a, group2), equals(aId));
      expect(service.toId(a, group3), equals(aId));
      await service.testExtension(
        WidgetInspectorServiceExtensions.disposeGroup.name,
        <String, String>{'objectGroup': group1},
      );
      await service.testExtension(
        WidgetInspectorServiceExtensions.disposeGroup.name,
        <String, String>{'objectGroup': group2},
      );
      expect(service.toObject(aId), equals(a));
      await service.testExtension(
        WidgetInspectorServiceExtensions.disposeGroup.name,
        <String, String>{'objectGroup': group3},
      );
      expect(() => service.toObject(aId), throwsFlutterError);
    });

    test('ext.flutter.inspector.disposeId', () async {
      final a = Object();
      final b = Object();
      const group1 = 'group-1';
      const group2 = 'group-2';
      final String aId = service.toId(a, group1)!;
      final String bId = service.toId(b, group1)!;
      expect(service.toId(a, group2), equals(aId));
      await service.testExtension(WidgetInspectorServiceExtensions.disposeId.name, <String, String>{
        'arg': bId,
        'objectGroup': group1,
      });
      expect(() => service.toObject(bId), throwsFlutterError);
      await service.testExtension(WidgetInspectorServiceExtensions.disposeId.name, <String, String>{
        'arg': aId,
        'objectGroup': group1,
      });
      expect(service.toObject(aId), equals(a));
      await service.testExtension(WidgetInspectorServiceExtensions.disposeId.name, <String, String>{
        'arg': aId,
        'objectGroup': group2,
      });
      expect(() => service.toObject(aId), throwsFlutterError);
    });

    testWidgets('ext.flutter.inspector.setSelection', (WidgetTester tester) async {
      await pumpWidgetTreeWithABC(tester);
      final Element elementA = findElementABC('a');
      final Element elementB = findElementABC('b');

      service.disposeAllGroups();
      service.selection.clear();
      var selectionChangedCount = 0;
      service.selectionChangedCallback = () => selectionChangedCount++;
      service.setSelection('invalid selection');
      expect(selectionChangedCount, equals(0));
      expect(service.selection.currentElement, isNull);
      service.setSelection(elementA);
      expect(selectionChangedCount, equals(1));
      expect(service.selection.currentElement, equals(elementA));
      expect(service.selection.current, equals(elementA.renderObject));

      service.setSelection(elementB.renderObject);
      expect(selectionChangedCount, equals(2));
      expect(service.selection.current, equals(elementB.renderObject));
      expect(
        service.selection.currentElement,
        equals((elementB.renderObject!.debugCreator! as DebugCreator).element),
      );

      service.setSelection('invalid selection');
      expect(selectionChangedCount, equals(2));
      expect(service.selection.current, equals(elementB.renderObject));

      await service.testExtension(
        WidgetInspectorServiceExtensions.setSelectionById.name,
        <String, String>{'arg': service.toId(elementA, 'my-group')!, 'objectGroup': 'my-group'},
      );
      expect(selectionChangedCount, equals(3));
      expect(service.selection.currentElement, equals(elementA));
      expect(service.selection.current, equals(elementA.renderObject));

      service.setSelectionById(service.toId(elementA, 'my-group'));
      expect(selectionChangedCount, equals(3));
      expect(service.selection.currentElement, equals(elementA));
    });

    testWidgets('ext.flutter.inspector.getParentChain', (WidgetTester tester) async {
      const group = 'test-group';

      await pumpWidgetTreeWithABC(tester);
      final Element elementB = findElementABC('b');

      final String bId = service.toId(elementB, group)!;
      final Object? jsonList = await service.testExtension(
        WidgetInspectorServiceExtensions.getParentChain.name,
        <String, String>{'arg': bId, 'objectGroup': group},
      );
      expect(jsonList, isList);
      final chainElements = jsonList! as List<Object?>;
      final List<Element> expectedChain = elementB.debugGetDiagnosticChain().reversed.toList();
      // Sanity check that the chain goes back to the root.
      expect(expectedChain.first, tester.binding.rootElement);

      expect(chainElements.length, equals(expectedChain.length));
      for (var i = 0; i < expectedChain.length; i += 1) {
        expect(chainElements[i], isMap);
        final chainNode = chainElements[i]! as Map<String, Object?>;
        final Element element = expectedChain[i];
        expect(chainNode['node'], isMap);
        final jsonNode = chainNode['node']! as Map<String, Object?>;
        expect(service.toObject(jsonNode['valueId']! as String), equals(element));

        expect(chainNode['children'], isList);
        final jsonChildren = chainNode['children']! as List<Object?>;
        final childrenElements = <Element>[];
        element.visitChildren(childrenElements.add);
        expect(jsonChildren.length, equals(childrenElements.length));
        if (i + 1 == expectedChain.length) {
          expect(chainNode['childIndex'], isNull);
        } else {
          expect(chainNode['childIndex'], equals(childrenElements.indexOf(expectedChain[i + 1])));
        }
        for (var j = 0; j < childrenElements.length; j += 1) {
          expect(jsonChildren[j], isMap);
          final childJson = jsonChildren[j]! as Map<String, Object?>;
          expect(service.toObject(childJson['valueId']! as String), equals(childrenElements[j]));
        }
      }
    });

    test('ext.flutter.inspector.getProperties', () async {
      const Diagnosticable diagnosticable = Text('a', textDirection: TextDirection.ltr);
      const group = 'group';
      final String id = service.toId(diagnosticable, group)!;
      final propertiesJson =
          (await service.testExtension(
                WidgetInspectorServiceExtensions.getProperties.name,
                <String, String>{'arg': id, 'objectGroup': group},
              ))!
              as List<Object?>;
      final List<DiagnosticsNode> properties = diagnosticable.toDiagnosticsNode().getProperties();
      expect(properties, isNotEmpty);
      expect(propertiesJson.length, equals(properties.length));
      for (var i = 0; i < propertiesJson.length; ++i) {
        final propertyJson = propertiesJson[i]! as Map<String, Object?>;
        expect(service.toObject(propertyJson['valueId'] as String?), equals(properties[i].value));
      }
    });

    testWidgets('ext.flutter.inspector.getChildren', (WidgetTester tester) async {
      const group = 'test-group';
      await pumpWidgetTreeWithABC(tester);
      final DiagnosticsNode diagnostic = find.byType(Stack).evaluate().first.toDiagnosticsNode();
      final String id = service.toId(diagnostic, group)!;
      final propertiesJson =
          (await service.testExtension(
                WidgetInspectorServiceExtensions.getChildren.name,
                <String, String>{'arg': id, 'objectGroup': group},
              ))!
              as List<Object?>;
      final List<DiagnosticsNode> children = diagnostic.getChildren();
      expect(children.length, equals(4));
      expect(propertiesJson.length, equals(children.length));
      for (var i = 0; i < propertiesJson.length; ++i) {
        final propertyJson = propertiesJson[i]! as Map<String, Object?>;
        expect(
          service.toObject(propertyJson['valueId']! as String),
          equals(getFirstVisibleNode(children[i])?.value),
        );
      }
    });

    testWidgets('ext.flutter.inspector.getChildrenDetailsSubtree', (WidgetTester tester) async {
      const group = 'test-group';
      await pumpWidgetTreeWithABC(tester);
      final Diagnosticable diagnosticable = find.byType(Stack).evaluate().first;
      final String id = service.toId(diagnosticable, group)!;
      final childrenJson =
          (await service.testExtension(
                WidgetInspectorServiceExtensions.getChildrenDetailsSubtree.name,
                <String, String>{'arg': id, 'objectGroup': group},
              ))!
              as List<Object?>;
      final List<DiagnosticsNode> children = diagnosticable.toDiagnosticsNode().getChildren();
      expect(children.length, equals(4));
      expect(childrenJson.length, equals(children.length));
      for (var i = 0; i < childrenJson.length; ++i) {
        final childJson = childrenJson[i]! as Map<String, Object?>;
        expect(
          service.toObject(childJson['valueId']! as String),
          equals(getFirstVisibleNode(children[i])?.value),
        );
        final propertiesJson = childJson['properties']! as List<Object?>;
        final element = service.toObject(childJson['valueId']! as String)! as Element;
        final List<DiagnosticsNode> expectedProperties = element
            .toDiagnosticsNode()
            .getProperties();
        final Iterable<Object?> propertyValues = expectedProperties.map(
          (DiagnosticsNode e) => e.value.toString(),
        );
        for (final Map<String, Object?> propertyJson
            in propertiesJson.cast<Map<String, Object?>>()) {
          final id = propertyJson['valueId']! as String;
          final property = service.toObject(id)!.toString();
          expect(propertyValues, contains(property));
        }
      }
    });

    testWidgets('WidgetInspectorService getDetailsSubtree', (WidgetTester tester) async {
      const group = 'test-group';

      await pumpWidgetTreeWithABC(tester);
      final Diagnosticable diagnosticable = find.byType(Stack).evaluate().first;
      final String id = service.toId(diagnosticable, group)!;
      final subtreeJson =
          (await service.testExtension(
                WidgetInspectorServiceExtensions.getDetailsSubtree.name,
                <String, String>{'arg': id, 'objectGroup': group},
              ))!
              as Map<String, Object?>;
      expect(subtreeJson['valueId'], equals(id));
      final childrenJson = subtreeJson['children']! as List<Object?>;
      final List<DiagnosticsNode> children = diagnosticable.toDiagnosticsNode().getChildren();
      expect(children.length, equals(4));
      expect(childrenJson.length, equals(children.length));
      for (var i = 0; i < childrenJson.length; ++i) {
        final childJson = childrenJson[i]! as Map<String, Object?>;
        expect(
          service.toObject(childJson['valueId']! as String),
          equals(getFirstVisibleNode(children[i])?.value),
        );
        final propertiesJson = childJson['properties']! as List<Object?>;
        for (final Map<String, Object?> propertyJson
            in propertiesJson.cast<Map<String, Object?>>()) {
          expect(propertyJson, isNot(contains('children')));
        }
        final element = service.toObject(childJson['valueId']! as String)! as Element;
        final List<DiagnosticsNode> expectedProperties = element
            .toDiagnosticsNode()
            .getProperties();
        final Iterable<Object?> propertyValues = expectedProperties.map(
          (DiagnosticsNode e) => e.value.toString(),
        );
        for (final Map<String, Object?> propertyJson
            in propertiesJson.cast<Map<String, Object?>>()) {
          final id = propertyJson['valueId']! as String;
          final property = service.toObject(id)!.toString();
          expect(propertyValues, contains(property));
        }
      }

      final deepSubtreeJson =
          (await service.testExtension(
                WidgetInspectorServiceExtensions.getDetailsSubtree.name,
                <String, String>{'arg': id, 'objectGroup': group, 'subtreeDepth': '3'},
              ))!
              as Map<String, Object?>;
      final deepChildrenJson = deepSubtreeJson['children']! as List<Object?>;
      for (final Map<String, Object?> childJson in deepChildrenJson.cast<Map<String, Object?>>()) {
        final propertiesJson = childJson['properties']! as List<Object?>;
        for (final Map<String, Object?> propertyJson
            in propertiesJson.cast<Map<String, Object?>>()) {
          expect(propertyJson, contains('children'));
        }
      }
    });

    testWidgets('cyclic diagnostics regression test', (WidgetTester tester) async {
      const group = 'test-group';
      final a = CyclicDiagnostic('a');
      final b = CyclicDiagnostic('b');
      a.related = b;
      a.children.add(b.toDiagnosticsNode());
      b.related = a;

      final String id = service.toId(a, group)!;
      final subtreeJson =
          (await service.testExtension(
                WidgetInspectorServiceExtensions.getDetailsSubtree.name,
                <String, String>{'arg': id, 'objectGroup': group},
              ))!
              as Map<String, Object?>;
      expect(subtreeJson['valueId'], equals(id));
      expect(subtreeJson, contains('children'));
      final propertiesJson = subtreeJson['properties']! as List<Object?>;
      expect(propertiesJson.length, equals(1));
      final relatedProperty = propertiesJson.first! as Map<String, Object?>;
      expect(relatedProperty['name'], equals('related'));
      expect(relatedProperty['description'], equals('CyclicDiagnostic-b'));
      expect(relatedProperty, contains('isDiagnosticableValue'));
      expect(relatedProperty, isNot(contains('children')));
      expect(relatedProperty, contains('properties'));
      final relatedWidgetProperties = relatedProperty['properties']! as List<Object?>;
      expect(relatedWidgetProperties.length, equals(1));
      final nestedRelatedProperty = relatedWidgetProperties.first! as Map<String, Object?>;
      expect(nestedRelatedProperty['name'], equals('related'));
      // Make sure we do not include properties or children for diagnostic a
      // which we already included as the root node as that would indicate a
      // cycle.
      expect(nestedRelatedProperty['description'], equals('CyclicDiagnostic-a'));
      expect(nestedRelatedProperty, contains('isDiagnosticableValue'));
      expect(nestedRelatedProperty, isNot(contains('properties')));
      expect(nestedRelatedProperty, isNot(contains('children')));
    });

    group(
      'ext.flutter.inspector.addPubRootDirectories group',
      () {
        late final String pubRootTest;

        setUpAll(() async {
          pubRootTest = generateTestPubRootDirectory(service);
        });

        setUp(() {
          service.resetPubRootDirectories();
        });

        testWidgets('has createdByLocalProject when the widget is in the pubRootDirectory', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': pubRootTest},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
        });

        testWidgets(
          'does not have createdByLocalProject if the prefix of the pubRootDirectory is different',
          (WidgetTester tester) async {
            await pumpWidgetTreeWithABC(tester);
            final Element elementA = findElementABC('a');
            service.setSelection(elementA, 'my-group');

            await service.testExtension(
              WidgetInspectorServiceExtensions.addPubRootDirectories.name,
              <String, String>{'arg0': '/invalid/$pubRootTest'},
            );
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group'},
              ),
              isNot(contains('createdByLocalProject')),
            );
          },
        );

        testWidgets('has createdByLocalProject if the pubRootDirectory is prefixed with file://', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': 'file://$pubRootTest'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
        });

        testWidgets(
          'does not have createdByLocalProject if the pubRootDirectory has a different suffix',
          (WidgetTester tester) async {
            await pumpWidgetTreeWithABC(tester);
            final Element elementA = findElementABC('a');
            service.setSelection(elementA, 'my-group');

            await service.testExtension(
              WidgetInspectorServiceExtensions.addPubRootDirectories.name,
              <String, String>{'arg0': '$pubRootTest/different'},
            );
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group'},
              ),
              isNot(contains('createdByLocalProject')),
            );
          },
        );

        testWidgets('has createdByLocalProject if at least one of the pubRootDirectories matches', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': '/unrelated/$pubRootTest', 'arg1': 'file://$pubRootTest'},
          );

          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
        });

        testWidgets(
          'widget is part of core framework and is the child of a widget in the package pubRootDirectories',
          (WidgetTester tester) async {
            await pumpWidgetTreeWithABC(tester);
            final Element elementA = findElementABC('a');

            // The RichText child of the Text widget is created by the core framework
            // not the current package.
            final Element richText = find
                .descendant(of: find.text('a'), matching: find.byType(RichText))
                .evaluate()
                .first;
            service.setSelection(richText, 'my-group');
            service.setPubRootDirectories(<String>[pubRootTest]);
            final jsonObject =
                json.decode(service.getSelectedWidget(null, 'my-group')) as Map<String, Object?>;
            expect(jsonObject, isNot(contains('createdByLocalProject')));
            final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
            expect(creationLocation, isNotNull);
            // This RichText widget is created by the build method of the Text widget
            // thus the creation location is in text.dart not basic.dart
            final List<String> pathSegmentsFramework = Uri.parse(
              creationLocation['file']! as String,
            ).pathSegments;
            expect(pathSegmentsFramework.join('/'), endsWith('/flutter/lib/src/widgets/text.dart'));

            // Strip off /src/widgets/text.dart.
            final pubRootFramework =
                '/${pathSegmentsFramework.take(pathSegmentsFramework.length - 3).join('/')}';
            service.resetPubRootDirectories();
            await service.testExtension(
              WidgetInspectorServiceExtensions.addPubRootDirectories.name,
              <String, String>{'arg0': pubRootFramework},
            );
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group'},
              ),
              contains('createdByLocalProject'),
            );
            service.setSelection(elementA, 'my-group');
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group'},
              ),
              isNot(contains('createdByLocalProject')),
            );

            service.resetPubRootDirectories();
            await service.testExtension(
              WidgetInspectorServiceExtensions.addPubRootDirectories.name,
              <String, String>{'arg0': pubRootFramework, 'arg1': pubRootTest},
            );
            service.setSelection(elementA, 'my-group');
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group'},
              ),
              contains('createdByLocalProject'),
            );
            service.setSelection(richText, 'my-group');
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group'},
              ),
              contains('createdByLocalProject'),
            );
          },
        );
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    group(
      'ext.flutter.inspector.setPubRootDirectories extra args regression test',
      () {
        // Ensure that passing the isolate id as an argument won't break
        // setPubRootDirectories command.

        late final String pubRootTest;

        setUpAll(() {
          pubRootTest = generateTestPubRootDirectory(service);
        });

        setUp(() {
          service.resetPubRootDirectories();
        });

        testWidgets('has createdByLocalProject when the widget is in the pubRootDirectory', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': pubRootTest, 'isolateId': '34'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
        });

        testWidgets(
          'does not have createdByLocalProject if the prefix of the pubRootDirectory is different',
          (WidgetTester tester) async {
            await pumpWidgetTreeWithABC(tester);
            final Element elementA = findElementABC('a');
            service.setSelection(elementA, 'my-group');

            await service.testExtension(
              WidgetInspectorServiceExtensions.addPubRootDirectories.name,
              <String, String>{'arg0': '/invalid/$pubRootTest', 'isolateId': '34'},
            );
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group'},
              ),
              isNot(contains('createdByLocalProject')),
            );
          },
        );

        testWidgets('has createdByLocalProject if the pubRootDirectory is prefixed with file://', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': 'file://$pubRootTest', 'isolateId': '34'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
        });

        testWidgets(
          'does not have createdByLocalProject if the pubRootDirectory has a different suffix',
          (WidgetTester tester) async {
            await pumpWidgetTreeWithABC(tester);
            final Element elementA = findElementABC('a');
            service.setSelection(elementA, 'my-group');

            await service.testExtension(
              WidgetInspectorServiceExtensions.addPubRootDirectories.name,
              <String, String>{'arg0': '$pubRootTest/different', 'isolateId': '34'},
            );
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group'},
              ),
              isNot(contains('createdByLocalProject')),
            );
          },
        );

        testWidgets('has createdByLocalProject if at least one of the pubRootDirectories matches', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{
              'arg0': '/unrelated/$pubRootTest',
              'isolateId': '34',
              'arg1': 'file://$pubRootTest',
            },
          );

          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
        });
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    Map<Object, Object?> removeLastEvent(List<Map<Object, Object?>> events) {
      final Map<Object, Object?> event = events.removeLast();
      // Verify that the event is json encodable.
      json.encode(event);
      return event;
    }

    group(
      'ext.flutter.inspector createdByLocalProject',
      () {
        late final String pubRootTest;

        setUpAll(() {
          pubRootTest = generateTestPubRootDirectory(service);
        });

        setUp(() {
          service.resetPubRootDirectories();
        });

        testWidgets('reacts to add and removing pubRootDirectories', (WidgetTester tester) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{
              'arg0': pubRootTest,
              'arg1': 'file://$pubRootTest',
              'arg2': '/unrelated/$pubRootTest',
            },
          );
          service.setSelection(elementA, 'my-group');
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );

          await service.testExtension(
            WidgetInspectorServiceExtensions.removePubRootDirectories.name,
            <String, String>{'arg0': pubRootTest},
          );
          service.setSelection(elementA, 'my-group');
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            isNot(contains('createdByLocalProject')),
          );
        });

        testWidgets('does not match when the package directory does not match', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': '$pubRootTest/different', 'arg1': '/unrelated/$pubRootTest'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            isNot(contains('createdByLocalProject')),
          );
        });

        testWidgets(
          'has createdByLocalProject when the pubRootDirectory is prefixed with file://',
          (WidgetTester tester) async {
            await pumpWidgetTreeWithABC(tester);
            final Element elementA = findElementABC('a');
            service.setSelection(elementA, 'my-group');

            await service.testExtension(
              WidgetInspectorServiceExtensions.addPubRootDirectories.name,
              <String, String>{'arg0': 'file://$pubRootTest'},
            );
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group'},
              ),
              contains('createdByLocalProject'),
            );
          },
        );

        testWidgets('can handle consecutive calls to add', (WidgetTester tester) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': pubRootTest},
          );
          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': '/invalid/$pubRootTest'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
        });
        testWidgets('can handle removing an unrelated pubRootDirectory', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': pubRootTest, 'arg1': '/invalid/$pubRootTest'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );

          await service.testExtension(
            WidgetInspectorServiceExtensions.removePubRootDirectories.name,
            <String, String>{'arg0': '/invalid/$pubRootTest'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
        });

        testWidgets('can handle parent widget being part of a separate package', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          final Element richText = find
              .descendant(of: find.text('a'), matching: find.byType(RichText))
              .evaluate()
              .first;
          service.setSelection(richText, 'my-group');
          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': pubRootTest},
          );

          final jsonObject =
              (await service.testExtension(
                    WidgetInspectorServiceExtensions.getSelectedWidget.name,
                    <String, String>{'objectGroup': 'my-group'},
                  ))!
                  as Map<String, Object?>;
          expect(jsonObject, isNot(contains('createdByLocalProject')));
          final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
          expect(creationLocation, isNotNull);
          // This RichText widget is created by the build method of the Text widget
          // thus the creation location is in text.dart not basic.dart
          final List<String> pathSegmentsFramework = Uri.parse(creationLocation['file']! as String)
              .pathSegments;
          expect(pathSegmentsFramework.join('/'), endsWith('/flutter/lib/src/widgets/text.dart'));

          // Strip off /src/widgets/text.dart.
          final pubRootFramework =
              '/${pathSegmentsFramework.take(pathSegmentsFramework.length - 3).join('/')}';
          service.resetPubRootDirectories();
          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': pubRootFramework},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
          service.setSelection(elementA, 'my-group');
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            isNot(contains('createdByLocalProject')),
          );

          service.resetPubRootDirectories();
          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': pubRootFramework, 'arg1': pubRootTest},
          );
          service.setSelection(elementA, 'my-group');
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
          service.setSelection(richText, 'my-group');
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group'},
            ),
            contains('createdByLocalProject'),
          );
        });
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    group(
      'ext.flutter.inspector createdByLocalProject extra args regression test',
      () {
        late final String pubRootTest;

        setUpAll(() {
          pubRootTest = generateTestPubRootDirectory(service);
        });

        setUp(() {
          service.resetPubRootDirectories();
        });

        testWidgets('reacts to add and removing pubRootDirectories', (WidgetTester tester) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{
              'arg0': pubRootTest,
              'arg1': 'file://$pubRootTest',
              'arg2': '/unrelated/$pubRootTest',
              'isolateId': '34',
            },
          );
          service.setSelection(elementA, 'my-group');
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group', 'isolateId': '34'},
            ),
            contains('createdByLocalProject'),
          );

          await service.testExtension(
            WidgetInspectorServiceExtensions.removePubRootDirectories.name,
            <String, String>{'arg0': pubRootTest, 'isolateId': '34'},
          );
          service.setSelection(elementA, 'my-group');
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group', 'isolateId': '34'},
            ),
            isNot(contains('createdByLocalProject')),
          );
        });

        testWidgets('does not match when the package directory does not match', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': '$pubRootTest/different', 'arg1': '/unrelated/$pubRootTest'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group', 'isolateId': '34'},
            ),
            isNot(contains('createdByLocalProject')),
          );
        });

        testWidgets(
          'has createdByLocalProject when the pubRootDirectory is prefixed with file://',
          (WidgetTester tester) async {
            await pumpWidgetTreeWithABC(tester);
            final Element elementA = findElementABC('a');
            service.setSelection(elementA, 'my-group');

            await service.testExtension(
              WidgetInspectorServiceExtensions.addPubRootDirectories.name,
              <String, String>{'arg0': 'file://$pubRootTest', 'isolateId': '34'},
            );
            expect(
              await service.testExtension(
                WidgetInspectorServiceExtensions.getSelectedWidget.name,
                <String, String>{'objectGroup': 'my-group', 'isolateId': '34'},
              ),
              contains('createdByLocalProject'),
            );
          },
        );

        testWidgets('can handle consecutive calls to add', (WidgetTester tester) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': pubRootTest, 'isolateId': '34'},
          );
          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{'arg0': '/invalid/$pubRootTest', 'isolateId': '34'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group', 'isolateId': '34'},
            ),
            contains('createdByLocalProject'),
          );
        });
        testWidgets('can handle removing an unrelated pubRootDirectory', (
          WidgetTester tester,
        ) async {
          await pumpWidgetTreeWithABC(tester);
          final Element elementA = findElementABC('a');
          service.setSelection(elementA, 'my-group');

          await service.testExtension(
            WidgetInspectorServiceExtensions.addPubRootDirectories.name,
            <String, String>{
              'arg0': pubRootTest,
              'arg1': '/invalid/$pubRootTest',
              'isolateId': '34',
            },
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group', 'isolateId': '34'},
            ),
            contains('createdByLocalProject'),
          );

          await service.testExtension(
            WidgetInspectorServiceExtensions.removePubRootDirectories.name,
            <String, String>{'arg0': '/invalid/$pubRootTest', 'isolateId': '34'},
          );
          expect(
            await service.testExtension(
              WidgetInspectorServiceExtensions.getSelectedWidget.name,
              <String, String>{'objectGroup': 'my-group', 'isolateId': '34'},
            ),
            contains('createdByLocalProject'),
          );
        });
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets(
      'ext.flutter.inspector.trackRebuildDirtyWidgets with tear-offs',
      (WidgetTester tester) async {
        final Widget widget = Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            exitWidgetSelectionButtonBuilder: null,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: _applyConstructor(_TrivialWidget.new),
          ),
        );

        expect(
          await service.testBoolExtension(
            WidgetInspectorServiceExtensions.trackRebuildDirtyWidgets.name,
            <String, String>{'enabled': 'true'},
          ),
          equals('true'),
        );

        await tester.pumpWidget(widget);
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets(
      'ext.flutter.inspector.widgetLocationIdMap',
      (WidgetTester tester) async {
        service.rebuildCount = 0;

        await tester.pumpWidget(const ClockDemo());

        final Element clockDemoElement = find.byType(ClockDemo).evaluate().first;

        service.setSelection(clockDemoElement, 'my-group');
        final jsonObject =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getSelectedWidget.name,
                  <String, String>{'objectGroup': 'my-group'},
                ))!
                as Map<String, Object?>;
        final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
        final file = creationLocation['file']! as String;
        expect(file, endsWith('widget_inspector_test.dart'));

        final locationMapJson =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.widgetLocationIdMap.name,
                  <String, String>{},
                ))!
                as Map<String, Object?>;

        final widgetTestLocations = locationMapJson[file]! as Map<String, Object?>;
        expect(widgetTestLocations, isNotNull);

        final ids = widgetTestLocations['ids']! as List<dynamic>;
        expect(ids.length, greaterThan(0));
        final lines = widgetTestLocations['lines']! as List<dynamic>;
        expect(lines.length, equals(ids.length));
        final columns = widgetTestLocations['columns']! as List<dynamic>;
        expect(columns.length, equals(ids.length));
        final names = widgetTestLocations['names']! as List<dynamic>;
        expect(names.length, equals(ids.length));
        expect(names, contains('ClockDemo'));
        expect(names, contains('Directionality'));
        expect(names, contains('ClockText'));
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets(
      'ext.flutter.inspector.trackRebuildDirtyWidgets',
      (WidgetTester tester) async {
        service.rebuildCount = 0;

        await tester.pumpWidget(const ClockDemo());

        final Element clockDemoElement = find.byType(ClockDemo).evaluate().first;

        service.setSelection(clockDemoElement, 'my-group');
        final jsonObject =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getSelectedWidget.name,
                  <String, String>{'objectGroup': 'my-group'},
                ))!
                as Map<String, Object?>;
        final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
        expect(creationLocation, isNotNull);
        final file = creationLocation['file']! as String;
        expect(file, endsWith('widget_inspector_test.dart'));
        final List<String> segments = Uri.parse(file).pathSegments;
        // Strip a couple subdirectories away to generate a plausible pub root
        // directory.
        final pubRootTest = '/${segments.take(segments.length - 2).join('/')}';
        service.resetPubRootDirectories();
        await service.testExtension(
          WidgetInspectorServiceExtensions.addPubRootDirectories.name,
          <String, String>{'arg0': pubRootTest},
        );

        final List<Map<Object, Object?>> rebuildEvents = service.dispatchedEvents(
          'Flutter.RebuiltWidgets',
        );
        expect(rebuildEvents, isEmpty);

        expect(service.rebuildCount, equals(0));
        expect(
          await service.testBoolExtension(
            WidgetInspectorServiceExtensions.trackRebuildDirtyWidgets.name,
            <String, String>{'enabled': 'true'},
          ),
          equals('true'),
        );
        expect(service.rebuildCount, equals(1));
        await tester.pump();

        expect(rebuildEvents.length, equals(1));
        Map<Object, Object?> event = removeLastEvent(rebuildEvents);
        expect(event['startTime'], isA<int>());
        var data = event['events']! as List<int>;
        expect(data.length, equals(14));
        final int numDataEntries = data.length ~/ 2;
        var newLocations = event['newLocations']! as Map<String, List<int>>;
        expect(newLocations, isNotNull);
        expect(newLocations.length, equals(1));
        expect(newLocations.keys.first, equals(file));
        var fileLocationsMap = event['locations']! as Map<String, Map<String, List<Object?>>>;
        expect(fileLocationsMap, isNotNull);
        expect(fileLocationsMap.length, equals(1));
        expect(fileLocationsMap.keys.first, equals(file));
        final List<int> locationsForFile = newLocations[file]!;
        expect(locationsForFile.length, equals(21));
        final int numLocationEntries = locationsForFile.length ~/ 3;
        expect(numLocationEntries, equals(numDataEntries));
        final Map<String, List<Object?>> locations = fileLocationsMap[file]!;
        expect(locations.length, equals(4));
        expect(locations['ids']!.length, equals(7));

        final knownLocations = <int, _CreationLocation>{};
        _addToKnownLocationsMap(knownLocations: knownLocations, newLocations: fileLocationsMap);
        var totalCount = 0;
        var maxCount = 0;
        for (var i = 0; i < data.length; i += 2) {
          final int id = data[i];
          final int count = data[i + 1];
          totalCount += count;
          maxCount = max(maxCount, count);
          expect(knownLocations, contains(id));
        }
        expect(totalCount, equals(27));
        // The creation locations that were rebuilt the most were rebuilt 6 times
        // as there are 6 instances of the ClockText widget.
        expect(maxCount, equals(6));

        final List<Element> clocks = find.byType(ClockText).evaluate().toList();
        expect(clocks.length, equals(6));
        // Update a single clock.
        var clockElement = clocks.first as StatefulElement;
        var state = clockElement.state as _ClockTextState;
        state.updateTime(); // Triggers a rebuild.
        await tester.pump();
        expect(rebuildEvents.length, equals(1));
        event = removeLastEvent(rebuildEvents);
        expect(event['startTime'], isA<int>());
        data = event['events']! as List<int>;
        // No new locations were rebuilt.
        expect(event, isNot(contains('newLocations')));
        expect(event, isNot(contains('locations')));

        // There were two rebuilds: one for the ClockText element itself and one
        // for its child.
        expect(data.length, equals(4));
        int id = data[0];
        int count = data[1];
        _CreationLocation location = knownLocations[id]!;
        expect(location.file, equals(file));
        // ClockText widget.
        expect(location.line, equals(57));
        expect(location.column, equals(9));
        expect(location.name, equals('ClockText'));
        expect(count, equals(1));

        id = data[2];
        count = data[3];
        location = knownLocations[id]!;
        expect(location.file, equals(file));
        // Text widget in _ClockTextState build method.
        expect(location.line, equals(92));
        expect(location.column, equals(12));
        expect(location.name, equals('Text'));
        expect(count, equals(1));

        // Update 3 of the clocks;
        for (var i = 0; i < 3; i++) {
          clockElement = clocks[i] as StatefulElement;
          state = clockElement.state as _ClockTextState;
          state.updateTime(); // Triggers a rebuild.
        }

        await tester.pump();
        expect(rebuildEvents.length, equals(1));
        event = removeLastEvent(rebuildEvents);
        expect(event['startTime'], isA<int>());
        data = event['events']! as List<int>;
        // No new locations were rebuilt.
        expect(event, isNot(contains('newLocations')));
        expect(event, isNot(contains('locations')));

        expect(data.length, equals(4));
        id = data[0];
        count = data[1];
        location = knownLocations[id]!;
        expect(location.file, equals(file));
        // ClockText widget.
        expect(location.line, equals(57));
        expect(location.column, equals(9));
        expect(location.name, equals('ClockText'));
        expect(count, equals(3)); // 3 clock widget instances rebuilt.

        id = data[2];
        count = data[3];
        location = knownLocations[id]!;
        expect(location.file, equals(file));
        // Text widget in _ClockTextState build method.
        expect(location.line, equals(92));
        expect(location.column, equals(12));
        expect(location.name, equals('Text'));
        expect(count, equals(3)); // 3 clock widget instances rebuilt.

        // Update one clock 3 times.
        clockElement = clocks.first as StatefulElement;
        state = clockElement.state as _ClockTextState;
        state.updateTime(); // Triggers a rebuild.
        state.updateTime(); // Triggers a rebuild.
        state.updateTime(); // Triggers a rebuild.

        await tester.pump();
        expect(rebuildEvents.length, equals(1));
        event = removeLastEvent(rebuildEvents);
        expect(event['startTime'], isA<int>());
        data = event['events']! as List<int>;
        // No new locations were rebuilt.
        expect(event, isNot(contains('newLocations')));
        expect(event, isNot(contains('locations')));

        expect(data.length, equals(4));
        id = data[0];
        count = data[1];
        // Even though a rebuild was triggered 3 times, only one rebuild actually
        // occurred.
        expect(count, equals(1));

        // Trigger a widget creation location that wasn't previously triggered.
        state.stopClock();
        await tester.pump();
        expect(rebuildEvents.length, equals(1));
        event = removeLastEvent(rebuildEvents);
        expect(event['startTime'], isA<int>());
        expect(event['frameNumber'], isA<int>());
        data = event['events']! as List<int>;
        newLocations = event['newLocations']! as Map<String, List<int>>;
        fileLocationsMap = event['locations']! as Map<String, Map<String, List<Object?>>>;

        expect(data.length, equals(4));
        // The second pair in data is the previously unseen rebuild location.
        id = data[2];
        count = data[3];
        expect(count, equals(1));
        // Verify the rebuild location is new.
        expect(knownLocations, isNot(contains(id)));
        _addToKnownLocationsMap(knownLocations: knownLocations, newLocations: fileLocationsMap);
        // Verify the rebuild location was included in the newLocations data.
        expect(knownLocations, contains(id));

        // Turn off rebuild counts.
        expect(
          await service.testBoolExtension(
            WidgetInspectorServiceExtensions.trackRebuildDirtyWidgets.name,
            <String, String>{'enabled': 'false'},
          ),
          equals('false'),
        );

        state.updateTime(); // Triggers a rebuild.
        await tester.pump();
        // Verify that rebuild events are not fired once the extension is disabled.
        expect(rebuildEvents, isEmpty);
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets(
      'ext.flutter.inspector.trackRepaintWidgets',
      (WidgetTester tester) async {
        service.rebuildCount = 0;

        await tester.pumpWidget(const ClockDemo());

        final Element clockDemoElement = find.byType(ClockDemo).evaluate().first;

        service.setSelection(clockDemoElement, 'my-group');
        final jsonObject =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getSelectedWidget.name,
                  <String, String>{'objectGroup': 'my-group'},
                ))!
                as Map<String, Object?>;
        final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
        expect(creationLocation, isNotNull);
        final file = creationLocation['file']! as String;
        expect(file, endsWith('widget_inspector_test.dart'));
        final List<String> segments = Uri.parse(file).pathSegments;
        // Strip a couple subdirectories away to generate a plausible pub root
        // directory.
        final pubRootTest = '/${segments.take(segments.length - 2).join('/')}';
        service.resetPubRootDirectories();
        await service.testExtension(
          WidgetInspectorServiceExtensions.addPubRootDirectories.name,
          <String, String>{'arg0': pubRootTest},
        );

        final List<Map<Object, Object?>> repaintEvents = service.dispatchedEvents(
          'Flutter.RepaintWidgets',
        );
        expect(repaintEvents, isEmpty);

        expect(service.rebuildCount, equals(0));
        expect(
          await service.testBoolExtension(
            WidgetInspectorServiceExtensions.trackRepaintWidgets.name,
            <String, String>{'enabled': 'true'},
          ),
          equals('true'),
        );
        // Unlike trackRebuildDirtyWidgets, trackRepaintWidgets doesn't force a full
        // rebuild.
        expect(service.rebuildCount, equals(0));

        await tester.pump();

        expect(repaintEvents.length, equals(1));
        Map<Object, Object?> event = removeLastEvent(repaintEvents);
        expect(event['startTime'], isA<int>());
        var data = event['events']! as List<int>;
        expect(data.length, equals(18));
        final int numDataEntries = data.length ~/ 2;
        final newLocations = event['newLocations']! as Map<String, List<int>>;
        expect(newLocations, isNotNull);
        expect(newLocations.length, equals(1));
        expect(newLocations.keys.first, equals(file));
        final fileLocationsMap = event['locations']! as Map<String, Map<String, List<Object?>>>;
        expect(fileLocationsMap, isNotNull);
        expect(fileLocationsMap.length, equals(1));
        expect(fileLocationsMap.keys.first, equals(file));
        final List<int> locationsForFile = newLocations[file]!;
        expect(locationsForFile.length, equals(27));
        final int numLocationEntries = locationsForFile.length ~/ 3;
        expect(numLocationEntries, equals(numDataEntries));
        final Map<String, List<Object?>> locations = fileLocationsMap[file]!;
        expect(locations.length, equals(4));
        expect(locations['ids']!.length, equals(9));

        final knownLocations = <int, _CreationLocation>{};
        _addToKnownLocationsMap(knownLocations: knownLocations, newLocations: fileLocationsMap);
        var totalCount = 0;
        var maxCount = 0;
        for (var i = 0; i < data.length; i += 2) {
          final int id = data[i];
          final int count = data[i + 1];
          totalCount += count;
          maxCount = max(maxCount, count);
          expect(knownLocations, contains(id));
        }
        expect(totalCount, equals(34));
        // The creation locations that were rebuilt the most were rebuilt 6 times
        // as there are 6 instances of the ClockText widget.
        expect(maxCount, equals(6));

        final List<Element> clocks = find.byType(ClockText).evaluate().toList();
        expect(clocks.length, equals(6));
        // Update a single clock.
        final clockElement = clocks.first as StatefulElement;
        final state = clockElement.state as _ClockTextState;
        state.updateTime(); // Triggers a rebuild.
        await tester.pump();
        expect(repaintEvents.length, equals(1));
        event = removeLastEvent(repaintEvents);
        expect(event['startTime'], isA<int>());
        expect(event['frameNumber'], isA<int>());
        data = event['events']! as List<int>;
        // No new locations were rebuilt.
        expect(event, isNot(contains('newLocations')));
        expect(event, isNot(contains('locations')));

        // Triggering a rebuild of one widget in this app causes the whole app
        // to repaint.
        expect(data.length, equals(18));

        // TODO(jacobr): add an additional repaint test that uses multiple repaint
        // boundaries to test more complex repaint conditions.

        // Turn off rebuild counts.
        expect(
          await service.testBoolExtension(
            WidgetInspectorServiceExtensions.trackRepaintWidgets.name,
            <String, String>{'enabled': 'false'},
          ),
          equals('false'),
        );

        state.updateTime(); // Triggers a rebuild.
        await tester.pump();
        // Verify that repaint events are not fired once the extension is disabled.
        expect(repaintEvents, isEmpty);
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets('ext.flutter.inspector.show', (WidgetTester tester) async {
      final Iterable<Map<Object, Object?>> extensionChangedEvents = service
          .getServiceExtensionStateChangedEvents('ext.flutter.inspector.show');
      Map<Object, Object?> extensionChangedEvent;
      var debugShowChangeCounter = 0;

      final GlobalKey key = GlobalKey();
      await tester.pumpWidget(
        WidgetsApp(
          key: key,
          builder: (BuildContext context, Widget? child) {
            return const Placeholder();
          },
          color: const Color(0xFF123456),
        ),
      );

      final ValueListenableBuilder<bool> valueListenableBuilderWidget = tester.widget(
        find.byType(ValueListenableBuilder<bool>),
      );
      void debugShowWidgetInspectorOverrideCallback() {
        debugShowChangeCounter++;
      }

      WidgetsBinding.instance.debugShowWidgetInspectorOverride = false;
      valueListenableBuilderWidget.valueListenable.addListener(
        debugShowWidgetInspectorOverrideCallback,
      );

      service.rebuildCount = 0;
      expect(extensionChangedEvents, isEmpty);
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{'enabled': 'true'},
        ),
        equals('true'),
      );
      expect(extensionChangedEvents.length, equals(1));
      extensionChangedEvent = extensionChangedEvents.last;
      expect(extensionChangedEvent['extension'], equals('ext.flutter.inspector.show'));
      expect(extensionChangedEvent['value'], isTrue);
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(1));
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{},
        ),
        equals('true'),
      );
      expect(WidgetsBinding.instance.debugShowWidgetInspectorOverride, isTrue);
      expect(extensionChangedEvents.length, equals(1));
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(1));
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{'enabled': 'true'},
        ),
        equals('true'),
      );
      expect(extensionChangedEvents.length, equals(2));
      extensionChangedEvent = extensionChangedEvents.last;
      expect(extensionChangedEvent['extension'], equals('ext.flutter.inspector.show'));
      expect(extensionChangedEvent['value'], isTrue);
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(1));
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{'enabled': 'false'},
        ),
        equals('false'),
      );
      expect(extensionChangedEvents.length, equals(3));
      extensionChangedEvent = extensionChangedEvents.last;
      expect(extensionChangedEvent['extension'], equals('ext.flutter.inspector.show'));
      expect(extensionChangedEvent['value'], isFalse);
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(2));
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{},
        ),
        equals('false'),
      );
      expect(extensionChangedEvents.length, equals(3));
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(2));
      expect(WidgetsBinding.instance.debugShowWidgetInspectorOverride, isFalse);
    });

    testWidgets('ext.flutter.inspector.show via WidgetsApp.debugShowWidgetInspectorOverride', (
      WidgetTester tester,
    ) async {
      final Iterable<Map<Object, Object?>> extensionChangedEvents = service
          .getServiceExtensionStateChangedEvents('ext.flutter.inspector.show');
      Map<Object, Object?> extensionChangedEvent;
      var debugShowChangeCounter = 0;

      final GlobalKey key = GlobalKey();
      await tester.pumpWidget(
        WidgetsApp(
          key: key,
          builder: (BuildContext context, Widget? child) {
            return const Placeholder();
          },
          color: const Color(0xFF123456),
        ),
      );

      final ValueListenableBuilder<bool> valueListenableBuilderWidget = tester.widget(
        find.byType(ValueListenableBuilder<bool>),
      );
      void debugShowWidgetInspectorOverrideCallback() {
        debugShowChangeCounter++;
      }

      WidgetsApp.debugShowWidgetInspectorOverride = false;
      valueListenableBuilderWidget.valueListenable.addListener(
        debugShowWidgetInspectorOverrideCallback,
      );

      service.rebuildCount = 0;
      expect(extensionChangedEvents, isEmpty);
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{'enabled': 'true'},
        ),
        equals('true'),
      );
      expect(extensionChangedEvents.length, equals(1));
      extensionChangedEvent = extensionChangedEvents.last;
      expect(extensionChangedEvent['extension'], equals('ext.flutter.inspector.show'));
      expect(extensionChangedEvent['value'], isTrue);
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(1));
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{},
        ),
        equals('true'),
      );
      expect(WidgetsApp.debugShowWidgetInspectorOverride, isTrue);
      expect(extensionChangedEvents.length, equals(1));
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(1));
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{'enabled': 'true'},
        ),
        equals('true'),
      );
      expect(extensionChangedEvents.length, equals(2));
      extensionChangedEvent = extensionChangedEvents.last;
      expect(extensionChangedEvent['extension'], equals('ext.flutter.inspector.show'));
      expect(extensionChangedEvent['value'], isTrue);
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(1));
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{'enabled': 'false'},
        ),
        equals('false'),
      );
      expect(extensionChangedEvents.length, equals(3));
      extensionChangedEvent = extensionChangedEvents.last;
      expect(extensionChangedEvent['extension'], equals('ext.flutter.inspector.show'));
      expect(extensionChangedEvent['value'], isFalse);
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(2));
      expect(
        await service.testBoolExtension(
          WidgetInspectorServiceExtensions.show.name,
          <String, String>{},
        ),
        equals('false'),
      );
      expect(extensionChangedEvents.length, equals(3));
      expect(service.rebuildCount, equals(0)); // Should not be force rebuilt.
      expect(debugShowChangeCounter, equals(2));
      expect(WidgetsApp.debugShowWidgetInspectorOverride, isFalse);
    });

    testWidgets(
      'ext.flutter.inspector.screenshot',
      (WidgetTester tester) async {
        final GlobalKey outerContainerKey = GlobalKey();
        final GlobalKey paddingKey = GlobalKey();
        final GlobalKey redContainerKey = GlobalKey();
        final GlobalKey whiteContainerKey = GlobalKey();
        final GlobalKey sizedBoxKey = GlobalKey();

        // Complex widget tree intended to exercise features such as children
        // with rotational transforms and clipping without introducing platform
        // specific behavior as text rendering would.
        await tester.pumpWidget(
          Center(
            child: RepaintBoundaryWithDebugPaint(
              child: ColoredBox(
                key: outerContainerKey,
                color: const Color(0xFFFFFFFF),
                child: Padding(
                  key: paddingKey,
                  padding: const EdgeInsets.all(100.0),
                  child: SizedBox(
                    key: sizedBoxKey,
                    height: 100.0,
                    width: 100.0,
                    child: Transform.rotate(
                      angle: 1.0, // radians
                      child: ClipRRect(
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.elliptical(10.0, 20.0),
                          topRight: Radius.elliptical(5.0, 30.0),
                          bottomLeft: Radius.elliptical(2.5, 12.0),
                          bottomRight: Radius.elliptical(15.0, 6.0),
                        ),
                        child: ColoredBox(
                          key: redContainerKey,
                          color: const Color(0xFFF44336),
                          child: ColoredBox(
                            key: whiteContainerKey,
                            color: const Color(0xFFFFFFFF),
                            child: RepaintBoundary(
                              child: Center(
                                child: Container(
                                  color: const Color(0xFF000000),
                                  height: 10.0,
                                  width: 10.0,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        final Element repaintBoundary = find
            .byType(RepaintBoundaryWithDebugPaint)
            .evaluate()
            .single;

        final renderObject = repaintBoundary.renderObject! as RenderRepaintBoundary;

        final layer = renderObject.debugLayer! as OffsetLayer;
        final int expectedChildLayerCount = getChildLayerCount(layer);
        expect(expectedChildLayerCount, equals(2));

        final ui.Image image1 = await layer.toImage(renderObject.semanticBounds.inflate(50.0));
        addTearDown(image1.dispose);

        await expectLater(image1, matchesGoldenFile('inspector.repaint_boundary_margin.png'));

        // Regression test for how rendering with a pixel scale other than 1.0
        // was handled.
        final ui.Image image2 = await layer.toImage(
          renderObject.semanticBounds.inflate(50.0),
          pixelRatio: 0.5,
        );
        addTearDown(image2.dispose);

        await expectLater(image2, matchesGoldenFile('inspector.repaint_boundary_margin_small.png'));

        final ui.Image image3 = await layer.toImage(
          renderObject.semanticBounds.inflate(50.0),
          pixelRatio: 2.0,
        );
        addTearDown(image3.dispose);

        await expectLater(image3, matchesGoldenFile('inspector.repaint_boundary_margin_large.png'));

        final Layer? layerParent = layer.parent;
        final Layer? firstChild = layer.firstChild;

        expect(layerParent, isNotNull);
        expect(firstChild, isNotNull);

        final ui.Image? screenshot1 = await service.screenshot(
          repaintBoundary,
          width: 300.0,
          height: 300.0,
        );
        addTearDown(() => screenshot1?.dispose());

        await expectLater(screenshot1, matchesGoldenFile('inspector.repaint_boundary.png'));

        // Verify that taking a screenshot didn't change the layers associated with
        // the renderObject.
        expect(renderObject.debugLayer, equals(layer));
        // Verify that taking a screenshot did not change the number of children
        // of the layer.
        expect(getChildLayerCount(layer), equals(expectedChildLayerCount));

        final ui.Image? screenshot2 = await service.screenshot(
          repaintBoundary,
          width: 500.0,
          height: 500.0,
          margin: 50.0,
        );
        addTearDown(() => screenshot2?.dispose());

        await expectLater(screenshot2, matchesGoldenFile('inspector.repaint_boundary_margin.png'));

        // Verify that taking a screenshot didn't change the layers associated with
        // the renderObject.
        expect(renderObject.debugLayer, equals(layer));
        // Verify that taking a screenshot did not change the number of children
        // of the layer.
        expect(getChildLayerCount(layer), equals(expectedChildLayerCount));

        // Make sure taking a screenshot didn't change the parent of the layer.
        expect(layer.parent, equals(layerParent));

        final ui.Image? screenshot3 = await service.screenshot(
          repaintBoundary,
          width: 300.0,
          height: 300.0,
          debugPaint: true,
        );
        addTearDown(() => screenshot3?.dispose());

        await expectLater(
          screenshot3,
          matchesGoldenFile('inspector.repaint_boundary_debugPaint.png'),
        );
        // Verify that taking a screenshot with debug paint on did not change
        // the number of children the layer has.
        expect(getChildLayerCount(layer), equals(expectedChildLayerCount));

        // Ensure that creating screenshots including ones with debug paint
        // hasn't changed the regular render of the widget.
        await expectLater(
          find.byType(RepaintBoundaryWithDebugPaint),
          matchesGoldenFile('inspector.repaint_boundary.png'),
        );

        expect(renderObject.debugLayer, equals(layer));
        expect(layer.attached, isTrue);

        // Full size image
        final ui.Image? screenshot4 = await service.screenshot(
          find.byKey(outerContainerKey).evaluate().single,
          width: 100.0,
          height: 100.0,
        );
        addTearDown(() => screenshot4?.dispose());

        await expectLater(screenshot4, matchesGoldenFile('inspector.container.png'));

        final ui.Image? screenshot5 = await service.screenshot(
          find.byKey(outerContainerKey).evaluate().single,
          width: 100.0,
          height: 100.0,
          debugPaint: true,
        );
        addTearDown(() => screenshot5?.dispose());

        await expectLater(screenshot5, matchesGoldenFile('inspector.container_debugPaint.png'));

        {
          // Verify calling the screenshot method still works if the RenderObject
          // needs to be laid out again.
          final RenderObject container = find
              .byKey(outerContainerKey)
              .evaluate()
              .single
              .renderObject!;
          container
            ..markNeedsLayout()
            ..markNeedsPaint();
          expect(container.debugNeedsLayout, isTrue);

          final ui.Image? screenshot6 = await service.screenshot(
            find.byKey(outerContainerKey).evaluate().single,
            width: 100.0,
            height: 100.0,
            debugPaint: true,
          );
          addTearDown(() => screenshot6?.dispose());

          await expectLater(screenshot6, matchesGoldenFile('inspector.container_debugPaint.png'));
          expect(container.debugNeedsLayout, isFalse);
        }

        // Small image
        final ui.Image? screenshot7 = await service.screenshot(
          find.byKey(outerContainerKey).evaluate().single,
          width: 50.0,
          height: 100.0,
        );
        addTearDown(() => screenshot7?.dispose());

        await expectLater(screenshot7, matchesGoldenFile('inspector.container_small.png'));

        final ui.Image? screenshot8 = await service.screenshot(
          find.byKey(outerContainerKey).evaluate().single,
          width: 400.0,
          height: 400.0,
          maxPixelRatio: 3.0,
        );
        addTearDown(() => screenshot8?.dispose());

        await expectLater(screenshot8, matchesGoldenFile('inspector.container_large.png'));

        // This screenshot will show the clip rect debug paint but no other
        // debug paint.
        final ui.Image? screenshot9 = await service.screenshot(
          find.byType(ClipRRect).evaluate().single,
          width: 100.0,
          height: 100.0,
          debugPaint: true,
        );
        addTearDown(() => screenshot9?.dispose());

        await expectLater(screenshot9, matchesGoldenFile('inspector.clipRect_debugPaint.png'));

        final Element clipRect = find.byType(ClipRRect).evaluate().single;

        final ui.Image? clipRectScreenshot = await service.screenshot(
          clipRect,
          width: 100.0,
          height: 100.0,
          margin: 20.0,
          debugPaint: true,
        );
        addTearDown(() => clipRectScreenshot?.dispose());

        // Add a margin so that the clip icon shows up in the screenshot.
        // This golden image is platform dependent due to the clip icon.
        await expectLater(
          clipRectScreenshot,
          matchesGoldenFile('inspector.clipRect_debugPaint_margin.png'),
        );

        // Verify we get the same image if we go through the service extension
        // instead of invoking the screenshot method directly.
        final Future<Object?> base64ScreenshotFuture = service.testExtension(
          WidgetInspectorServiceExtensions.screenshot.name,
          <String, String>{
            'id': service.toId(clipRect, 'group')!,
            'width': '100.0',
            'height': '100.0',
            'margin': '20.0',
            'debugPaint': 'true',
          },
        );

        final TestWidgetsFlutterBinding binding = TestWidgetsFlutterBinding.ensureInitialized();
        final ui.Image screenshotImage = (await binding.runAsync<ui.Image>(() async {
          final base64Screenshot = (await base64ScreenshotFuture)! as String;
          final ui.Codec codec = await ui.instantiateImageCodec(base64.decode(base64Screenshot));
          final ui.FrameInfo frame = await codec.getNextFrame();
          codec.dispose();
          return frame.image;
        }))!;
        addTearDown(screenshotImage.dispose);

        await expectLater(screenshotImage, matchesReferenceImage(clipRectScreenshot!));

        // Test with a very visible debug paint
        final ui.Image? screenshot10 = await service.screenshot(
          find.byKey(paddingKey).evaluate().single,
          width: 300.0,
          height: 300.0,
          debugPaint: true,
        );
        addTearDown(() => screenshot10?.dispose());

        await expectLater(screenshot10, matchesGoldenFile('inspector.padding_debugPaint.png'));

        // The bounds for this box crop its rendered content.
        final ui.Image? screenshot11 = await service.screenshot(
          find.byKey(sizedBoxKey).evaluate().single,
          width: 300.0,
          height: 300.0,
          debugPaint: true,
        );
        addTearDown(() => screenshot11?.dispose());

        await expectLater(screenshot11, matchesGoldenFile('inspector.sizedBox_debugPaint.png'));

        // Verify that setting a margin includes the previously cropped content.
        final ui.Image? screenshot12 = await service.screenshot(
          find.byKey(sizedBoxKey).evaluate().single,
          width: 300.0,
          height: 300.0,
          margin: 50.0,
          debugPaint: true,
        );
        addTearDown(() => screenshot12?.dispose());

        await expectLater(
          screenshot12,
          matchesGoldenFile('inspector.sizedBox_debugPaint_margin.png'),
        );
      },
      // TODO(jonahwilliams): https://github.com/flutter/flutter/issues/143616
      skip: impellerEnabled,
    );

    for (final restoreToInitial in <bool>[false, true]) {
      testWidgets('Inspector screenshot supports Canvas.restoreToCount '
          '(${restoreToInitial ? 'initial state' : 'different save depths'})', (
        WidgetTester tester,
      ) async {
        final target = _RestoreToCountWidget(restoreToInitial: restoreToInitial);
        await tester.pumpWidget(
          Center(
            child: RepaintBoundary(
              child: SizedBox(
                width: 12,
                height: 4,
                // The clip saves the main canvas before screenshot recording starts.
                child: ClipRect(child: target),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);

        final ui.Image? image = await service.screenshot(
          tester.renderObject(find.byWidget(target)),
          width: 12,
          height: 4,
        );
        expect(image, isNotNull);
        addTearDown(image!.dispose);
        expect(image.width, 12);
        expect(image.height, 4);
        final ByteData? pixels = await tester.runAsync<ByteData?>(image.toByteData);
        expect(pixels, isNotNull);
        // A count above the current depth preserves the translation.
        expect(pixels!.getUint32((image.width + 9) * 4), 0xFF0000FF);
        // Restoring the saved state removes the translation.
        expect(pixels.getUint32((image.width + 1) * 4), 0x00FF00FF);
      });
    }

    testWidgets('Inspector screenshot clips and draws rounded superellipses', (
      WidgetTester tester,
    ) async {
      final target = CustomPaint(
        size: const Size(16, 16),
        painter: _InspectorCanvasPainter((Canvas canvas, Size size) {
          canvas.clipRSuperellipse(
            RSuperellipse.fromRectAndRadius(
              const Rect.fromLTWH(0, 0, 12, 12),
              const Radius.circular(4),
            ),
            doAntiAlias: false,
          );
          canvas.drawRSuperellipse(
            RSuperellipse.fromRectAndRadius(
              const Rect.fromLTWH(4, 4, 12, 12),
              const Radius.circular(4),
            ),
            Paint()..color = const Color(0xFFFF0000),
          );
        }),
      );
      final boundary = RepaintBoundary(child: target);
      await tester.pumpWidget(Center(child: boundary));

      final ui.Image? screenshot = await service.screenshot(
        tester.renderObject(find.byWidget(target)),
        width: 16,
        height: 16,
      );
      expect(screenshot, isNotNull);
      addTearDown(screenshot!.dispose);
      final RenderRepaintBoundary renderBoundary = tester.renderObject(find.byWidget(boundary));
      final ui.Image? regularImage = await tester.runAsync(renderBoundary.toImage);
      expect(regularImage, isNotNull);
      addTearDown(regularImage!.dispose);

      for (final image in <ui.Image>[screenshot, regularImage]) {
        final ByteData? pixels = await tester.runAsync<ByteData?>(image.toByteData);
        expect(pixels, isNotNull);
        expect(pixels!.getUint32((8 * image.width + 2) * 4), 0);
        expect(pixels.getUint32((8 * image.width + 8) * 4), 0xFF0000FF);
        expect(pixels.getUint32((8 * image.width + 14) * 4), 0);
      }
    });

    testWidgets('Inspector screenshot uses the regular paint transform and clip bounds', (
      WidgetTester tester,
    ) async {
      var paintCount = 0;
      final target = CustomPaint(
        size: const Size(16, 16),
        painter: _InspectorCanvasPainter((Canvas canvas, Size size) {
          // The clip, the transform, and the custom paint each save once.
          expect(canvas.getSaveCount(), 4);
          expect(canvas.getTransform(), Matrix4.diagonal3Values(2, 2, 1).storage);
          expect(canvas.getLocalClipBounds(), const Rect.fromLTWH(0, 0, 8, 8));
          expect(canvas.getDestinationClipBounds(), const Rect.fromLTWH(0, 0, 16, 16));
          paintCount += 1;
        }),
      );
      await tester.pumpWidget(
        Center(
          child: RepaintBoundary(
            child: ClipRect(
              child: Transform.scale(scale: 2, alignment: Alignment.topLeft, child: target),
            ),
          ),
        ),
      );
      expect(paintCount, 1);

      final ui.Image? screenshot = await service.screenshot(
        tester.renderObject(find.byWidget(target)),
        width: 16,
        height: 16,
      );
      expect(screenshot, isNotNull);
      addTearDown(screenshot!.dispose);
      expect(paintCount, 2);
    });

    group('layout explorer', () {
      const group = 'test-group';

      tearDown(() {
        service.disposeAllGroups();
      });

      Future<void> pumpWidgetForLayoutExplorer(WidgetTester tester) async {
        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: Row(
                children: <Widget>[
                  Flexible(
                    child: ColoredBox(color: Color(0xFF00FF00), child: Text('a')),
                  ),
                  Text('b'),
                ],
              ),
            ),
          ),
        );
      }

      testWidgets('ext.flutter.inspector.getLayoutExplorerNode for RenderBox with BoxParentData', (
        WidgetTester tester,
      ) async {
        await pumpWidgetForLayoutExplorer(tester);

        final Element rowElement = tester.element(find.byType(Row));
        service.setSelection(rowElement, group);

        final String id = service.toId(rowElement, group)!;
        final result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;
        expect(result['description'], equals('Row'));

        final renderObject = result['renderObject'] as Map<String, Object?>?;
        expect(renderObject, isNotNull);
        expect(renderObject!['description'], startsWith('RenderFlex'));

        final parentRenderElement = result['parentRenderElement'] as Map<String, Object?>?;
        expect(parentRenderElement, isNotNull);
        expect(parentRenderElement!['description'], equals('Center'));

        final constraints = result['constraints'] as Map<String, Object?>?;
        expect(constraints, isNotNull);
        expect(constraints!['type'], equals('BoxConstraints'));
        expect(constraints['minWidth'], equals('0.0'));
        expect(constraints['minHeight'], equals('0.0'));
        expect(constraints['maxWidth'], equals('800.0'));
        expect(constraints['maxHeight'], equals('600.0'));

        expect(result['isBox'], equals(true));

        final size = result['size'] as Map<String, Object?>?;
        expect(size, isNotNull);
        expect(size!['width'], equals('800.0'));
        expect(size['height'], equals('14.0'));

        expect(result['flexFactor'], isNull);
        expect(result['flexFit'], isNull);

        final parentData = result['parentData'] as Map<String, Object?>?;
        expect(parentData, isNotNull);
        expect(parentData!['offsetX'], equals('0.0'));
        expect(parentData['offsetY'], equals('293.0'));
      });

      testWidgets(
        'ext.flutter.inspector.getLayoutExplorerNode does not throw for unmounted widget',
        (WidgetTester tester) async {
          // Mount the Row widget.
          await pumpWidgetForLayoutExplorer(tester);

          // Get the id of the Row widget.
          final Element rowElement = tester.element(find.byType(Row));
          service.setSelection(rowElement, group);
          final String id = service.toId(rowElement, group)!;

          // Unmount the Row widget.
          await tester.pumpWidget(const Placeholder());

          // Verify that the call to getLayoutExplorerNode for the Row widget
          // does not throw an exception.
          expect(
            () => service.testExtension(
              WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
              <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
            ),
            returnsNormally,
          );
        },
      );

      testWidgets('getLayoutExplorerNode omits flexFactor when flex is null', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              children: <Widget>[
                Align(
                  alignment: Alignment.topLeft,
                  child: ColoredBox(
                    color: Color(0xFF000000),
                    child: SizedBox(width: 14, height: 14),
                  ),
                ),
              ],
            ),
          ),
        );

        final Element boxElement = tester.element(find.byType(ColoredBox).first);
        service.setSelection(boxElement, group);

        final String id = service.toId(boxElement, group)!;
        final result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;

        final parentData = result['parentData'] as Map<String, Object?>?;
        expect(parentData, isNotNull);
        expect(parentData!['flexFactor'], isNull);
        expect(parentData['flexFit'], isNull);
        expect(tester.takeException(), isNull);
      });

      testWidgets('ext.flutter.inspector.getLayoutExplorerNode for RenderBox with FlexParentData', (
        WidgetTester tester,
      ) async {
        await pumpWidgetForLayoutExplorer(tester);

        final Element flexibleElement = tester.element(find.byType(Flexible).first);
        service.setSelection(flexibleElement, group);

        final String id = service.toId(flexibleElement, group)!;
        final result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;
        expect(result['description'], equals('Flexible'));

        final renderObject = result['renderObject'] as Map<String, Object?>?;
        expect(renderObject, isNotNull);
        expect(renderObject!['description'], startsWith('_RenderColoredBox'));

        final parentRenderElement = result['parentRenderElement'] as Map<String, Object?>?;
        expect(parentRenderElement, isNotNull);
        expect(parentRenderElement!['description'], equals('Row'));

        final constraints = result['constraints'] as Map<String, Object?>?;
        expect(constraints, isNotNull);
        expect(constraints!['type'], equals('BoxConstraints'));
        expect(constraints['minWidth'], equals('0.0'));
        expect(constraints['minHeight'], equals('0.0'));
        expect(constraints['maxWidth'], equals('786.0'));
        expect(constraints['maxHeight'], equals('600.0'));

        expect(result['isBox'], equals(true));

        final size = result['size'] as Map<String, Object?>?;
        expect(size, isNotNull);
        expect(size!['width'], equals('14.0'));
        expect(size['height'], equals('14.0'));

        expect(result['flexFactor'], equals(1));
        expect(result['flexFit'], equals('loose'));
      });

      testWidgets('ext.flutter.inspector.getLayoutExplorerNode for RenderView', (
        WidgetTester tester,
      ) async {
        await pumpWidgetForLayoutExplorer(tester);

        final Element element = tester.element(find.byType(Directionality).first);
        late Element root;
        element.visitAncestorElements((Element ancestor) {
          root = ancestor;
          return true;
        });
        service.setSelection(root, group);

        final String id = service.toId(root, group)!;
        final result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;
        expect(result['description'], equals('[root]'));

        final renderObject = result['renderObject'] as Map<String, Object?>?;
        expect(renderObject, isNotNull);
        expect(renderObject!['description'], contains('RenderView'));

        expect(result['parentRenderElement'], isNull);

        final constraints = result['constraints'] as Map<String, Object?>?;
        expect(constraints, isNotNull);
        expect(constraints!['type'], equals('BoxConstraints'));
        expect(constraints['minWidth'], equals('800.0'));
        expect(constraints['minHeight'], equals('600.0'));
        expect(constraints['maxWidth'], equals('800.0'));
        expect(constraints['maxHeight'], equals('600.0'));
        expect(result['isBox'], isNull);

        final size = result['size'] as Map<String, Object?>?;
        expect(size, isNotNull);
        expect(size!['width'], equals('800.0'));
        expect(size['height'], equals('600.0'));

        expect(result['flexFactor'], isNull);
        expect(result['flexFit'], isNull);
        expect(result['parentData'], isNull);
      });

      testWidgets('ext.flutter.inspector.setFlexFit', (WidgetTester tester) async {
        await pumpWidgetForLayoutExplorer(tester);

        final Element childElement = tester.element(find.byType(Flexible).first);
        service.setSelection(childElement, group);

        final String id = service.toId(childElement, group)!;
        var result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;
        expect(result['description'], equals('Flexible'));
        expect(result['flexFit'], equals('loose'));

        final valueId = result['valueId']! as String;

        final flexFitSuccess =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.setFlexFit.name,
                  <String, String>{'id': valueId, 'flexFit': 'FlexFit.tight'},
                ))!
                as bool;
        expect(flexFitSuccess, isTrue);

        result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;
        expect(result['description'], equals('Flexible'));
        expect(result['flexFit'], equals('tight'));
      });

      testWidgets('ext.flutter.inspector.setFlexFactor', (WidgetTester tester) async {
        await pumpWidgetForLayoutExplorer(tester);

        final Element childElement = tester.element(find.byType(Flexible).first);
        service.setSelection(childElement, group);

        final String id = service.toId(childElement, group)!;
        var result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;
        expect(result['description'], equals('Flexible'));
        expect(result['flexFactor'], equals(1));

        final valueId = result['valueId']! as String;

        final flexFactorSuccess =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.setFlexFactor.name,
                  <String, String>{'id': valueId, 'flexFactor': '3'},
                ))!
                as bool;
        expect(flexFactorSuccess, isTrue);

        result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;
        expect(result['description'], equals('Flexible'));
        expect(result['flexFactor'], equals(3));
      });

      testWidgets('ext.flutter.inspector.setFlexProperties', (WidgetTester tester) async {
        await pumpWidgetForLayoutExplorer(tester);

        final Element rowElement = tester.element(find.byType(Row).first);
        service.setSelection(rowElement, group);

        final String id = service.toId(rowElement, group)!;
        var result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;
        expect(result['description'], equals('Row'));

        var renderObject = result['renderObject']! as Map<String, Object?>;
        List<Map<String, Object?>> properties = (renderObject['properties']! as List<dynamic>)
            .cast<Map<String, Object?>>();
        Map<String, Object?> mainAxisAlignmentProperties = properties.firstWhere(
          (Map<String, Object?> p) => p['type'] == 'EnumProperty<MainAxisAlignment>',
        );
        Map<String, Object?> crossAxisAlignmentProperties = properties.firstWhere(
          (Map<String, Object?> p) => p['type'] == 'EnumProperty<CrossAxisAlignment>',
        );
        var mainAxisAlignment = mainAxisAlignmentProperties['description']! as String;
        var crossAxisAlignment = crossAxisAlignmentProperties['description']! as String;
        expect(mainAxisAlignment, equals('start'));
        expect(crossAxisAlignment, equals('center'));

        final valueId = result['valueId']! as String;
        final flexFactorSuccess =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.setFlexProperties.name,
                  <String, String>{
                    'id': valueId,
                    'mainAxisAlignment': 'MainAxisAlignment.center',
                    'crossAxisAlignment': 'CrossAxisAlignment.start',
                  },
                ))!
                as bool;
        expect(flexFactorSuccess, isTrue);

        result =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
                  <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
                ))!
                as Map<String, Object?>;
        expect(result['description'], equals('Row'));

        renderObject = result['renderObject']! as Map<String, Object?>;
        properties = (renderObject['properties']! as List<dynamic>).cast<Map<String, Object?>>();
        mainAxisAlignmentProperties = properties.firstWhere(
          (Map<String, Object?> p) => p['type'] == 'EnumProperty<MainAxisAlignment>',
        );
        crossAxisAlignmentProperties = properties.firstWhere(
          (Map<String, Object?> p) => p['type'] == 'EnumProperty<CrossAxisAlignment>',
        );
        mainAxisAlignment = mainAxisAlignmentProperties['description']! as String;
        crossAxisAlignment = crossAxisAlignmentProperties['description']! as String;
        expect(mainAxisAlignment, equals('center'));
        expect(crossAxisAlignment, equals('start'));
      });

      testWidgets('ext.flutter.inspector.getLayoutExplorerNode does not throw StackOverflowError', (
        WidgetTester tester,
      ) async {
        // Regression test for https://github.com/flutter/flutter/issues/115228
        const Key leafKey = ValueKey<String>('ColoredBox');
        await tester.pumpWidget(
          const TestWidgetsApp(
            home: ColoredBox(key: leafKey, color: Color(0xFF0000FF)),
          ),
        );

        final Element leaf = tester.element(find.byKey(leafKey));
        service.setSelection(leaf, group);
        final DiagnosticsNode diagnostic = leaf.toDiagnosticsNode();
        final String id = service.toId(diagnostic, group)!;

        await service.testExtension(
          WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
          <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
        );
      });

      testWidgets(
        'ext.flutter.inspector.getLayoutExplorerNode, on a deeply nested widget, does not throw StackOverflowError',
        (WidgetTester tester) async {
          // Regression test for https://github.com/flutter/devtools/issues/5946
          await tester.pumpWidget(
            const Directionality(
              textDirection: TextDirection.ltr,
              child: Center(
                child: Row(
                  children: <Widget>[
                    Flexible(
                      child: ColoredBox(
                        color: Color(0xFF00FF00),
                        child: SizedBox(
                          child: Padding(padding: EdgeInsets.zero, child: Text('a')),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );

          final Element padding = tester.element(find.byType(Padding).first);
          service.setSelection(padding, group);

          final String id = service.toId(padding, group)!;

          await service.testExtension(
            WidgetInspectorServiceExtensions.getLayoutExplorerNode.name,
            <String, String>{'id': id, 'groupName': group, 'subtreeDepth': '1'},
          );
        },
      );
    });

    test('ext.flutter.inspector.structuredErrors', () async {
      List<Map<Object, Object?>> flutterErrorEvents = service.dispatchedEvents('Flutter.Error');
      expect(flutterErrorEvents, isEmpty);

      final FlutterExceptionHandler oldHandler = FlutterError.presentError;

      try {
        // Enable structured errors.
        expect(
          await service.testBoolExtension(
            WidgetInspectorServiceExtensions.structuredErrors.name,
            <String, String>{'enabled': 'true'},
          ),
          equals('true'),
        );

        // Create an error.
        FlutterError.reportError(
          FlutterErrorDetails(
            library: 'rendering library',
            context: ErrorDescription('during layout'),
            exception: StackTrace.current,
          ),
        );

        // Validate that we received an error.
        flutterErrorEvents = service.dispatchedEvents('Flutter.Error');
        expect(flutterErrorEvents, hasLength(1));

        // Validate the error contents.
        Map<Object, Object?> error = flutterErrorEvents.first;
        expect(error['description'], 'Exception caught by rendering library');
        expect(error['children'], isEmpty);

        // Validate that we received an error count.
        expect(error['errorsSinceReload'], 0);
        expect(
          error['renderedErrorText'],
          startsWith('══╡ EXCEPTION CAUGHT BY RENDERING LIBRARY ╞════════════'),
        );

        // Send a second error.
        FlutterError.reportError(
          FlutterErrorDetails(
            library: 'rendering library',
            context: ErrorDescription('also during layout'),
            exception: StackTrace.current,
          ),
        );

        // Validate that the error count increased.
        flutterErrorEvents = service.dispatchedEvents('Flutter.Error');
        expect(flutterErrorEvents, hasLength(2));
        error = flutterErrorEvents.last;
        expect(error['errorsSinceReload'], 1);
        expect(error['renderedErrorText'], startsWith('Another exception was thrown:'));

        // Reloads the app.
        final FlutterExceptionHandler? oldHandler = FlutterError.onError;
        final TestWidgetsFlutterBinding binding = TestWidgetsFlutterBinding.ensureInitialized();
        // We need the runTest to setup the fake async in the test binding.
        await binding.runTest(() async {
          final Future<void> reassemble = binding.reassembleApplication();
          await binding.pump();
          await reassemble;
        }, () {});
        // The run test overrides the flutter error handler, so we should
        // restore it back for the structure error to continue working.
        FlutterError.onError = oldHandler;
        // Cleans up the fake async so it does not bleed into next test.
        binding.postTest();

        // Send another error.
        FlutterError.reportError(
          FlutterErrorDetails(
            library: 'rendering library',
            context: ErrorDescription('during layout'),
            exception: StackTrace.current,
          ),
        );

        // And, validate that the error count has been reset.
        flutterErrorEvents = service.dispatchedEvents('Flutter.Error');
        expect(flutterErrorEvents, hasLength(3));
        error = flutterErrorEvents.last;
        expect(error['errorsSinceReload'], 0);
      } finally {
        FlutterError.presentError = oldHandler;
      }
    });

    testWidgets('Screenshot of composited transforms - only offsets', (WidgetTester tester) async {
      // Composited transforms are challenging to take screenshots of as the
      // LeaderLayer and FollowerLayer classes used by CompositedTransformTarget
      // and CompositedTransformFollower depend on traversing ancestors of the
      // layer tree and mutating a [LayerLink] object when attaching layers to
      // the tree so that the FollowerLayer knows about the LeaderLayer.
      // 1. Finding the correct position for the follower layers requires
      // traversing the ancestors of the follow layer to find a common ancestor
      // with the leader layer.
      // 2. Creating a LeaderLayer and attaching it to a layer tree has side
      // effects as the leader layer will attempt to modify the mutable
      // LeaderLayer object shared by the LeaderLayer and FollowerLayer.
      // These tests verify that screenshots can still be taken and look correct
      // when the leader and follower layer are both in the screenshots and when
      // only the leader or follower layer is in the screenshot.
      final link = LayerLink();
      final GlobalKey key = GlobalKey();
      final GlobalKey mainStackKey = GlobalKey();
      final GlobalKey transformTargetParent = GlobalKey();
      final GlobalKey stackWithTransformFollower = GlobalKey();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            child: Stack(
              key: mainStackKey,
              children: <Widget>[
                Stack(
                  key: transformTargetParent,
                  children: <Widget>[
                    Positioned(
                      left: 123.0,
                      top: 456.0,
                      child: CompositedTransformTarget(
                        link: link,
                        child: Container(
                          height: 20.0,
                          width: 20.0,
                          color: const Color.fromARGB(128, 255, 0, 0),
                        ),
                      ),
                    ),
                  ],
                ),
                Positioned(
                  left: 787.0,
                  top: 343.0,
                  child: Stack(
                    key: stackWithTransformFollower,
                    children: <Widget>[
                      // Container so we can see how the follower layer was
                      // transformed relative to its initial location.
                      Container(
                        height: 15.0,
                        width: 15.0,
                        color: const Color.fromARGB(128, 0, 0, 255),
                      ),
                      CompositedTransformFollower(
                        link: link,
                        child: Container(
                          key: key,
                          height: 10.0,
                          width: 10.0,
                          color: const Color.fromARGB(128, 0, 255, 0),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final box = key.currentContext!.findRenderObject()! as RenderBox;
      expect(box.localToGlobal(Offset.zero), const Offset(123.0, 456.0));

      await expectLater(
        find.byKey(mainStackKey),
        matchesGoldenFile('inspector.composited_transform.only_offsets.png'),
      );

      final ui.Image? screenshot1 = await WidgetInspectorService.instance.screenshot(
        find.byKey(stackWithTransformFollower).evaluate().first,
        width: 5000.0,
        height: 500.0,
      );
      addTearDown(() => screenshot1?.dispose());

      await expectLater(
        screenshot1,
        matchesGoldenFile('inspector.composited_transform.only_offsets_follower.png'),
      );

      final ui.Image? screenshot2 = await WidgetInspectorService.instance.screenshot(
        find.byType(Stack).evaluate().first,
        width: 300.0,
        height: 300.0,
      );
      addTearDown(() => screenshot2?.dispose());

      await expectLater(
        screenshot2,
        matchesGoldenFile('inspector.composited_transform.only_offsets_small.png'),
      );

      final ui.Image? screenshot3 = await WidgetInspectorService.instance.screenshot(
        find.byKey(transformTargetParent).evaluate().first,
        width: 500.0,
        height: 500.0,
      );
      addTearDown(() => screenshot3?.dispose());

      await expectLater(
        screenshot3,
        matchesGoldenFile('inspector.composited_transform.only_offsets_target.png'),
      );
    });

    testWidgets('Screenshot composited transforms - with rotations', (WidgetTester tester) async {
      final link = LayerLink();
      final GlobalKey key1 = GlobalKey();
      final GlobalKey key2 = GlobalKey();
      final GlobalKey rotate1 = GlobalKey();
      final GlobalKey rotate2 = GlobalKey();
      final GlobalKey mainStackKey = GlobalKey();
      final GlobalKey stackWithTransformTarget = GlobalKey();
      final GlobalKey stackWithTransformFollower = GlobalKey();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            key: mainStackKey,
            children: <Widget>[
              Stack(
                key: stackWithTransformTarget,
                children: <Widget>[
                  Positioned(
                    top: 123.0,
                    left: 456.0,
                    child: Transform.rotate(
                      key: rotate1,
                      angle: 1.0, // radians
                      child: CompositedTransformTarget(
                        link: link,
                        child: Container(
                          key: key1,
                          height: 20.0,
                          width: 20.0,
                          color: const Color.fromARGB(128, 255, 0, 0),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Positioned(
                top: 487.0,
                left: 243.0,
                child: Stack(
                  key: stackWithTransformFollower,
                  children: <Widget>[
                    Container(
                      height: 15.0,
                      width: 15.0,
                      color: const Color.fromARGB(128, 0, 0, 255),
                    ),
                    Transform.rotate(
                      key: rotate2,
                      angle: -0.3, // radians
                      child: CompositedTransformFollower(
                        link: link,
                        child: Container(
                          key: key2,
                          height: 10.0,
                          width: 10.0,
                          color: const Color.fromARGB(128, 0, 255, 0),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      final box1 = key1.currentContext!.findRenderObject()! as RenderBox;
      final box2 = key2.currentContext!.findRenderObject()! as RenderBox;
      // Snapshot the positions of the two relevant boxes to ensure that taking
      // screenshots doesn't impact their positions.
      final Offset position1 = box1.localToGlobal(Offset.zero);
      final Offset position2 = box2.localToGlobal(Offset.zero);
      expect(position1.dx, moreOrLessEquals(position2.dx));
      expect(position1.dy, moreOrLessEquals(position2.dy));

      // Image of the full scene to use as reference to help validate that the
      // screenshots of specific subtrees are reasonable.
      await expectLater(
        find.byKey(mainStackKey),
        matchesGoldenFile('inspector.composited_transform.with_rotations.png'),
      );

      final ui.Image? screenshot1 = await WidgetInspectorService.instance.screenshot(
        find.byKey(mainStackKey).evaluate().first,
        width: 500.0,
        height: 500.0,
      );
      addTearDown(() => screenshot1?.dispose());

      await expectLater(
        screenshot1,
        matchesGoldenFile('inspector.composited_transform.with_rotations_small.png'),
      );

      final ui.Image? screenshot2 = await WidgetInspectorService.instance.screenshot(
        find.byKey(stackWithTransformTarget).evaluate().first,
        width: 500.0,
        height: 500.0,
      );
      addTearDown(() => screenshot2?.dispose());

      await expectLater(
        screenshot2,
        matchesGoldenFile('inspector.composited_transform.with_rotations_target.png'),
      );

      final ui.Image? screenshot3 = await WidgetInspectorService.instance.screenshot(
        find.byKey(stackWithTransformFollower).evaluate().first,
        width: 500.0,
        height: 500.0,
      );
      addTearDown(() => screenshot3?.dispose());

      await expectLater(
        screenshot3,
        matchesGoldenFile('inspector.composited_transform.with_rotations_follower.png'),
      );

      // Make sure taking screenshots hasn't modified the positions of the
      // TransformTarget or TransformFollower layers.
      expect(identical(key1.currentContext!.findRenderObject(), box1), isTrue);
      expect(identical(key2.currentContext!.findRenderObject(), box2), isTrue);
      expect(box1.localToGlobal(Offset.zero), equals(position1));
      expect(box2.localToGlobal(Offset.zero), equals(position2));
    });

    testWidgets(
      'getChildrenDetailsSubtree',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              children: <Widget>[
                Padding(
                  padding: EdgeInsets.all(8.0),
                  child: Row(children: <Widget>[Text('Hello, World')]),
                ),
                Center(child: Text('Hello, World!')),
              ],
            ),
          ),
        );
        service.setSelection(find.text('Hello, World!').evaluate().first, 'my-group');

        // Figure out the pubRootDirectory
        final jsonObject =
            (await service.testExtension(
                  WidgetInspectorServiceExtensions.getSelectedWidget.name,
                  <String, String>{'objectGroup': 'my-group'},
                ))!
                as Map<String, Object?>;
        final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
        expect(creationLocation, isNotNull);
        final file = creationLocation['file']! as String;
        expect(file, endsWith('widget_inspector_test.dart'));
        final List<String> segments = Uri.parse(file).pathSegments;
        // Strip a couple subdirectories away to generate a plausible pub rootdirectory.
        final pubRootTest = '/${segments.take(segments.length - 2).join('/')}';
        service.resetPubRootDirectories();
        service.addPubRootDirectories(<String>[pubRootTest]);

        final String summary = service.getRootWidgetSummaryTree('foo1');
        final childrenOfRoot =
            (json.decode(summary) as Map<String, Object?>)['children']! as List<Object?>;
        // Root -> Directionality -> Column -> [Padding, Center]
        final directionality = childrenOfRoot.first! as Map<String, Object?>;
        final childrenOfDirectionality = directionality['children']! as List<Object?>;
        final column = childrenOfDirectionality.first! as Map<String, Object?>;
        expect(column['description'], 'Column');
        final childrenOfColumn = column['children']! as List<Object?>;
        final padding = childrenOfColumn.first! as Map<String, Object?>;
        expect(padding['description'], 'Padding');
        final objectId = padding['valueId']! as String;
        final String details = service.getDetailsSubtree(objectId, 'foo2');
        final detailedChildren =
            (json.decode(details) as Map<String, Object?>)['children']! as List<Object?>;

        final texts = <Map<String, Object?>>[];
        void visitChildren(List<Object?> children) {
          for (final Map<String, Object?> child in children.cast<Map<String, Object?>>()) {
            if (child['description'] case final String desc when desc.startsWith('Text')) {
              texts.add(child);
            }
            if (child.containsKey('children')) {
              visitChildren(child['children']! as List<Object?>);
            }
          }
        }

        visitChildren(detailedChildren);
        expect(texts.single, isNot(contains('children')));
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets('InspectorSerializationDelegate addAdditionalPropertiesCallback', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: Column(children: <Widget>[Text('Hello World!')])),
        ),
      );

      final Finder columnFinder = find.byType(Column);
      expect(columnFinder, findsOneWidget);

      final DiagnosticsNode node = columnFinder.evaluate().first.toDiagnosticsNode();
      final delegate = InspectorSerializationDelegate(
        service: service,
        includeProperties: true,
        addAdditionalPropertiesCallback:
            (DiagnosticsNode node, InspectorSerializationDelegate delegate) => <String, Object>{
              if (node.value case Element(:final RenderObject renderObject))
                'renderObject': renderObject.toDiagnosticsNode().toJsonMap(
                  delegate.copyWith(subtreeDepth: 0),
                ),
              'callbackExecuted': true,
            },
      );
      final Map<String, Object?> json = node.toJsonMap(delegate);
      expect(json['callbackExecuted'], true);
      expect(json.containsKey('renderObject'), true);
      expect(json['renderObject'], isA<Map<String, Object?>>());
      final renderObjectJson = json['renderObject']! as Map<String, Object?>;
      expect(renderObjectJson['description'], startsWith('RenderFlex'));

      final emptyDelegate = InspectorSerializationDelegate(
        service: service,
        includeProperties: true,
        addAdditionalPropertiesCallback:
            (DiagnosticsNode node, InspectorSerializationDelegate delegate) {
              return null;
            },
      );
      final defaultDelegate = InspectorSerializationDelegate(
        service: service,
        includeProperties: true,
      );
      expect(node.toJsonMap(emptyDelegate), node.toJsonMap(defaultDelegate));
    });

    testWidgets(
      'debugIsLocalCreationLocation test',
      (WidgetTester tester) async {
        setupDefaultPubRootDirectory(service);

        final GlobalKey key = GlobalKey();

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Container(
              padding: const EdgeInsets.all(8),
              child: Text('target', key: key, textDirection: TextDirection.ltr),
            ),
          ),
        );

        final element = key.currentContext! as Element;

        expect(debugIsLocalCreationLocation(element), isTrue);
        expect(debugIsLocalCreationLocation(element.widget), isTrue);

        // Padding is inside container
        final Finder paddingFinder = find.byType(Padding);

        final Element paddingElement = paddingFinder.evaluate().first;

        expect(debugIsLocalCreationLocation(paddingElement), isFalse);
        expect(debugIsLocalCreationLocation(paddingElement.widget), isFalse);
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets(
      'debugIsWidgetLocalCreation test',
      (WidgetTester tester) async {
        setupDefaultPubRootDirectory(service);

        final GlobalKey key = GlobalKey();

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Container(
              padding: const EdgeInsets.all(8),
              child: Text('target', key: key, textDirection: TextDirection.ltr),
            ),
          ),
        );

        final element = key.currentContext! as Element;
        expect(debugIsWidgetLocalCreation(element.widget), isTrue);

        final Finder paddingFinder = find.byType(Padding);
        final Element paddingElement = paddingFinder.evaluate().first;
        expect(debugIsWidgetLocalCreation(paddingElement.widget), isFalse);
      },
      // [intended] Test requires --track-widget-creation flag.
      skip: !WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    testWidgets(
      'debugIsWidgetLocalCreation false test',
      (WidgetTester tester) async {
        final GlobalKey key = GlobalKey();

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Container(
              padding: const EdgeInsets.all(8),
              child: Text('target', key: key, textDirection: TextDirection.ltr),
            ),
          ),
        );

        final element = key.currentContext! as Element;
        expect(debugIsWidgetLocalCreation(element.widget), isFalse);
      },
      // [intended] Test requires --no-track-widget-creation flag.
      skip: WidgetInspectorService.instance.isWidgetCreationTracked(),
    );

    test('devToolsInspectorUri test', () {
      activeDevToolsServerAddress = 'http://127.0.0.1:9100';
      connectedVmServiceUri = 'http://127.0.0.1:55269/798ay5al_FM=/';
      expect(
        WidgetInspectorService.instance.devToolsInspectorUri('inspector-0'),
        equals(
          'http://127.0.0.1:9100/#/inspector?uri=http%3A%2F%2F127.0.0.1%3A55269%2F798ay5al_FM%3D%2F&inspectorRef=inspector-0',
        ),
      );
    });

    test('DevToolsDeepLinkProperty test', () {
      final node = DevToolsDeepLinkProperty('description of the deep link', 'http://the-deeplink/');
      expect(node.toString(), equals('description of the deep link'));
      expect(node.name, isEmpty);
      expect(node.value, equals('http://the-deeplink/'));
      expect(
        node.toJsonMap(const DiagnosticsSerializationDelegate()),
        equals(<String, dynamic>{
          'description': 'description of the deep link',
          'type': 'DevToolsDeepLinkProperty',
          'name': '',
          'style': 'singleLine',
          'allowNameWrap': true,
          'missingIfNull': false,
          'propertyType': 'String',
          'defaultLevel': 'info',
          'value': 'http://the-deeplink/',
        }),
      );
    });
  }

  static String generateTestPubRootDirectory(TestWidgetInspectorService service) {
    final Map<String, Object?> jsonObject = const SizedBox().toDiagnosticsNode().toJsonMap(
      InspectorSerializationDelegate(service: service),
    );
    final creationLocation = jsonObject['creationLocation']! as Map<String, Object?>;
    expect(creationLocation, isNotNull);
    final file = creationLocation['file']! as String;
    expect(file, endsWith('widget_inspector_test.dart'));
    final List<String> segments = Uri.parse(file).pathSegments;

    // Strip a couple subdirectories away to generate a plausible pub root
    // directory.
    final pubRootTest = '/${segments.take(segments.length - 2).join('/')}';

    return pubRootTest;
  }

  static void setupDefaultPubRootDirectory(TestWidgetInspectorService service) {
    service.resetPubRootDirectories();
    service.addPubRootDirectories(<String>[generateTestPubRootDirectory(service)]);
  }
}

void _addToKnownLocationsMap({
  required Map<int, _CreationLocation> knownLocations,
  required Map<String, Map<String, List<Object?>>> newLocations,
}) {
  newLocations.forEach((String file, Map<String, List<Object?>> entries) {
    final List<int> ids = entries['ids']!.cast<int>();
    final List<int> lines = entries['lines']!.cast<int>();
    final List<int> columns = entries['columns']!.cast<int>();
    final List<String> names = entries['names']!.cast<String>();

    for (var i = 0; i < ids.length; i++) {
      final int id = ids[i];
      knownLocations[id] = _CreationLocation(
        id: id,
        file: file,
        line: lines[i],
        column: columns[i],
        name: names[i],
      );
    }
  });
}

class _InspectorCanvasPainter extends CustomPainter {
  const _InspectorCanvasPainter(this.onPaint);

  final void Function(Canvas, Size) onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint(canvas, size);

  @override
  bool shouldRepaint(_InspectorCanvasPainter oldDelegate) => onPaint != oldDelegate.onPaint;
}

class _RestoreToCountWidget extends LeafRenderObjectWidget {
  const _RestoreToCountWidget({required this.restoreToInitial});

  final bool restoreToInitial;

  @override
  _RenderRestoreToCount createRenderObject(BuildContext context) =>
      _RenderRestoreToCount(restoreToInitial: restoreToInitial);
}

class _RenderRestoreToCount extends RenderBox {
  _RenderRestoreToCount({required this.restoreToInitial});

  final bool restoreToInitial;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.smallest;

  @override
  void paint(PaintingContext context, Offset offset) {
    final Canvas canvas = context.canvas;
    final int saveCount = canvas.getSaveCount();
    final Rect rect = offset & const Size(4, 4);
    canvas.save();
    canvas.translate(4, 0);
    canvas.save();
    canvas.translate(4, 0);
    canvas.restoreToCount(saveCount + 3);
    canvas.drawRect(rect, Paint()..color = const Color(0xFFFF0000));
    canvas.restoreToCount(restoreToInitial ? 0 : saveCount);
    canvas.drawRect(rect, Paint()..color = const Color(0xFF00FF00));
  }
}

extension WidgetInspectorServiceExtension on WidgetInspectorService {
  Future<List<String>> get currentPubRootDirectories async {
    return ((await pubRootDirectories(<String, String>{}))['result'] as List<Object?>)
        .cast<String>();
  }
}
