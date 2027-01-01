// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// This file is run as part of a reduced test set in CI on Mac and Windows
// machines.
@Tags(<String>['reduced-test-set'])
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editable_text_tester.dart';
import 'semantics_tester.dart';

const Color _debugRowDecorationColor = Color(0xFF00FF00);

class TestStatefulWidget extends StatefulWidget {
  const TestStatefulWidget({super.key});

  @override
  TestStatefulWidgetState createState() => TestStatefulWidgetState();
}

class TestStatefulWidgetState extends State<TestStatefulWidget> {
  @override
  Widget build(BuildContext context) => Container();
}

class TestChildWidget extends StatefulWidget {
  const TestChildWidget({super.key});

  @override
  TestChildState createState() => TestChildState();
}

class TestChildState extends State<TestChildWidget> {
  bool toggle = true;

  void toggleMe() {
    setState(() {
      toggle = !toggle;
    });
  }

  @override
  Widget build(BuildContext context) => toggle ? const SizedBox() : const Text('CRASHHH');
}

void main() {
  testWidgets('Table widget - empty', (WidgetTester tester) async {
    await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: Table()));
  });

  testWidgets('Table widget - control test', (WidgetTester tester) async {
    Future<void> run(TextDirection textDirection) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: textDirection,
          child: Table(
            children: const <TableRow>[
              TableRow(children: <Widget>[Text('AAAAAA'), Text('B'), Text('C')]),
              TableRow(children: <Widget>[Text('D'), Text('EEE'), Text('F')]),
              TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
            ],
          ),
        ),
      );
      final RenderBox boxA = tester.renderObject(find.text('AAAAAA'));
      final RenderBox boxD = tester.renderObject(find.text('D'));
      final RenderBox boxG = tester.renderObject(find.text('G'));
      final RenderBox boxB = tester.renderObject(find.text('B'));
      expect(boxA.size, equals(boxD.size));
      expect(boxA.size, equals(boxG.size));
      expect(boxA.size, equals(boxB.size));
    }

    await run(TextDirection.ltr);
    await tester.pumpWidget(Container());
    await run(TextDirection.rtl);
  });

  testWidgets('Table widget calculate depth', (WidgetTester tester) async {
    final outerTable = UniqueKey();
    final innerTable = UniqueKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          key: outerTable,
          children: <TableRow>[
            TableRow(
              children: <Widget>[
                Table(
                  key: innerTable,
                  children: const <TableRow>[
                    TableRow(children: <Widget>[Text('AAAAAA'), Text('B'), Text('C')]),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
    final RenderObject outerTableRenderObject = tester.renderObject(find.byKey(outerTable));
    final RenderObject innerTableRenderObject = tester.renderObject(find.byKey(innerTable));
    final RenderObject textRenderObject = tester.renderObject(find.text('AAAAAA'));
    expect(outerTableRenderObject.depth + 1, innerTableRenderObject.depth);
    expect(innerTableRenderObject.depth + 1, textRenderObject.depth);
  });

  testWidgets('Table widget can be detached and re-attached', (WidgetTester tester) async {
    final Widget table = Table(
      key: GlobalKey(),
      children: const <TableRow>[
        TableRow(
          decoration: BoxDecoration(color: _debugRowDecorationColor),
          children: <Widget>[Placeholder()],
        ),
      ],
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: table),
      ),
    );
    // Move table to a different location to simulate detaching and re-attaching effect.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: Center(child: table)),
      ),
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('Table widget - column offset (LTR)', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: Table(
            columnWidths: const <int, TableColumnWidth>{
              0: FixedColumnWidth(100.0),
              1: FixedColumnWidth(110.0),
              2: FixedColumnWidth(125.0),
            },
            defaultColumnWidth: const FixedColumnWidth(333.0),
            children: const <TableRow>[
              TableRow(children: <Widget>[Text('A1'), Text('B1'), Text('C1')]),
              TableRow(children: <Widget>[Text('A2'), Text('B2'), Text('C2')]),
              TableRow(children: <Widget>[Text('A3'), Text('B3'), Text('C3')]),
            ],
          ),
        ),
      ),
    );

    final Rect table = tester.getRect(find.byType(Table));
    final Rect a1 = tester.getRect(find.text('A1'));
    final Rect a2 = tester.getRect(find.text('A2'));
    final Rect a3 = tester.getRect(find.text('A3'));
    final Rect b1 = tester.getRect(find.text('B1'));
    final Rect b2 = tester.getRect(find.text('B2'));
    final Rect b3 = tester.getRect(find.text('B3'));
    final Rect c1 = tester.getRect(find.text('C1'));
    final Rect c2 = tester.getRect(find.text('C2'));
    final Rect c3 = tester.getRect(find.text('C3'));

    expect(a1.width, equals(100.0));
    expect(a2.width, equals(100.0));
    expect(a3.width, equals(100.0));
    expect(b1.width, equals(110.0));
    expect(b2.width, equals(110.0));
    expect(b3.width, equals(110.0));
    expect(c1.width, equals(125.0));
    expect(c2.width, equals(125.0));
    expect(c3.width, equals(125.0));

    expect(table.width, equals(335.0));

    expect(a1.left, equals(table.left));
    expect(a2.left, equals(a1.left));
    expect(a3.left, equals(a1.left));

    expect(b1.left, equals(table.left + a1.width));
    expect(b2.left, equals(b1.left));
    expect(b3.left, equals(b1.left));

    expect(c1.left, equals(table.left + a1.width + b1.width));
    expect(c2.left, equals(c1.left));
    expect(c3.left, equals(c1.left));
  });

  testWidgets('Table widget - column offset (RTL)', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.rtl,
        child: Center(
          child: Table(
            columnWidths: const <int, TableColumnWidth>{
              0: FixedColumnWidth(100.0),
              1: FixedColumnWidth(110.0),
              2: FixedColumnWidth(125.0),
            },
            defaultColumnWidth: const FixedColumnWidth(333.0),
            children: const <TableRow>[
              TableRow(children: <Widget>[Text('A1'), Text('B1'), Text('C1')]),
              TableRow(children: <Widget>[Text('A2'), Text('B2'), Text('C2')]),
              TableRow(children: <Widget>[Text('A3'), Text('B3'), Text('C3')]),
            ],
          ),
        ),
      ),
    );

    final Rect table = tester.getRect(find.byType(Table));
    final Rect a1 = tester.getRect(find.text('A1'));
    final Rect a2 = tester.getRect(find.text('A2'));
    final Rect a3 = tester.getRect(find.text('A3'));
    final Rect b1 = tester.getRect(find.text('B1'));
    final Rect b2 = tester.getRect(find.text('B2'));
    final Rect b3 = tester.getRect(find.text('B3'));
    final Rect c1 = tester.getRect(find.text('C1'));
    final Rect c2 = tester.getRect(find.text('C2'));
    final Rect c3 = tester.getRect(find.text('C3'));

    expect(a1.width, equals(100.0));
    expect(a2.width, equals(100.0));
    expect(a3.width, equals(100.0));
    expect(b1.width, equals(110.0));
    expect(b2.width, equals(110.0));
    expect(b3.width, equals(110.0));
    expect(c1.width, equals(125.0));
    expect(c2.width, equals(125.0));
    expect(c3.width, equals(125.0));

    expect(table.width, equals(335.0));

    expect(a1.right, equals(table.right));
    expect(a2.right, equals(a1.right));
    expect(a3.right, equals(a1.right));

    expect(b1.right, equals(table.right - a1.width));
    expect(b2.right, equals(b1.right));
    expect(b3.right, equals(b1.right));

    expect(c1.right, equals(table.right - a1.width - b1.width));
    expect(c2.right, equals(c1.right));
    expect(c3.right, equals(c1.right));
  });

  testWidgets('Table border - smoke test', (WidgetTester tester) async {
    Future<void> run(TextDirection textDirection) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: textDirection,
          child: Table(
            border: TableBorder.all(),
            children: const <TableRow>[
              TableRow(children: <Widget>[Text('AAAAAA'), Text('B'), Text('C')]),
              TableRow(children: <Widget>[Text('D'), Text('EEE'), Text('F')]),
              TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
            ],
          ),
        ),
      );
    }

    await run(TextDirection.ltr);
    await tester.pumpWidget(Container());
    await run(TextDirection.rtl);
  });

  testWidgets('Table widget - changing table dimensions', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: const <TableRow>[
            TableRow(children: <Widget>[Text('A'), Text('B'), Text('C')]),
            TableRow(children: <Widget>[Text('D'), Text('E'), Text('F')]),
            TableRow(children: <Widget>[Text('G'), Text('H'), Text('I')]),
          ],
        ),
      ),
    );
    final RenderBox boxA1 = tester.renderObject(find.text('A'));
    final RenderBox boxG1 = tester.renderObject(find.text('G'));
    expect(boxA1, isNotNull);
    expect(boxG1, isNotNull);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: const <TableRow>[
            TableRow(children: <Widget>[Text('a'), Text('b'), Text('c'), Text('d')]),
            TableRow(children: <Widget>[Text('e'), Text('f'), Text('g'), Text('h')]),
          ],
        ),
      ),
    );
    final RenderBox boxA2 = tester.renderObject(find.text('a'));
    final RenderBox boxG2 = tester.renderObject(find.text('g'));
    expect(boxA2, isNotNull);
    expect(boxG2, isNotNull);
    expect(boxA1, equals(boxA2));
    expect(boxG1, isNot(equals(boxG2)));
  });

  testWidgets('Really small deficit double precision error', (WidgetTester tester) async {
    // Regression test for https://github.com/flutter/flutter/issues/27083
    const cell = SizedBox(width: 16, height: 16);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: const <TableRow>[
            TableRow(children: <Widget>[cell, cell, cell, cell, cell, cell]),
            TableRow(children: <Widget>[cell, cell, cell, cell, cell, cell]),
          ],
        ),
      ),
    );
    // If the above bug is present this test will never terminate.
  });

  testWidgets('Calculating flex columns with small width deficit', (WidgetTester tester) async {
    const cell = SizedBox(width: 1, height: 1);
    // If the error is present, pumpWidget() will fail due to an unsatisfied
    // assertion during the layout phase.
    await tester.pumpWidget(
      ConstrainedBox(
        constraints: BoxConstraints.tight(const Size(600, 800)),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            columnWidths: const <int, TableColumnWidth>{
              0: FlexColumnWidth(),
              1: FlexColumnWidth(0.123),
              2: FlexColumnWidth(0.123),
              3: FlexColumnWidth(0.123),
              4: FlexColumnWidth(0.123),
              5: FlexColumnWidth(0.123),
              6: FlexColumnWidth(0.123),
            },
            children: <TableRow>[
              TableRow(children: List<Widget>.filled(7, cell)),
              TableRow(children: List<Widget>.filled(7, cell)),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), null);
  });

  testWidgets('Table widget - repump test', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: const <TableRow>[
            TableRow(children: <Widget>[Text('AAAAAA'), Text('B'), Text('C')]),
            TableRow(children: <Widget>[Text('D'), Text('EEE'), Text('F')]),
            TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
          ],
        ),
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: const <TableRow>[
            TableRow(children: <Widget>[Text('AAA'), Text('B'), Text('C')]),
            TableRow(children: <Widget>[Text('D'), Text('E'), Text('FFFFFF')]),
            TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
          ],
        ),
      ),
    );
    final RenderBox boxA = tester.renderObject(find.text('AAA'));
    final RenderBox boxD = tester.renderObject(find.text('D'));
    final RenderBox boxG = tester.renderObject(find.text('G'));
    final RenderBox boxB = tester.renderObject(find.text('B'));
    expect(boxA.size, equals(boxD.size));
    expect(boxA.size, equals(boxG.size));
    expect(boxA.size, equals(boxB.size));
  });

  testWidgets('Table widget - intrinsic sizing test', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          children: const <TableRow>[
            TableRow(children: <Widget>[Text('AAA'), Text('B'), Text('C')]),
            TableRow(children: <Widget>[Text('D'), Text('E'), Text('FFFFFF')]),
            TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
          ],
        ),
      ),
    );
    final RenderBox boxA = tester.renderObject(find.text('AAA'));
    final RenderBox boxD = tester.renderObject(find.text('D'));
    final RenderBox boxG = tester.renderObject(find.text('G'));
    final RenderBox boxB = tester.renderObject(find.text('B'));
    expect(boxA.size, equals(boxD.size));
    expect(boxA.size, equals(boxG.size));
    expect(boxA.size.width, greaterThan(boxB.size.width));
    expect(boxA.size.height, equals(boxB.size.height));
  });

  testWidgets('Table widget - intrinsic sizing test, resizing', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          children: const <TableRow>[
            TableRow(children: <Widget>[Text('AAAAAA'), Text('B'), Text('C')]),
            TableRow(children: <Widget>[Text('D'), Text('EEE'), Text('F')]),
            TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
          ],
        ),
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          children: const <TableRow>[
            TableRow(children: <Widget>[Text('A'), Text('B'), Text('C')]),
            TableRow(children: <Widget>[Text('D'), Text('EEE'), Text('F')]),
            TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
          ],
        ),
      ),
    );
    final RenderBox boxA = tester.renderObject(find.text('A'));
    final RenderBox boxD = tester.renderObject(find.text('D'));
    final RenderBox boxG = tester.renderObject(find.text('G'));
    final RenderBox boxB = tester.renderObject(find.text('B'));
    expect(boxA.size, equals(boxD.size));
    expect(boxA.size, equals(boxG.size));
    expect(boxA.size.width, lessThan(boxB.size.width));
    expect(boxA.size.height, equals(boxB.size.height));
  });

  testWidgets('Table widget - intrinsic sizing test, changing column widths', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: const <TableRow>[
            TableRow(children: <Widget>[Text('AAA'), Text('B'), Text('C')]),
            TableRow(children: <Widget>[Text('D'), Text('E'), Text('FFFFFF')]),
            TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
          ],
        ),
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          children: const <TableRow>[
            TableRow(children: <Widget>[Text('AAA'), Text('B'), Text('C')]),
            TableRow(children: <Widget>[Text('D'), Text('E'), Text('FFFFFF')]),
            TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
          ],
        ),
      ),
    );
    final RenderBox boxA = tester.renderObject(find.text('AAA'));
    final RenderBox boxD = tester.renderObject(find.text('D'));
    final RenderBox boxG = tester.renderObject(find.text('G'));
    final RenderBox boxB = tester.renderObject(find.text('B'));
    expect(boxA.size, equals(boxD.size));
    expect(boxA.size, equals(boxG.size));
    expect(boxA.size.width, greaterThan(boxB.size.width));
    expect(boxA.size.height, equals(boxB.size.height));
  });

  testWidgets('Table widget - moving test', (WidgetTester tester) async {
    final contexts = <BuildContext>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: <TableRow>[
            TableRow(
              key: const ValueKey<int>(1),
              children: <Widget>[
                StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) {
                    contexts.add(context);
                    return const Text('A');
                  },
                ),
              ],
            ),
            const TableRow(children: <Widget>[Text('b')]),
          ],
        ),
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: <TableRow>[
            const TableRow(children: <Widget>[Text('b')]),
            TableRow(
              key: const ValueKey<int>(1),
              children: <Widget>[
                StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) {
                    contexts.add(context);
                    return const Text('A');
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
    expect(contexts.length, equals(2));
    expect(contexts[0], equals(contexts[1]));
  });

  testWidgets('Table widget - keyed rows', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: const <TableRow>[
            TableRow(
              key: ValueKey<int>(1),
              children: <Widget>[
                TestStatefulWidget(key: ValueKey<int>(11)),
                TestStatefulWidget(key: ValueKey<int>(12)),
              ],
            ),
            TableRow(
              key: ValueKey<int>(2),
              children: <Widget>[
                TestStatefulWidget(key: ValueKey<int>(21)),
                TestStatefulWidget(key: ValueKey<int>(22)),
              ],
            ),
          ],
        ),
      ),
    );

    final TestStatefulWidgetState state11 = tester.state(find.byKey(const ValueKey<int>(11)));
    final TestStatefulWidgetState state12 = tester.state(find.byKey(const ValueKey<int>(12)));
    final TestStatefulWidgetState state21 = tester.state(find.byKey(const ValueKey<int>(21)));
    final TestStatefulWidgetState state22 = tester.state(find.byKey(const ValueKey<int>(22)));

    expect(state11.mounted, isTrue);
    expect(state12.mounted, isTrue);
    expect(state21.mounted, isTrue);
    expect(state22.mounted, isTrue);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: const <TableRow>[
            TableRow(
              key: ValueKey<int>(2),
              children: <Widget>[
                TestStatefulWidget(key: ValueKey<int>(21)),
                TestStatefulWidget(key: ValueKey<int>(22)),
              ],
            ),
          ],
        ),
      ),
    );

    expect(state11.mounted, isFalse);
    expect(state12.mounted, isFalse);
    expect(state21.mounted, isTrue);
    expect(state22.mounted, isTrue);
  });

  testWidgets('Table widget - global key reparenting', (WidgetTester tester) async {
    final GlobalKey key = GlobalKey();
    final Key tableKey = UniqueKey();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: <Widget>[
            Expanded(
              key: tableKey,
              child: Table(
                children: <TableRow>[
                  TableRow(
                    children: <Widget>[
                      Container(key: const ValueKey<int>(1)),
                      TestStatefulWidget(key: key),
                      Container(key: const ValueKey<int>(2)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    final RenderTable table = tester.renderObject(find.byType(Table));
    expect(table.row(0).length, 3);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: <Widget>[
            Expanded(child: TestStatefulWidget(key: key)),
            Expanded(
              key: tableKey,
              child: Table(
                children: <TableRow>[
                  TableRow(
                    children: <Widget>[
                      Container(key: const ValueKey<int>(1)),
                      Container(key: const ValueKey<int>(2)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    expect(tester.renderObject(find.byType(Table)), equals(table));
    expect(table.row(0).length, 2);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: <Widget>[
            Expanded(
              key: tableKey,
              child: Table(
                children: <TableRow>[
                  TableRow(
                    children: <Widget>[
                      Container(key: const ValueKey<int>(1)),
                      TestStatefulWidget(key: key),
                      Container(key: const ValueKey<int>(2)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    expect(tester.renderObject(find.byType(Table)), equals(table));
    expect(table.row(0).length, 3);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: <Widget>[
            Expanded(
              key: tableKey,
              child: Table(
                children: <TableRow>[
                  TableRow(
                    children: <Widget>[
                      Container(key: const ValueKey<int>(1)),
                      Container(key: const ValueKey<int>(2)),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(child: TestStatefulWidget(key: key)),
          ],
        ),
      ),
    );

    expect(tester.renderObject(find.byType(Table)), equals(table));
    expect(table.row(0).length, 2);
  });

  testWidgets('Table widget diagnostics', (WidgetTester tester) async {
    GlobalKey key0;
    final Widget table = Directionality(
      textDirection: TextDirection.ltr,
      child: Table(
        key: key0 = GlobalKey(),
        defaultColumnWidth: const IntrinsicColumnWidth(),
        children: const <TableRow>[
          TableRow(children: <Widget>[Text('A'), Text('B'), Text('C')]),
          TableRow(children: <Widget>[Text('D'), Text('EEE'), Text('F')]),
          TableRow(children: <Widget>[Text('G'), Text('H'), Text('III')]),
        ],
      ),
    );
    await tester.pumpWidget(table);
    final element = key0.currentContext! as RenderObjectElement;
    expect(element, hasAGoodToStringDeep);
    expect(
      element.toStringDeep(minLevel: DiagnosticLevel.info),
      equalsIgnoringHashCodes(
        'Table-[GlobalKey#00000](dependencies: [Directionality, MediaQuery], renderObject: RenderTable#00000)\n'
        '├Text("A", dependencies: [MediaQuery])\n'
        '│└RichText(softWrap: wrapping at box width, maxLines: unlimited, text: "A", dependencies: [Directionality, MediaQuery], renderObject: RenderParagraph#00000 relayoutBoundary=up1)\n'
        '├Text("B", dependencies: [MediaQuery])\n'
        '│└RichText(softWrap: wrapping at box width, maxLines: unlimited, text: "B", dependencies: [Directionality, MediaQuery], renderObject: RenderParagraph#00000 relayoutBoundary=up1)\n'
        '├Text("C", dependencies: [MediaQuery])\n'
        '│└RichText(softWrap: wrapping at box width, maxLines: unlimited, text: "C", dependencies: [Directionality, MediaQuery], renderObject: RenderParagraph#00000 relayoutBoundary=up1)\n'
        '├Text("D", dependencies: [MediaQuery])\n'
        '│└RichText(softWrap: wrapping at box width, maxLines: unlimited, text: "D", dependencies: [Directionality, MediaQuery], renderObject: RenderParagraph#00000 relayoutBoundary=up1)\n'
        '├Text("EEE", dependencies: [MediaQuery])\n'
        '│└RichText(softWrap: wrapping at box width, maxLines: unlimited, text: "EEE", dependencies: [Directionality, MediaQuery], renderObject: RenderParagraph#00000 relayoutBoundary=up1)\n'
        '├Text("F", dependencies: [MediaQuery])\n'
        '│└RichText(softWrap: wrapping at box width, maxLines: unlimited, text: "F", dependencies: [Directionality, MediaQuery], renderObject: RenderParagraph#00000 relayoutBoundary=up1)\n'
        '├Text("G", dependencies: [MediaQuery])\n'
        '│└RichText(softWrap: wrapping at box width, maxLines: unlimited, text: "G", dependencies: [Directionality, MediaQuery], renderObject: RenderParagraph#00000 relayoutBoundary=up1)\n'
        '├Text("H", dependencies: [MediaQuery])\n'
        '│└RichText(softWrap: wrapping at box width, maxLines: unlimited, text: "H", dependencies: [Directionality, MediaQuery], renderObject: RenderParagraph#00000 relayoutBoundary=up1)\n'
        '└Text("III", dependencies: [MediaQuery])\n'
        ' └RichText(softWrap: wrapping at box width, maxLines: unlimited, text: "III", dependencies: [Directionality, MediaQuery], renderObject: RenderParagraph#00000 relayoutBoundary=up1)\n',
      ),
    );
  });

  // Regression test for https://github.com/flutter/flutter/issues/31473.
  testWidgets(
    'Does not crash if a child RenderObject is replaced by another RenderObject of a different type',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(children: <Widget>[TestChildWidget()]),
            ],
          ),
        ),
      );
      expect(find.text('CRASHHH'), findsNothing);

      final TestChildState state = tester.state(find.byType(TestChildWidget));
      state.toggleMe();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(children: <Widget>[TestChildWidget()]),
            ],
          ),
        ),
      );

      // Should not crash.
      expect(find.text('CRASHHH'), findsOneWidget);
    },
  );

  testWidgets('Table widget - Default textBaseline is null', (WidgetTester tester) async {
    expect(
      () => Table(defaultVerticalAlignment: TableCellVerticalAlignment.baseline),
      throwsA(
        isAssertionError.having(
          (AssertionError error) => error.message,
          'exception message',
          contains('baseline'),
        ),
      ),
    );
  });

  testWidgets('Table widget requires all TableRows to have same number of children', (
    WidgetTester tester,
  ) async {
    FlutterError? error;
    try {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(children: <Widget>[Text('Some Text')]),
              TableRow(),
            ],
          ),
        ),
      );
    } on FlutterError catch (e) {
      error = e;
    } finally {
      expect(error, isNotNull);
      expect(error!.toStringDeep(), contains('Inconsistent number of table cells.'));
    }
  });

  testWidgets('Can replace child with a different RenderObject type', (WidgetTester tester) async {
    // Regression test for https://github.com/flutter/flutter/issues/69395.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: const <TableRow>[
            TableRow(children: <Widget>[TestChildWidget(), TestChildWidget(), TestChildWidget()]),
            TableRow(children: <Widget>[TestChildWidget(), TestChildWidget(), TestChildWidget()]),
          ],
        ),
      ),
    );
    final RenderTable table = tester.renderObject(find.byType(Table));

    expect(find.text('CRASHHH'), findsNothing);
    expect(find.byType(SizedBox), findsNWidgets(3 * 2));
    final Type toBeReplaced = table.column(2).last.runtimeType;

    final TestChildState state = tester.state(find.byType(TestChildWidget).last);
    state.toggleMe();
    await tester.pump();

    expect(find.byType(SizedBox), findsNWidgets(5));
    expect(find.text('CRASHHH'), findsOneWidget);

    // The RenderObject got replaced by a different type.
    expect(table.column(2).last.runtimeType, isNot(toBeReplaced));
  });

  testWidgets('Do not crash if a child that has not been laid out in a previous build is removed', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/60488.
    Widget buildTable(Key key) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Table(
          children: <TableRow>[
            TableRow(
              children: <Widget>[KeyedSubtree(key: key, child: const Text('Hello'))],
            ),
          ],
        ),
      );
    }

    await tester.pumpWidget(
      buildTable(const ValueKey<int>(1)),
      phase: EnginePhase.build, // Children are not laid out!
    );

    await tester.pumpWidget(buildTable(const ValueKey<int>(2)));

    expect(tester.takeException(), isNull);
    expect(find.text('Hello'), findsOneWidget);
  });

  testWidgets('TableRow with no children throws an error message', (WidgetTester tester) async {
    // Regression test for https://github.com/flutter/flutter/issues/119541.
    var result = 'no exception';

    // Test TableRow with children.
    try {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(children: <Widget>[Text('A')]),
            ],
          ),
        ),
      );
    } on FlutterError catch (e) {
      result = e.toString();
    }

    expect(result, 'no exception');

    // Test TableRow with no children.
    try {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(children: const <TableRow>[TableRow()]),
        ),
      );
    } on FlutterError catch (e) {
      result = e.toString();
    }

    expect(
      result,
      'Empty first TableRow.\n'
      'The first TableRow in the table has no cells. '
      'It must contain at least one child widget to define the '
      "table's column count.",
    );
  });

  testWidgets('Set defaultVerticalAlignment to intrinsic height and check their heights', (
    WidgetTester tester,
  ) async {
    final Widget table = Directionality(
      textDirection: TextDirection.ltr,
      child: Table(
        defaultVerticalAlignment: TableCellVerticalAlignment.intrinsicHeight,
        children: const <TableRow>[
          TableRow(
            children: <Widget>[
              SizedBox(height: 100, child: Text('A')),
              SizedBox(height: 200, child: Text('B')),
            ],
          ),
          TableRow(
            children: <Widget>[
              SizedBox(height: 200, child: Text('C')),
              SizedBox(height: 300, child: Text('D')),
            ],
          ),
        ],
      ),
    );

    // load and check if render object was created.
    await tester.pumpWidget(table);
    expect(find.byWidget(table), findsOneWidget);

    final RenderBox boxA = tester.renderObject(find.text('A'));
    final RenderBox boxB = tester.renderObject(find.text('B'));

    // boxA and boxB must be the same height, even though boxB is higher than boxA initially.
    expect(boxA.size.height, equals(boxB.size.height));

    final RenderBox boxC = tester.renderObject(find.text('C'));
    final RenderBox boxD = tester.renderObject(find.text('D'));

    // boxC and boxD must be the same height, even though boxD is higher than boxC initially.
    expect(boxC.size.height, equals(boxD.size.height));

    // boxD (300.0h) should be higher than boxA (200.0h) which has the same height of boxB.
    expect(boxD.size.height, greaterThan(boxA.size.height));
  });

  testWidgets('Table has correct roles in semantics', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Table(
          children: const <TableRow>[
            TableRow(
              children: <Widget>[
                TableCell(child: Text('Data Cell 1')),
                TableCell(child: Text('Data Cell 2')),
              ],
            ),
          ],
        ),
      ),
    );

    final expectedSemantics = TestSemantics.root(
      children: <TestSemantics>[
        TestSemantics(
          textDirection: TextDirection.ltr,
          children: <TestSemantics>[
            TestSemantics(
              children: <TestSemantics>[
                TestSemantics(
                  role: SemanticsRole.table,
                  children: <TestSemantics>[
                    TestSemantics(
                      role: SemanticsRole.row,
                      children: <TestSemantics>[
                        TestSemantics(
                          label: 'Data Cell 1',
                          textDirection: TextDirection.ltr,
                          role: SemanticsRole.cell,
                        ),
                        TestSemantics(
                          label: 'Data Cell 2',
                          textDirection: TextDirection.ltr,
                          role: SemanticsRole.cell,
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ],
    );

    expect(
      semantics,
      hasSemantics(expectedSemantics, ignoreTransform: true, ignoreId: true, ignoreRect: true),
    );

    semantics.dispose();
  });

  testWidgets('Table semantics of cells without TableCell are where the cells are laid out', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/194546.
    final SemanticsHandle handle = tester.ensureSemantics();
    // The second column is wider than the first one, and the second row is
    // taller than the first one.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: Table(
            columnWidths: const <int, TableColumnWidth>{
              0: FixedColumnWidth(36.0),
              1: FixedColumnWidth(72.0),
            },
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  SizedBox(height: 20.0, child: Text('A')),
                  SizedBox(height: 20.0, child: Text('B')),
                ],
              ),
              TableRow(
                children: <Widget>[
                  SizedBox(height: 200.0, child: Text('C')),
                  SizedBox(height: 200.0),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    for (final label in <String>['A', 'B', 'C']) {
      expect(
        rectInTable(tester.getSemantics(find.text(label))),
        tester.getRect(find.text(label)),
        reason: label,
      );
    }

    handle.dispose();
  });

  testWidgets('Table keeps the semantics of a cell that is painted outside of the table', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: Table(
            defaultColumnWidth: const FixedColumnWidth(100.0),
            children: <TableRow>[
              TableRow(
                children: <Widget>[
                  // Scaled around its center, so it starts above and to the
                  // left of the table.
                  Transform.scale(scale: 1.2, child: const Text('Scaled')),
                  const Text('B'),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    final SemanticsNode scaled = tester.getSemantics(find.text('Scaled'));
    final SemanticsNode cellB = tester.getSemantics(find.text('B'));
    // Each of them is in a cell of its own in the only row.
    expect(scaled.parent!.role, SemanticsRole.cell);
    expect(scaled.parent!.indexInParent, 0);
    expect(cellB.parent!.role, SemanticsRole.cell);
    expect(cellB.parent!.indexInParent, 1);
    expect(scaled.parent!.parent!.role, SemanticsRole.row);
    expect(scaled.parent!.parent, same(cellB.parent!.parent));

    handle.dispose();
  });

  testWidgets('Table semantics follow the cells when a row above them changes its height', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    final height = ValueNotifier<double>(40.0);
    addTearDown(height.dispose);
    Widget buildTable({required Widget cell, required bool tight}) {
      Widget table = Table(
        defaultColumnWidth: const FixedColumnWidth(100.0),
        children: <TableRow>[
          TableRow(
            children: <Widget>[
              ValueListenableBuilder<double>(
                valueListenable: height,
                builder: (BuildContext context, double value, Widget? child) {
                  return SizedBox(height: value);
                },
              ),
              const SizedBox.shrink(),
            ],
          ),
          TableRow(children: <Widget>[cell, const SizedBox(height: 20.0)]),
        ],
      );
      if (tight) {
        // A table with tight constraints is a relayout boundary.
        table = SizedBox(width: 200.0, height: 200.0, child: table);
      }
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Align(alignment: Alignment.topLeft, child: table),
      );
    }

    for (final tight in <bool>[false, true]) {
      for (final cell in <Widget>[
        const TableCell(child: SizedBox(height: 20.0, child: Text('B'))),
        const SizedBox(height: 20.0, child: Text('B')),
        // A semantics boundary whose size stays the same keeps its semantics
        // node as it is when it moves.
        Semantics(
          container: true,
          label: 'B',
          textDirection: TextDirection.ltr,
          child: const SizedBox(height: 20.0),
        ),
      ]) {
        height.value = 40.0;
        await tester.pumpWidget(buildTable(cell: cell, tight: tight));
        // Only the first row is built again, so the cell below it moves while
        // its semantics stay the same.
        for (final rowHeight in <double>[0.0, 70.0]) {
          height.value = rowHeight;
          await tester.pump();
          expect(
            rectInTable(tester.getSemantics(find.bySemanticsLabel('B'))),
            tester.getRect(find.bySemanticsLabel('B')),
            reason: 'tight: $tight, ${cell.runtimeType}, row height: $rowHeight',
          );
        }
      }
    }

    handle.dispose();
  });

  testWidgets(
    'Table semantics of a semantics boundary stay in place when the table is laid out again',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      Widget buildTable() {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            // A table with tight constraints is a relayout boundary.
            child: SizedBox(
              width: 200.0,
              height: 200.0,
              child: Table(
                defaultColumnWidth: const FixedColumnWidth(100.0),
                children: <TableRow>[
                  const TableRow(
                    children: <Widget>[
                      SizedBox(height: 50.0, child: Text('Header')),
                      SizedBox(height: 50.0),
                    ],
                  ),
                  TableRow(
                    children: <Widget>[
                      Semantics(
                        container: true,
                        button: true,
                        label: 'Action',
                        child: const SizedBox(width: 100.0, height: 50.0),
                      ),
                      const SizedBox(height: 50.0, child: Text('Row 1')),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildTable());
      final SemanticsNode action = tester.getSemantics(find.bySemanticsLabel('Action'));
      expect(action.parent!.parent!.role, SemanticsRole.row);
      expect(action.parent!.parent!.indexInParent, 1);
      expect(rectInTable(action), const Rect.fromLTRB(0.0, 50.0, 100.0, 100.0));

      // The table is laid out again, while the size and the semantics of the
      // cell stay the same.
      await tester.pumpWidget(buildTable());
      expect(tester.getSemantics(find.bySemanticsLabel('Action')), same(action));
      expect(action.parent!.parent!.role, SemanticsRole.row);
      expect(action.parent!.parent!.indexInParent, 1);
      expect(rectInTable(action), const Rect.fromLTRB(0.0, 50.0, 100.0, 100.0));

      handle.dispose();
    },
  );

  testWidgets('Table semantics stay in the row when the row and the cell padding change together', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    Widget buildTable({required double rowHeight, required double padding, required bool tight}) {
      Widget table = Table(
        defaultColumnWidth: const FixedColumnWidth(100.0),
        children: <TableRow>[
          TableRow(children: <Widget>[SizedBox(height: rowHeight)]),
          TableRow(
            children: <Widget>[
              Padding(
                padding: EdgeInsets.only(top: padding),
                child: const SizedBox(height: 20.0, child: Text('B')),
              ),
            ],
          ),
          const TableRow(children: <Widget>[SizedBox(height: 20.0, child: Text('C'))]),
        ],
      );
      if (tight) {
        // A table with tight constraints is a relayout boundary.
        table = SizedBox(width: 100.0, height: 200.0, child: table);
      }
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Align(alignment: Alignment.topLeft, child: table),
      );
    }

    for (final tight in <bool>[false, true]) {
      await tester.pumpWidget(buildTable(rowHeight: 30.0, padding: 30.0, tight: tight));
      expect(
        rectInTable(tester.getSemantics(find.text('B'))),
        tester.getRect(find.text('B')),
        reason: 'tight: $tight',
      );

      // B ends up where it was in its row before, relative to the table.
      await tester.pumpWidget(buildTable(rowHeight: 20.0, padding: 10.0, tight: tight));
      final SemanticsNode node = tester.getSemantics(find.text('B'));
      expect(node.parent!.parent!.indexInParent, 1, reason: 'tight: $tight');
      expect(rectInTable(node), tester.getRect(find.text('B')), reason: 'tight: $tight');
    }

    handle.dispose();
  });

  testWidgets('Table semantics follow keyed rows that move up', (WidgetTester tester) async {
    // Regression test for https://github.com/flutter/flutter/issues/194545.
    final SemanticsHandle handle = tester.ensureSemantics();
    Widget buildTable(List<String> lines) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: Table(
            defaultColumnWidth: const FixedColumnWidth(100.0),
            children: <TableRow>[
              for (final line in lines)
                TableRow(
                  key: ValueKey<String>(line),
                  children: <Widget>[
                    SizedBox(height: 20.0, child: Text('$line 1')),
                    SizedBox(height: 20.0, child: Text('$line 2')),
                  ],
                ),
            ],
          ),
        ),
      );
    }

    await tester.pumpWidget(buildTable(<String>['a', 'b', 'c']));
    await tester.pumpWidget(buildTable(<String>['b', 'c']));

    for (final label in <String>['b 1', 'b 2', 'c 1', 'c 2']) {
      expect(find.semantics.byLabel(label), findsOne, reason: label);
      expect(
        rectInTable(tester.getSemantics(find.text(label))),
        tester.getRect(find.text(label)),
        reason: label,
      );
    }

    handle.dispose();
  });

  testWidgets('Single-row Table does not crash when a cell child paints below the row bottom', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/177038.
    final semantics = SemanticsTester(tester);

    // OverflowBox lets its child exceed the cell's vertical bounds, so the
    // child's semantic rect extends below the table.
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Table(
          children: const <TableRow>[
            TableRow(
              children: <Widget>[
                SizedBox(
                  height: 20,
                  child: OverflowBox(
                    maxHeight: double.infinity,
                    alignment: Alignment.topLeft,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        SizedBox(height: 10, child: Text('A')),
                        SizedBox(height: 10, child: Text('B')),
                        // This Text's semantic rect top will be >= row's
                        // bottom (20).
                        SizedBox(height: 10, child: Text('C')),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('Table reuse the semantics nodes for cell wrappers', (WidgetTester tester) async {
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Table(
          children: <TableRow>[
            TableRow(children: <Widget>[TestTextField(focusNode: focusNode)]),
          ],
        ),
      ),
    );

    final SemanticsNode textFieldSemanticsNode = find.semantics
        .byFlag(SemanticsFlag.isTextField)
        .evaluate()
        .first;
    final int? cellWrapperId = textFieldSemanticsNode.parent?.id;

    focusNode.requestFocus();
    await tester.pumpAndSettle();

    final SemanticsNode textFieldSemanticsNodeNew = find.semantics
        .byFlag(SemanticsFlag.isTextField)
        .evaluate()
        .first;

    final int? cellWrapperIdAfterUIchanges = textFieldSemanticsNodeNew.parent?.id;
    expect(cellWrapperIdAfterUIchanges, cellWrapperId);
  });

  group('TableCell colSpan and rowSpan tests', () {
    const spannedCellHeight = 50.0;
    const regularCellHeight = 80.0;
    const tableWidth = 300.0;

    testWidgets('TableCell with default colSpan and rowSpan', (WidgetTester tester) async {
      const cell = TableCell(child: Text('Cell'));
      expect(cell.colSpan, equals(1));
      expect(cell.rowSpan, equals(1));
    });

    testWidgets('TableCell with custom colSpan', (WidgetTester tester) async {
      const cell = TableCell(colSpan: 3, child: Text('Cell'));
      expect(cell.colSpan, equals(3));
      expect(cell.rowSpan, equals(1));
    });

    testWidgets('TableCell with custom rowSpan', (WidgetTester tester) async {
      const cell = TableCell(rowSpan: 2, child: Text('Cell'));
      expect(cell.colSpan, equals(1));
      expect(cell.rowSpan, equals(2));
    });

    testWidgets('TableCell with both colSpan and rowSpan', (WidgetTester tester) async {
      const cell = TableCell(colSpan: 2, rowSpan: 3, child: Text('Cell'));
      expect(cell.colSpan, equals(2));
      expect(cell.rowSpan, equals(3));
    });

    testWidgets('TableCell.none has zero colSpan and rowSpan', (WidgetTester tester) async {
      expect(TableCell.none.colSpan, equals(0));
      expect(TableCell.none.rowSpan, equals(0));
    });

    testWidgets('Table with colSpan - basic functionality', (WidgetTester tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(colSpan: 2, child: Text('Spanning Cell')),
                  TableCell.none,
                ],
              ),
              TableRow(children: <Widget>[Text('Cell 1'), Text('Cell 2')]),
            ],
          ),
        ),
      );

      expect(find.text('Spanning Cell'), findsOneWidget);
      expect(find.text('Cell 1'), findsOneWidget);
      expect(find.text('Cell 2'), findsOneWidget);
    });

    testWidgets('Table with rowSpan - basic functionality', (WidgetTester tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(rowSpan: 2, child: Text('Spanning Cell')),
                  Text('Cell 1'),
                ],
              ),
              TableRow(children: <Widget>[TableCell.none, Text('Cell 2')]),
            ],
          ),
        ),
      );

      expect(find.text('Spanning Cell'), findsOneWidget);
      expect(find.text('Cell 1'), findsOneWidget);
      expect(find.text('Cell 2'), findsOneWidget);
    });

    testWidgets('Table with both colSpan and rowSpan', (WidgetTester tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(colSpan: 2, rowSpan: 2, child: Text('Large Cell')),
                  TableCell.none,
                  Text('Right Cell'),
                ],
              ),
              TableRow(children: <Widget>[TableCell.none, TableCell.none, Text('Bottom Right')]),
              TableRow(children: <Widget>[Text('Bottom 1'), Text('Bottom 2'), Text('Bottom 3')]),
            ],
          ),
        ),
      );

      expect(find.text('Large Cell'), findsOneWidget);
      expect(find.text('Right Cell'), findsOneWidget);
      expect(find.text('Bottom Right'), findsOneWidget);
      expect(find.text('Bottom 1'), findsOneWidget);
      expect(find.text('Bottom 2'), findsOneWidget);
      expect(find.text('Bottom 3'), findsOneWidget);
    });

    testWidgets('TableCell colSpan exceeds table columns - throws error', (
      WidgetTester tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? oldHandler = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = oldHandler);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(colSpan: 3, child: Text('Too Wide')),
                  TableCell.none,
                ],
              ),
            ],
          ),
        ),
      );

      expect(errors, isNotEmpty);
      expect(errors.first.exception, isA<FlutterError>());
      expect(errors.first.exception.toString(), contains('Invalid TableCell.colSpan'));
    });

    testWidgets('TableCell rowSpan exceeds table rows - throws error', (WidgetTester tester) async {
      final errors = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? oldHandler = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = oldHandler);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(rowSpan: 3, child: Text('Too Tall')),
                  Text('Cell 1'),
                ],
              ),
              TableRow(children: <Widget>[TableCell.none, Text('Cell 2')]),
            ],
          ),
        ),
      );

      expect(errors, isNotEmpty);
      expect(errors.first.exception, isA<FlutterError>());
      expect(errors.first.exception.toString(), contains('Invalid TableCell.rowSpan'));
    });

    testWidgets('Non-TableCell.none widget in colSpan-covered position - throws error', (
      WidgetTester tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? oldHandler = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = oldHandler);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(colSpan: 2, child: Text('Spanning')),
                  Text('not a placeholder'), // must be TableCell.none
                ],
              ),
            ],
          ),
        ),
      );

      expect(errors, isNotEmpty);
      expect(errors.first.exception.toString(), contains('must be declared as TableCell.none'));
    });

    testWidgets('Non-TableCell.none widget in rowSpan-covered position - throws error', (
      WidgetTester tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? oldHandler = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = oldHandler);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(rowSpan: 2, child: Text('Spanning')),
                  Text('Cell 1'),
                ],
              ),
              TableRow(
                children: <Widget>[
                  Text('not a placeholder'), // must be TableCell.none
                  Text('Cell 2'),
                ],
              ),
            ],
          ),
        ),
      );

      expect(errors, isNotEmpty);
      expect(errors.first.exception.toString(), contains('must be declared as TableCell.none'));
    });

    testWidgets('TableCell.none outside of any span - throws error', (WidgetTester tester) async {
      final errors = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? oldHandler = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = oldHandler);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(children: <Widget>[Text('Cell 1'), Text('Cell 2')]),
              TableRow(
                children: <Widget>[
                  Text('Cell 3'),
                  TableCell.none, // no span covers this slot
                ],
              ),
            ],
          ),
        ),
      );

      expect(errors, isNotEmpty);
      final message = errors.first.exception.toString();
      expect(message, contains('Cell at (1, 1)'));
      expect(message, contains('a TableCell.none must only appear where it is covered by a span'));
    });

    testWidgets('TableCell with colSpan at last column - valid edge case', (
      WidgetTester tester,
    ) async {
      // This should not throw an error as colSpan is exactly at the boundary
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  Text('Cell 1'),
                  TableCell(colSpan: 2, child: Text('Last Two')),
                  TableCell.none,
                ],
              ),
            ],
          ),
        ),
      );

      expect(find.text('Cell 1'), findsOneWidget);
      expect(find.text('Last Two'), findsOneWidget);
    });

    testWidgets('TableCell with rowSpan at last row - valid edge case', (
      WidgetTester tester,
    ) async {
      // This should not throw an error as rowSpan is exactly at the boundary
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  Text('Cell 1'),
                  TableCell(rowSpan: 2, child: Text('Tall Cell')),
                ],
              ),
              TableRow(children: <Widget>[Text('Cell 2'), TableCell.none]),
            ],
          ),
        ),
      );

      expect(find.text('Cell 1'), findsOneWidget);
      expect(find.text('Cell 2'), findsOneWidget);
      expect(find.text('Tall Cell'), findsOneWidget);
    });

    testWidgets('colSpan shares the cell width between IntrinsicColumnWidth columns', (
      WidgetTester tester,
    ) async {
      // Regression test for https://github.com/flutter/flutter/issues/192847.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: IntrinsicWidth(
              child: Table(
                defaultColumnWidth: const IntrinsicColumnWidth(),
                children: const <TableRow>[
                  TableRow(
                    children: <Widget>[
                      TableCell(colSpan: 2, child: SizedBox(width: 300.0, height: 20.0)),
                      TableCell.none,
                    ],
                  ),
                  TableRow(
                    children: <Widget>[
                      SizedBox(width: 50.0, height: 20.0),
                      SizedBox(width: 50.0, height: 20.0),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(tester.getSize(find.byType(Table)), const Size(300.0, 40.0));
    });

    testWidgets('colSpan does not measure a cell over a FlexColumnWidth in a bounded table', (
      WidgetTester tester,
    ) async {
      // A LayoutBuilder does not support intrinsic dimensions.
      for (final columnWidths in const <Map<int, TableColumnWidth>>[
        <int, TableColumnWidth>{0: FlexColumnWidth(), 1: FlexColumnWidth()},
        <int, TableColumnWidth>{0: FlexColumnWidth(), 1: IntrinsicColumnWidth()},
        <int, TableColumnWidth>{0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
        <int, TableColumnWidth>{0: IntrinsicColumnWidth(flex: 1.0), 1: FlexColumnWidth()},
      ]) {
        late double cellWidth;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Table(
              columnWidths: columnWidths,
              children: <TableRow>[
                TableRow(
                  children: <Widget>[
                    TableCell(
                      colSpan: 2,
                      child: LayoutBuilder(
                        builder: (BuildContext context, BoxConstraints constraints) {
                          cellWidth = constraints.maxWidth;
                          return const SizedBox(height: 20.0);
                        },
                      ),
                    ),
                    TableCell.none,
                  ],
                ),
                const TableRow(
                  children: <Widget>[
                    SizedBox(width: 50.0, height: 20.0),
                    SizedBox(width: 50.0, height: 20.0),
                  ],
                ),
              ],
            ),
          ),
        );

        expect(tester.takeException(), isNull, reason: '$columnWidths');
        expect(cellWidth, 800.0, reason: '$columnWidths');
      }
    });

    testWidgets('TableCell colSpan and rowSpan assertions', (WidgetTester tester) async {
      expect(() => TableCell(colSpan: 0, child: Container()), throwsAssertionError);

      expect(() => TableCell(rowSpan: 0, child: Container()), throwsAssertionError);

      expect(() => TableCell(colSpan: -1, child: Container()), throwsAssertionError);

      expect(() => TableCell(rowSpan: -1, child: Container()), throwsAssertionError);
    });

    testWidgets('TableCell parent data contains colSpan and rowSpan', (WidgetTester tester) async {
      const testKey = ValueKey<String>('TestCell');
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(key: testKey, colSpan: 2, rowSpan: 3, child: Text('Test')),
                  TableCell.none,
                ],
              ),
              TableRow(children: <Widget>[TableCell.none, TableCell.none]),
              TableRow(children: <Widget>[TableCell.none, TableCell.none]),
            ],
          ),
        ),
      );

      final RenderTable table = tester.renderObject(find.byType(Table));
      final RenderBox cell = tester.renderObject(find.byKey(testKey));
      expect(cell.parent, same(table));
      final parentData = cell.parentData! as TableCellParentData;
      expect(parentData.colSpan, equals(2));
      expect(parentData.rowSpan, equals(3));

      // The placeholders that the span covers are not in any row or column.
      expect(table.row(0), <RenderBox>[cell]);
      expect(table.row(1), isEmpty);
      expect(table.column(1), isEmpty);

      // They have no span of their own.
      final RenderBox placeholder = tester
          .renderObjectList<RenderBox>(find.byWidget(TableCell.none))
          .first;
      final placeholderParentData = placeholder.parentData! as TableCellParentData;
      expect(placeholderParentData.colSpan, equals(0));
      expect(placeholderParentData.rowSpan, equals(0));
      expect(placeholder.size, Size.zero);
    });

    testWidgets('the widget inspector can select a cell of a table with a span', (
      WidgetTester tester,
    ) async {
      WidgetInspectorService.instance.isSelectMode = true;
      addTearDown(() {
        WidgetInspectorService.instance.isSelectMode = false;
        WidgetInspectorService.instance.selection.clear();
      });
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WidgetInspector(
            exitWidgetSelectionButtonBuilder: null,
            moveExitWidgetSelectionButtonBuilder: null,
            tapBehaviorButtonBuilder: null,
            child: Table(
              children: const <TableRow>[
                TableRow(
                  children: <Widget>[
                    TableCell(colSpan: 2, child: Text('A')),
                    TableCell.none,
                  ],
                ),
              ],
            ),
          ),
        ),
      );

      // The inspector reads the bounds of every child of the table, also of the
      // placeholder.
      await tester.tap(find.text('A'), warnIfMissed: false);
      await tester.pump();

      expect(
        WidgetInspectorService.instance.selection.current,
        tester.renderObject<RenderParagraph>(find.text('A')),
      );
    });

    testWidgets('Table with complex colSpan and rowSpan layout', (WidgetTester tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(colSpan: 2, child: Text('Header')),
                  TableCell.none,
                  Text('Top Right'),
                ],
              ),
              TableRow(
                children: <Widget>[
                  TableCell(rowSpan: 2, child: Text('Left Tall')),
                  Text('Middle'),
                  TableCell(rowSpan: 2, child: Text('Right Tall')),
                ],
              ),
              TableRow(children: <Widget>[TableCell.none, Text('Bottom Middle'), TableCell.none]),
            ],
          ),
        ),
      );

      expect(find.text('Header'), findsOneWidget);
      expect(find.text('Top Right'), findsOneWidget);
      expect(find.text('Left Tall'), findsOneWidget);
      expect(find.text('Middle'), findsOneWidget);
      expect(find.text('Right Tall'), findsOneWidget);
      expect(find.text('Bottom Middle'), findsOneWidget);
    });

    testWidgets('Table with all cells using TableCell.none in spanning area', (
      WidgetTester tester,
    ) async {
      // Test that using TableCell.none correctly maintains table structure
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Table(
            children: const <TableRow>[
              TableRow(
                children: <Widget>[
                  TableCell(colSpan: 3, rowSpan: 2, child: Text('Big Cell')),
                  TableCell.none,
                  TableCell.none,
                ],
              ),
              TableRow(children: <Widget>[TableCell.none, TableCell.none, TableCell.none]),
              TableRow(children: <Widget>[Text('A'), Text('B'), Text('C')]),
            ],
          ),
        ),
      );

      expect(find.text('Big Cell'), findsOneWidget);
      expect(find.text('A'), findsOneWidget);
      expect(find.text('B'), findsOneWidget);
      expect(find.text('C'), findsOneWidget);
    });

    group('TableCellVerticalAlignment works correctly with colSpan and rowSpan', () {
      // Taller than the spanning cells, so Row 0 has a height of its own.
      const row0CellHeight = 70.0;
      const alignmentTableWidth = 400.0;
      const double tableHeight = row0CellHeight + regularCellHeight;

      // Helper to setup the table structure
      // Layout:
      // Row 0: | RowSpan 0-1 | ColSpan 1-2         | Row 0 |
      // Row 1: |             | Reg 1       | Reg 2 |       |
      Widget buildTable({TableCellVerticalAlignment? alignment}) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: alignmentTableWidth,
              child: Table(
                defaultVerticalAlignment: alignment ?? TableCellVerticalAlignment.fill,
                children: const <TableRow>[
                  TableRow(
                    children: <Widget>[
                      TableCell(
                        rowSpan: 2,
                        child: SizedBox(height: spannedCellHeight, child: Text('RowSpan')),
                      ),
                      TableCell(
                        colSpan: 2,
                        child: SizedBox(height: spannedCellHeight, child: Text('ColSpan')),
                      ),
                      TableCell.none,
                      TableCell(
                        verticalAlignment: TableCellVerticalAlignment.top,
                        child: SizedBox(height: row0CellHeight, child: Text('Row0')),
                      ),
                    ],
                  ),
                  TableRow(
                    children: <Widget>[
                      TableCell.none,
                      TableCell(
                        verticalAlignment: TableCellVerticalAlignment.top,
                        child: SizedBox(height: regularCellHeight, child: Text('Reg1')),
                      ),
                      SizedBox(height: regularCellHeight, child: Text('Reg2')),
                      SizedBox.shrink(),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      }

      Future<void> pumpTable(WidgetTester tester, {TableCellVerticalAlignment? alignment}) async {
        await tester.pumpWidget(buildTable(alignment: alignment));
        expect(tester.getSize(find.byType(Table)).height, tableHeight);
      }

      Rect rowSpanRect(WidgetTester tester) => tester.getRect(find.text('RowSpan'));

      Rect colSpanRect(WidgetTester tester) => tester.getRect(find.text('ColSpan'));

      Rect tableRect(WidgetTester tester) => tester.getRect(find.byType(Table));

      testWidgets('Common constraints and dimensions', (WidgetTester tester) async {
        await pumpTable(tester);

        final Rect rowSpan = rowSpanRect(tester);
        final Rect colSpan = colSpanRect(tester);

        expect(rowSpan.width, equals(100.0));
        expect(colSpan.width, equals(200.0));
      });

      testWidgets('Alignment: Fill', (WidgetTester tester) async {
        await pumpTable(tester, alignment: TableCellVerticalAlignment.fill);

        final Rect table = tableRect(tester);
        final Rect rowSpan = rowSpanRect(tester);
        final Rect colSpan = colSpanRect(tester);

        // The cells add no height of their own and fill the rows they cover.
        expect(rowSpan.height, equals(tableHeight));
        expect(colSpan.height, equals(row0CellHeight));
        expect(rowSpan.top, equals(table.top));
        expect(colSpan.top, equals(table.top));
      });

      testWidgets('Alignment: IntrinsicHeight', (WidgetTester tester) async {
        await pumpTable(tester, alignment: TableCellVerticalAlignment.intrinsicHeight);

        final Rect table = tableRect(tester);
        final Rect rowSpan = rowSpanRect(tester);
        final Rect colSpan = colSpanRect(tester);

        // The cells are as tall as the rows they cover. Row 0 is taller than
        // the column-spanning cell, so the cell grows to the height of Row 0.
        expect(colSpan.height, equals(row0CellHeight));
        expect(rowSpan.height, equals(tableHeight));
        expect(rowSpan.top, equals(table.top));
        expect(colSpan.top, equals(table.top));
      });

      testWidgets('Alignment: Top', (WidgetTester tester) async {
        await pumpTable(tester, alignment: TableCellVerticalAlignment.top);

        final Rect table = tableRect(tester);
        final Rect rowSpan = rowSpanRect(tester);
        final Rect colSpan = colSpanRect(tester);

        expect(rowSpan.height, equals(spannedCellHeight));
        expect(colSpan.height, equals(spannedCellHeight));
        expect(rowSpan.top, equals(table.top));
        expect(colSpan.top, equals(table.top));
      });

      testWidgets('Alignment: Middle', (WidgetTester tester) async {
        await pumpTable(tester, alignment: TableCellVerticalAlignment.middle);

        final Rect table = tableRect(tester);
        final Rect rowSpan = rowSpanRect(tester);
        final Rect colSpan = colSpanRect(tester);

        final double expectedRowSpanTop = table.top + (tableHeight - spannedCellHeight) / 2;
        final double expectedColSpanTop = table.top + (row0CellHeight - spannedCellHeight) / 2;

        expect(rowSpan.top, expectedRowSpanTop);
        expect(colSpan.top, expectedColSpanTop);
      });

      testWidgets('Alignment: Bottom', (WidgetTester tester) async {
        await pumpTable(tester, alignment: TableCellVerticalAlignment.bottom);

        final Rect table = tableRect(tester);
        final Rect rowSpan = rowSpanRect(tester);
        final Rect colSpan = colSpanRect(tester);

        final double expectedRowSpanTop = table.top + (tableHeight - spannedCellHeight);
        final double expectedColSpanTop = table.top + (row0CellHeight - spannedCellHeight);

        expect(rowSpan.top, expectedRowSpanTop);
        expect(colSpan.top, expectedColSpanTop);
      });

      testWidgets('Alignment: Baseline', (WidgetTester tester) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: tableWidth,
                child: Table(
                  defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: const <TableRow>[
                    TableRow(
                      children: <Widget>[
                        TableCell(
                          rowSpan: 2,
                          child: Text('RowSpan', style: TextStyle(fontSize: 20)),
                        ),
                        TableCell(
                          colSpan: 2,
                          child: Text('ColSpan', style: TextStyle(fontSize: 40)),
                        ),
                        TableCell.none,
                      ],
                    ),
                    TableRow(
                      children: <Widget>[
                        TableCell.none,
                        Text('Reg1', style: TextStyle(fontSize: 12)),
                        Text('Reg2', style: TextStyle(fontSize: 12)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // The baseline of a text: its top plus the distance from there to its
        // alphabetic baseline.
        double baselineOf(String text) {
          final RenderParagraph paragraph = tester.renderObject(find.text(text));
          return tester.getTopLeft(find.text(text)).dy +
              paragraph.getDryBaseline(paragraph.constraints, TextBaseline.alphabetic)!;
        }

        // Both cells in row 0 should have the same baseline
        expect(baselineOf('RowSpan'), moreOrLessEquals(baselineOf('ColSpan')));

        // Both cells in row 1 should have the same baseline
        expect(baselineOf('Reg1'), moreOrLessEquals(baselineOf('Reg2')));
      });
    });

    group('Table golden tests', () {
      testWidgets('Table with colSpan is displayed correctly', (WidgetTester tester) async {
        await tester.pumpWidget(
          RepaintBoundary(
            child: Center(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  width: 300,
                  child: Table(
                    border: TableBorder.all(),
                    defaultColumnWidth: const FixedColumnWidth(100),
                    children: <TableRow>[
                      TableRow(
                        children: <Widget>[
                          TableCell(
                            colSpan: 2,
                            child: Container(
                              height: 40,
                              color: const Color(0xFF2196F3),
                              alignment: Alignment.center,
                              child: const Text('Spanning 2 cols'),
                            ),
                          ),
                          TableCell.none,
                          Container(
                            height: 40,
                            color: const Color(0xFF4CAF50),
                            alignment: Alignment.center,
                            child: const Text('Col 3'),
                          ),
                        ],
                      ),
                      TableRow(
                        children: <Widget>[
                          Container(
                            height: 40,
                            color: const Color(0xFFFFCDD2),
                            alignment: Alignment.center,
                            child: const Text('R2C1'),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFFEF9A9A),
                            alignment: Alignment.center,
                            child: const Text('R2C2'),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFFE57373),
                            alignment: Alignment.center,
                            child: const Text('R2C3'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await expectLater(find.byType(RepaintBoundary), matchesGoldenFile('table.colSpan.png'));
      });

      testWidgets('Table with rowSpan is displayed correctly', (WidgetTester tester) async {
        await tester.pumpWidget(
          RepaintBoundary(
            child: Center(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  width: 300,
                  child: Table(
                    border: TableBorder.all(),
                    defaultColumnWidth: const FixedColumnWidth(100),
                    children: <TableRow>[
                      TableRow(
                        children: <Widget>[
                          TableCell(
                            rowSpan: 2,
                            child: Container(
                              height: 80,
                              color: const Color(0xFF2196F3),
                              alignment: Alignment.center,
                              child: const Text('Spanning\n2 rows'),
                            ),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFFC8E6C9),
                            alignment: Alignment.center,
                            child: const Text('R1C2'),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFFA5D6A7),
                            alignment: Alignment.center,
                            child: const Text('R1C3'),
                          ),
                        ],
                      ),
                      TableRow(
                        children: <Widget>[
                          TableCell.none,
                          Container(
                            height: 40,
                            color: const Color(0xFFFFCDD2),
                            alignment: Alignment.center,
                            child: const Text('R2C2'),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFFEF9A9A),
                            alignment: Alignment.center,
                            child: const Text('R2C3'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await expectLater(find.byType(RepaintBoundary), matchesGoldenFile('table.rowSpan.png'));
      });

      testWidgets('Table with colSpan and rowSpan combined is displayed correctly', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          RepaintBoundary(
            child: Center(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  width: 300,
                  child: Table(
                    border: TableBorder.all(),
                    defaultColumnWidth: const FixedColumnWidth(100),
                    children: <TableRow>[
                      TableRow(
                        children: <Widget>[
                          TableCell(
                            colSpan: 2,
                            rowSpan: 2,
                            child: Container(
                              height: 80,
                              color: const Color(0xFF2196F3),
                              alignment: Alignment.center,
                              child: const Text('2x2\nCell'),
                            ),
                          ),
                          TableCell.none,
                          Container(
                            height: 40,
                            color: const Color(0xFF4CAF50),
                            alignment: Alignment.center,
                            child: const Text('R1C3'),
                          ),
                        ],
                      ),
                      TableRow(
                        children: <Widget>[
                          TableCell.none,
                          TableCell.none,
                          Container(
                            height: 40,
                            color: const Color(0xFFFF9800),
                            alignment: Alignment.center,
                            child: const Text('R2C3'),
                          ),
                        ],
                      ),
                      TableRow(
                        children: <Widget>[
                          Container(
                            height: 40,
                            color: const Color(0xFFFFCDD2),
                            alignment: Alignment.center,
                            child: const Text('R3C1'),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFFEF9A9A),
                            alignment: Alignment.center,
                            child: const Text('R3C2'),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFFE57373),
                            alignment: Alignment.center,
                            child: const Text('R3C3'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await expectLater(
          find.byType(RepaintBoundary),
          matchesGoldenFile('table.colSpan_rowSpan_combined.png'),
        );
      });

      testWidgets('Table with complex spanning layout is displayed correctly', (
        WidgetTester tester,
      ) async {
        // A more complex table layout similar to what you might see in a real application
        await tester.pumpWidget(
          RepaintBoundary(
            child: Center(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  width: 400,
                  child: Table(
                    border: TableBorder.all(),
                    defaultColumnWidth: const FixedColumnWidth(100),
                    children: <TableRow>[
                      // Header row spanning all columns
                      TableRow(
                        decoration: const BoxDecoration(color: Color(0xFF607D8B)),
                        children: <Widget>[
                          TableCell(
                            colSpan: 4,
                            child: Container(
                              height: 50,
                              alignment: Alignment.center,
                              child: const Text(
                                'Table Header',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFFFFFFFF),
                                ),
                              ),
                            ),
                          ),
                          TableCell.none,
                          TableCell.none,
                          TableCell.none,
                        ],
                      ),
                      // Row with side label spanning multiple rows
                      TableRow(
                        children: <Widget>[
                          TableCell(
                            rowSpan: 2,
                            child: Container(
                              height: 80,
                              color: const Color(0xFFFFC107),
                              alignment: Alignment.center,
                              child: const Text('Label'),
                            ),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFFB3E5FC),
                            alignment: Alignment.center,
                            child: const Text('A'),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFF81D4FA),
                            alignment: Alignment.center,
                            child: const Text('B'),
                          ),
                          Container(
                            height: 40,
                            color: const Color(0xFF4FC3F7),
                            alignment: Alignment.center,
                            child: const Text('C'),
                          ),
                        ],
                      ),
                      TableRow(
                        children: <Widget>[
                          TableCell.none,
                          Container(
                            height: 40,
                            color: const Color(0xFFDCEDC8),
                            alignment: Alignment.center,
                            child: const Text('D'),
                          ),
                          TableCell(
                            colSpan: 2,
                            child: Container(
                              height: 40,
                              color: const Color(0xFFCE93D8),
                              alignment: Alignment.center,
                              child: const Text('E+F'),
                            ),
                          ),
                          TableCell.none,
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await expectLater(
          find.byType(RepaintBoundary),
          matchesGoldenFile('table.complex_spanning.png'),
        );
      });

      testWidgets('Table with spans and a hairline border is displayed correctly', (
        WidgetTester tester,
      ) async {
        Widget cell(String label) {
          return SizedBox(height: 40, child: Center(child: Text(label)));
        }

        await tester.pumpWidget(
          RepaintBoundary(
            child: Center(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  width: 300,
                  child: Table(
                    border: TableBorder.all(width: 0.0),
                    defaultColumnWidth: const FixedColumnWidth(100),
                    children: <TableRow>[
                      TableRow(
                        children: <Widget>[
                          TableCell(colSpan: 2, child: cell('A + B')),
                          TableCell.none,
                          cell('C'),
                        ],
                      ),
                      TableRow(
                        children: <Widget>[
                          cell('D'),
                          cell('E'),
                          TableCell(
                            rowSpan: 2,
                            verticalAlignment: TableCellVerticalAlignment.fill,
                            child: cell('F'),
                          ),
                        ],
                      ),
                      TableRow(children: <Widget>[cell('G'), cell('H'), TableCell.none]),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await expectLater(
          find.byType(RepaintBoundary),
          matchesGoldenFile('table.hairline_border.png'),
        );
      });

      group('Table VerticalAlignment with Spans', () {
        // Taller than the spanning cells, so Row 0 has a height of its own.
        const row0CellHeight = 70.0;
        const alignmentTableWidth = 400.0;

        // Row 0: | RowSpan 0-1 | ColSpan 1-2         | Row 0 |
        // Row 1: |             | Reg 1       | Reg 2 |       |
        Widget buildGoldenTable({required TableCellVerticalAlignment alignment}) {
          return RepaintBoundary(
            child: Center(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  width: alignmentTableWidth,
                  child: Table(
                    border: TableBorder.all(),
                    defaultVerticalAlignment: alignment,
                    children: <TableRow>[
                      TableRow(
                        children: <Widget>[
                          TableCell(
                            rowSpan: 2,
                            child: Container(
                              height: spannedCellHeight,
                              color: const Color(0xFF2196F3),
                              alignment: Alignment.center,
                              child: const Text('RowSpan'),
                            ),
                          ),
                          TableCell(
                            colSpan: 2,
                            child: Container(
                              height: spannedCellHeight,
                              color: const Color(0xFF4CAF50),
                              alignment: Alignment.center,
                              child: const Text('ColSpan'),
                            ),
                          ),
                          TableCell.none,
                          TableCell(
                            verticalAlignment: TableCellVerticalAlignment.top,
                            child: Container(
                              height: row0CellHeight,
                              color: const Color(0xFF9C27B0),
                              alignment: Alignment.center,
                              child: const Text('Row0'),
                            ),
                          ),
                        ],
                      ),
                      TableRow(
                        children: <Widget>[
                          TableCell.none,
                          TableCell(
                            verticalAlignment: TableCellVerticalAlignment.top,
                            child: Container(
                              height: regularCellHeight,
                              color: const Color(0xFFFF9800),
                              alignment: Alignment.center,
                              child: const Text('Reg1'),
                            ),
                          ),
                          Container(
                            height: regularCellHeight,
                            color: const Color(0xFFF44336),
                            alignment: Alignment.center,
                            child: const Text('Reg2'),
                          ),
                          const SizedBox.shrink(),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        testWidgets('Golden: Fill alignment', (WidgetTester tester) async {
          await tester.pumpWidget(buildGoldenTable(alignment: TableCellVerticalAlignment.fill));
          await expectLater(
            find.byType(RepaintBoundary),
            matchesGoldenFile('table.vertical_alignment_fill.png'),
          );
        });

        testWidgets('Golden: Top alignment', (WidgetTester tester) async {
          await tester.pumpWidget(buildGoldenTable(alignment: TableCellVerticalAlignment.top));
          await expectLater(
            find.byType(RepaintBoundary),
            matchesGoldenFile('table.vertical_alignment_top.png'),
          );
        });

        testWidgets('Golden: IntrinsicHeight alignment', (WidgetTester tester) async {
          await tester.pumpWidget(
            buildGoldenTable(alignment: TableCellVerticalAlignment.intrinsicHeight),
          );
          await expectLater(
            find.byType(RepaintBoundary),
            matchesGoldenFile('table.vertical_alignment_intrinsicHeight.png'),
          );
        });

        testWidgets('Golden: Middle alignment', (WidgetTester tester) async {
          await tester.pumpWidget(buildGoldenTable(alignment: TableCellVerticalAlignment.middle));
          await expectLater(
            find.byType(RepaintBoundary),
            matchesGoldenFile('table.vertical_alignment_middle.png'),
          );
        });

        testWidgets('Golden: Bottom alignment', (WidgetTester tester) async {
          await tester.pumpWidget(buildGoldenTable(alignment: TableCellVerticalAlignment.bottom));
          await expectLater(
            find.byType(RepaintBoundary),
            matchesGoldenFile('table.vertical_alignment_bottom.png'),
          );
        });

        testWidgets('Golden: Baseline alignment', (WidgetTester tester) async {
          await tester.pumpWidget(
            RepaintBoundary(
              child: Center(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: SizedBox(
                    width: tableWidth,
                    child: Table(
                      border: TableBorder.all(),
                      defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: const <TableRow>[
                        TableRow(
                          children: <Widget>[
                            TableCell(
                              rowSpan: 2,
                              child: Text('RowSpan', style: TextStyle(fontSize: 20)),
                            ),
                            TableCell(
                              colSpan: 2,
                              child: Text('ColSpan', style: TextStyle(fontSize: 40)),
                            ),
                            TableCell.none,
                          ],
                        ),
                        TableRow(
                          children: <Widget>[
                            TableCell.none,
                            Text('Reg1', style: TextStyle(fontSize: 12)),
                            Text('Reg2', style: TextStyle(fontSize: 12)),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await expectLater(
            find.byType(RepaintBoundary),
            matchesGoldenFile('table.vertical_alignment_baseline.png'),
          );
        });
      });
    });

    group('spanning cells', () {
      // Row 0: | A (colSpan: 2)       | B (rowSpan: 2) |
      // Row 1: | C        | D         |                |
      Widget spanningTable({
        required TextDirection textDirection,
        required Widget a,
        required Widget b,
        required Widget c,
        required Widget d,
      }) {
        return Directionality(
          textDirection: textDirection,
          child: Align(
            alignment: Alignment.topLeft,
            child: Table(
              defaultColumnWidth: const FixedColumnWidth(100.0),
              children: <TableRow>[
                TableRow(
                  children: <Widget>[
                    TableCell(colSpan: 2, child: a),
                    TableCell.none,
                    TableCell(rowSpan: 2, child: b),
                  ],
                ),
                TableRow(children: <Widget>[c, d, TableCell.none]),
              ],
            ),
          ),
        );
      }

      testWidgets('are laid out from the right in RTL', (WidgetTester tester) async {
        await tester.pumpWidget(
          spanningTable(
            textDirection: TextDirection.rtl,
            a: const SizedBox(key: ValueKey<String>('A'), height: 20.0),
            b: const SizedBox(key: ValueKey<String>('B'), height: 40.0),
            c: const SizedBox(key: ValueKey<String>('C'), height: 20.0),
            d: const SizedBox(key: ValueKey<String>('D'), height: 20.0),
          ),
        );

        // Column 0 is the rightmost column, so the colSpan extends to the left
        // and the rowSpan cell in the last column is at the left edge.
        Rect rectOf(String key) => tester.getRect(find.byKey(ValueKey<String>(key)));
        expect(rectOf('A'), const Rect.fromLTWH(100.0, 0.0, 200.0, 20.0));
        expect(rectOf('B'), const Rect.fromLTWH(0.0, 0.0, 100.0, 40.0));
        expect(rectOf('C'), const Rect.fromLTWH(200.0, 20.0, 100.0, 20.0));
        expect(rectOf('D'), const Rect.fromLTWH(100.0, 20.0, 100.0, 20.0));
      });

      testWidgets('are hit across their whole span', (WidgetTester tester) async {
        final tapped = <String>[];
        Widget tappable(String label, double height) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => tapped.add(label),
            child: SizedBox(height: height),
          );
        }

        for (final TextDirection textDirection in TextDirection.values) {
          tapped.clear();
          await tester.pumpWidget(
            spanningTable(
              textDirection: textDirection,
              a: tappable('A', 20.0),
              b: tappable('B', 40.0),
              c: tappable('C', 20.0),
              d: tappable('D', 20.0),
            ),
          );

          // Tap the slot that A covers in row 0 and the slot that B covers in
          // row 1, then D as a regular cell. Only B's column moves in RTL.
          final bColumnCenter = textDirection == TextDirection.rtl ? 50.0 : 250.0;
          await tester.tapAt(const Offset(150.0, 10.0));
          await tester.tapAt(Offset(bColumnCenter, 30.0));
          await tester.tapAt(const Offset(150.0, 30.0));
          expect(tapped, <String>['A', 'B', 'D'], reason: '$textDirection');
        }
      });

      testWidgets('can switch a slot between a cell and a placeholder', (
        WidgetTester tester,
      ) async {
        // When a cell turns into TableCell.none and back, the TableCell in that
        // slot is updated rather than replaced.
        final tapped = <String>[];
        Widget buildTable({required bool spanned}) {
          return Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Table(
                defaultColumnWidth: const FixedColumnWidth(100.0),
                children: <TableRow>[
                  TableRow(
                    children: <Widget>[
                      TableCell(
                        colSpan: spanned ? 2 : 1,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => tapped.add('A'),
                          child: const SizedBox(height: 20.0),
                        ),
                      ),
                      if (spanned)
                        TableCell.none
                      else
                        TableCell(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => tapped.add('B'),
                            child: const SizedBox(height: 20.0),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
        }

        await tester.pumpWidget(buildTable(spanned: false));
        await tester.tapAt(const Offset(150.0, 10.0));

        await tester.pumpWidget(buildTable(spanned: true));
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(150.0, 10.0));

        await tester.pumpWidget(buildTable(spanned: false));
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(150.0, 10.0));

        expect(tapped, <String>['B', 'A', 'B']);
      });

      testWidgets('have semantics nodes that cover their span', (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await tester.pumpWidget(
          spanningTable(
            textDirection: TextDirection.ltr,
            a: const SizedBox(height: 20.0, child: Text('A')),
            b: const SizedBox(height: 40.0, child: Text('B')),
            c: const SizedBox(height: 20.0, child: Text('C')),
            d: const SizedBox(height: 20.0, child: Text('D')),
          ),
        );

        final SemanticsNode a = tester.getSemantics(find.text('A'));
        final SemanticsNode b = tester.getSemantics(find.text('B'));
        expect(a.rect.size, const Size(200.0, 20.0));
        expect(b.rect.size, const Size(100.0, 40.0));
        // Placeholders add no cells, and B keeps the index of its column.
        expect(a.parent!.childrenCount, 2);
        expect(a.indexInParent, 0);
        expect(b.indexInParent, 2);

        handle.dispose();
      });

      testWidgets('have their semantics in the row they start in', (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Table(
                defaultColumnWidth: const FixedColumnWidth(100.0),
                children: const <TableRow>[
                  TableRow(
                    children: <Widget>[
                      TableCell(
                        rowSpan: 2,
                        verticalAlignment: TableCellVerticalAlignment.bottom,
                        child: SizedBox(height: 10.0, child: Text('Span')),
                      ),
                      SizedBox(height: 50.0),
                    ],
                  ),
                  TableRow(children: <Widget>[TableCell.none, SizedBox(height: 50.0)]),
                ],
              ),
            ),
          ),
        );

        // The cell is aligned to the bottom of the second row, but it starts in
        // the first one.
        final SemanticsNode span = tester.getSemantics(find.text('Span'));
        expect(span.parent!.indexInParent, 0);
        expect(rectInTable(span), const Rect.fromLTRB(0.0, 90.0, 100.0, 100.0));

        handle.dispose();
      });

      testWidgets('have semantics that are inside of their row', (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Table(
                defaultColumnWidth: const FixedColumnWidth(100.0),
                children: const <TableRow>[
                  TableRow(
                    children: <Widget>[
                      TableCell(rowSpan: 2, child: SizedBox(height: 100.0, child: Text('Span'))),
                      SizedBox(height: 50.0, child: Text('A')),
                    ],
                  ),
                  TableRow(
                    children: <Widget>[
                      TableCell.none,
                      SizedBox(height: 50.0, child: Text('B')),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

        // The first row reaches down to the end of the span, because some
        // platforms clip a node to the bounds of its parent.
        final SemanticsNode span = tester.getSemantics(find.text('Span'));
        expect(span.parent!.role, SemanticsRole.row);
        expect(span.parent!.rect, const Rect.fromLTRB(0.0, 0.0, 200.0, 100.0));
        expect(rectInTable(span), const Rect.fromLTRB(0.0, 0.0, 100.0, 100.0));

        // The other cell in that row is still only one row tall.
        final SemanticsNode cellA = tester.getSemantics(find.text('A')).parent!;
        expect(cellA.role, SemanticsRole.cell);
        expect(cellA.rect, const Rect.fromLTRB(100.0, 0.0, 200.0, 50.0));

        final SemanticsNode cellB = tester.getSemantics(find.text('B')).parent!;
        expect(cellB.parent!.rect, const Rect.fromLTRB(0.0, 50.0, 200.0, 100.0));

        handle.dispose();
      });

      testWidgets('have their semantics in the row they start in when they overlap in RTL', (
        WidgetTester tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: Align(
              alignment: Alignment.topLeft,
              child: Table(
                defaultColumnWidth: const FixedColumnWidth(100.0),
                children: const <TableRow>[
                  TableRow(
                    children: <Widget>[
                      SizedBox(height: 50.0, child: Text('Cell')),
                      TableCell(rowSpan: 2, child: SizedBox(height: 50.0, child: Text('Span 1'))),
                    ],
                  ),
                  TableRow(
                    children: <Widget>[
                      TableCell(colSpan: 2, child: SizedBox(height: 50.0, child: Text('Span 2'))),
                      TableCell.none,
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

        // In RTL, Span 1 is in the left column and reaches into the second
        // row, where Span 2 starts in the same column.
        final SemanticsNode span1 = tester.getSemantics(find.text('Span 1'));
        final SemanticsNode span2 = tester.getSemantics(find.text('Span 2'));
        expect(span1.parent!.indexInParent, 0);
        expect(rectInTable(span1), const Rect.fromLTRB(0.0, 0.0, 100.0, 50.0));
        expect(span2.parent!.indexInParent, 1);
        expect(rectInTable(span2), const Rect.fromLTRB(0.0, 50.0, 200.0, 100.0));

        handle.dispose();
      });

      testWidgets('have their semantics in the row they start in when they overlap at one place', (
        WidgetTester tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: Align(
              alignment: Alignment.topLeft,
              child: Table(
                defaultColumnWidth: const FixedColumnWidth(100.0),
                children: const <TableRow>[
                  TableRow(
                    children: <Widget>[
                      SizedBox(height: 50.0, child: Text('Cell')),
                      TableCell(
                        rowSpan: 2,
                        verticalAlignment: TableCellVerticalAlignment.bottom,
                        child: SizedBox(height: 50.0, child: Text('Span 1')),
                      ),
                    ],
                  ),
                  TableRow(
                    children: <Widget>[
                      TableCell(colSpan: 2, child: SizedBox(height: 50.0, child: Text('Span 2'))),
                      TableCell.none,
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

        // Span 1 is aligned to the bottom of the second row, so both spans have
        // their top left corner at the same place.
        final SemanticsNode span1 = tester.getSemantics(find.text('Span 1'));
        final SemanticsNode span2 = tester.getSemantics(find.text('Span 2'));
        expect(rectInTable(span1), const Rect.fromLTRB(0.0, 50.0, 100.0, 100.0));
        expect(rectInTable(span2), const Rect.fromLTRB(0.0, 50.0, 200.0, 100.0));
        expect(span1.parent!.role, SemanticsRole.row);
        expect(span1.parent!.indexInParent, 0);
        expect(span2.parent!.role, SemanticsRole.row);
        expect(span2.parent!.indexInParent, 1);

        handle.dispose();
      });

      testWidgets('keep their semantics in their row when an overlapping span is scrolled', (
        WidgetTester tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        final controller = ScrollController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 100.0,
                child: SingleChildScrollView(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  child: Table(
                    defaultColumnWidth: const FixedColumnWidth(100.0),
                    children: const <TableRow>[
                      TableRow(
                        children: <Widget>[
                          SizedBox(height: 50.0, child: Text('Cell')),
                          TableCell(
                            rowSpan: 2,
                            verticalAlignment: TableCellVerticalAlignment.bottom,
                            child: SizedBox(height: 50.0, child: Text('Span 1')),
                          ),
                        ],
                      ),
                      TableRow(
                        children: <Widget>[
                          TableCell(
                            colSpan: 2,
                            child: SizedBox(height: 50.0, child: Text('Span 2')),
                          ),
                          TableCell.none,
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        void expectSpansInTheirRows() {
          final SemanticsNode span1 = tester.getSemantics(find.text('Span 1'));
          final SemanticsNode span2 = tester.getSemantics(find.text('Span 2'));
          expect(span1.parent!.role, SemanticsRole.row);
          expect(span1.parent!.indexInParent, 0);
          expect(span2.parent!.role, SemanticsRole.row);
          expect(span2.parent!.indexInParent, 1);
        }

        controller.jumpTo(99.0);
        await tester.pump();
        expectSpansInTheirRows();
        expect(
          rectInTable(tester.getSemantics(find.text('Span 2'))),
          const Rect.fromLTRB(1.0, 50.0, 101.0, 100.0),
        );

        // Only the left column is visible now, so the visible parts of both
        // spans have the same rect.
        controller.jumpTo(100.0);
        await tester.pump();
        expectSpansInTheirRows();
        for (final text in <String>['Span 1', 'Span 2']) {
          expect(
            rectInTable(tester.getSemantics(find.text(text))),
            const Rect.fromLTRB(0.0, 50.0, 100.0, 100.0),
          );
        }

        controller.jumpTo(99.0);
        await tester.pump();
        expectSpansInTheirRows();

        handle.dispose();
      });

      testWidgets('keep their semantics when they start in a column without width', (
        WidgetTester tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Table(
                columnWidths: const <int, TableColumnWidth>{
                  0: FixedColumnWidth(0.0),
                  1: FixedColumnWidth(100.0),
                },
                children: const <TableRow>[
                  TableRow(
                    children: <Widget>[
                      TableCell(colSpan: 2, child: SizedBox(height: 50.0, child: Text('Span'))),
                      TableCell.none,
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

        final SemanticsNode span = tester.getSemantics(find.text('Span'));
        expect(span.attached, isTrue);
        expect(span.parent!.role, SemanticsRole.row);
        expect(span.indexInParent, 0);
        expect(rectInTable(span), const Rect.fromLTRB(0.0, 0.0, 100.0, 50.0));

        handle.dispose();
      });

      testWidgets('keep a row whose only cell spans several rows', (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Table(
                defaultColumnWidth: const FixedColumnWidth(100.0),
                children: const <TableRow>[
                  TableRow(
                    children: <Widget>[
                      TableCell(rowSpan: 2, child: SizedBox(height: 40.0, child: Text('Span'))),
                      SizedBox.shrink(),
                    ],
                  ),
                  TableRow(
                    children: <Widget>[
                      TableCell.none,
                      SizedBox(height: 40.0, child: Text('B')),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

        // The first row has no height of its own, because the cell that spans
        // both rows adds its height to the second one.
        final SemanticsNode span = tester.getSemantics(find.text('Span'));
        expect(span.parent?.indexInParent, 0);
        expect(span.parent!.rect.height, 40.0);
        expect(rectInTable(span), const Rect.fromLTRB(0.0, 0.0, 100.0, 40.0));

        handle.dispose();
      });

      testWidgets('have semantics that follow a cell into another row', (
        WidgetTester tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        Widget buildTable({required bool swapped}) {
          final rows = <TableRow>[
            const TableRow(
              key: ValueKey<String>('A'),
              children: <Widget>[
                TableCell(child: SizedBox(height: 20.0, child: Text('A'))),
                SizedBox(height: 20.0),
              ],
            ),
            const TableRow(
              key: ValueKey<String>('B'),
              children: <Widget>[
                TableCell(child: SizedBox(height: 40.0, child: Text('B'))),
                SizedBox(height: 40.0),
              ],
            ),
          ];
          return Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Table(
                defaultColumnWidth: const FixedColumnWidth(100.0),
                children: swapped ? rows.reversed.toList() : rows,
              ),
            ),
          );
        }

        await tester.pumpWidget(buildTable(swapped: false));
        final SemanticsNode a = tester.getSemantics(find.text('A'));
        expect(a.parent!.indexInParent, 0);

        // The rows have keys, so the cell and its semantics node move along
        // with the row.
        await tester.pumpWidget(buildTable(swapped: true));
        expect(tester.getSemantics(find.text('A')), same(a));
        expect(a.parent!.indexInParent, 1);
        expect(rectInTable(a), const Rect.fromLTRB(0.0, 40.0, 100.0, 60.0));

        handle.dispose();
      });

      testWidgets('keep the position of their semantics when another cell changes', (
        WidgetTester tester,
      ) async {
        // A cell whose semantics are not rebuilt keeps its transform in the
        // table, and the table must still place it in the right row.
        final SemanticsHandle handle = tester.ensureSemantics();
        final label = ValueNotifier<String>('first');
        addTearDown(label.dispose);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Table(
                defaultColumnWidth: const FixedColumnWidth(100.0),
                children: <TableRow>[
                  TableRow(
                    children: <Widget>[
                      const SizedBox(height: 40.0),
                      ValueListenableBuilder<String>(
                        valueListenable: label,
                        builder: (BuildContext context, String value, Widget? child) {
                          return Semantics(label: value, child: child);
                        },
                        child: const SizedBox(height: 40.0),
                      ),
                    ],
                  ),
                  const TableRow(
                    children: <Widget>[
                      TableCell(
                        rowSpan: 2,
                        verticalAlignment: TableCellVerticalAlignment.fill,
                        child: Text('Span'),
                      ),
                      SizedBox(height: 50.0),
                    ],
                  ),
                  const TableRow(children: <Widget>[TableCell.none, SizedBox(height: 50.0)]),
                ],
              ),
            ),
          ),
        );
        final SemanticsNode span = tester.getSemantics(find.text('Span'));
        expect(rectInTable(span), const Rect.fromLTRB(0.0, 40.0, 100.0, 140.0));

        // Only the semantics of the other cell change, so the table is not laid
        // out again and the semantics of the spanning cell are not rebuilt.
        label.value = 'second';
        await tester.pump();
        expect(find.bySemanticsLabel('second'), findsOneWidget);
        expect(tester.getSemantics(find.text('Span')), same(span));
        expect(rectInTable(span), const Rect.fromLTRB(0.0, 40.0, 100.0, 140.0));

        handle.dispose();
      });
    });
  });

  testWidgets('Table does not crash at zero area', (WidgetTester tester) async {
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Center(
          child: SizedBox.shrink(
            child: Table(
              children: const <TableRow>[
                TableRow(children: <Widget>[Placeholder()]),
              ],
            ),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(Table)), Size.zero);
  });
}

// The rect of `node` in the coordinates of the table that it is in.
Rect rectInTable(SemanticsNode node) {
  Rect rect = node.rect;
  for (
    SemanticsNode? current = node;
    current != null && current.role != SemanticsRole.table;
    current = current.parent
  ) {
    if (current.transform != null) {
      rect = MatrixUtils.transformRect(current.transform!, rect);
    }
  }
  return rect;
}
