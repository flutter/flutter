// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Tests for the debug-mode validation of semantics updates sent to the engine.
// See https://github.com/flutter/flutter/issues/198068.

import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/src/semantics/_debug_semantics_update_validator.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const Rect _rect = Rect.fromLTRB(0.0, 0.0, 10.0, 10.0);

SemanticsNode _node() => SemanticsNode()..rect = _rect;

void _setChildren(SemanticsNode parent, List<SemanticsNode> children) {
  parent.updateWith(
    config: SemanticsConfiguration()..isSemanticBoundary = true,
    childrenInInversePaintOrder: children,
  );
}

Widget _traversalParent(Object id) => Semantics(
  container: true,
  traversalParentIdentifier: id,
  child: const SizedBox(width: 50, height: 50, child: Text('parent')),
);

Widget _traversalChild(Object? id) => Semantics(
  container: true,
  traversalChildIdentifier: id,
  child: const SizedBox(width: 50, height: 50, child: Text('child')),
);

Widget _column(List<Widget> children) => Directionality(
  textDirection: TextDirection.ltr,
  child: Column(children: children),
);

/// Creates a node update whose hit-test children default to its traversal
/// children.
DebugSemanticsNodeUpdate _update(
  int id, {
  List<int> children = const <int>[],
  List<int>? hitTestChildren,
  int traversalParent = -1,
}) => DebugSemanticsNodeUpdate(
  id: id,
  childrenInTraversalOrder: Int32List.fromList(children),
  childrenInHitTestOrder: Int32List.fromList(hitTestChildren ?? children),
  traversalParent: traversalParent,
);

void main() {
  group('DebugSemanticsUpdateValidator', () {
    late SemanticsOwner owner;
    late DebugSemanticsUpdateValidator validator;

    setUp(() {
      owner = SemanticsOwner(onSemanticsUpdate: (SemanticsUpdate update) {});
      validator = DebugSemanticsUpdateValidator(owner);
    });

    tearDown(() {
      owner.dispose();
    });

    void expectValid(List<DebugSemanticsNodeUpdate> updates) {
      expect(validator.validate(updates), isNull);
    }

    // Expects exactly the given problems, in order.
    void expectProblems(List<DebugSemanticsNodeUpdate> updates, List<String> problems) {
      final FlutterError? error = validator.validate(updates);
      expect(error, isNotNull);
      expect(
        error!.diagnostics.whereType<ErrorDescription>().map(
          (ErrorDescription description) => description.toString(),
        ),
        problems.map(startsWith).toList(),
      );
    }

    test('accepts well-formed updates', () {
      expectValid(<DebugSemanticsNodeUpdate>[]);
      expectValid(<DebugSemanticsNodeUpdate>[
        _update(0, children: <int>[1, 2]),
        _update(1, children: <int>[3]),
        _update(2, traversalParent: 1),
        _update(3),
      ]);
      // The two child orders may differ, as long as they reach the same nodes.
      expectValid(<DebugSemanticsNodeUpdate>[
        _update(0, children: <int>[1], hitTestChildren: <int>[2, 1]),
        _update(1, children: <int>[3, 2], hitTestChildren: <int>[3]),
        _update(2, traversalParent: 1),
      ]);
      // Node 1 and its descendants are removed.
      expectValid(<DebugSemanticsNodeUpdate>[_update(0)]);
    });

    test('reports a missing root', () {
      expectProblems(
        <DebugSemanticsNodeUpdate>[_update(1)],
        <String>['The root node (id 0) was not included in this update'],
      );
      // The rejected update was never sent, so node 1 is still unknown.
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1]),
        ],
        <String>[
          'Node 0 lists node 1 in its childrenInTraversalOrder, but node 1 was neither',
          'Node 0 lists node 1 in its childrenInHitTestOrder, but node 1 was neither',
        ],
      );
    });

    test('describes the nodes of an update without a root', () {
      final root = SemanticsNode.root(owner: owner)..rect = _rect;
      final SemanticsNode child = _node();
      _setChildren(root, <SemanticsNode>[child]);
      final FlutterError error = validator.validate(<DebugSemanticsNodeUpdate>[_update(child.id)])!;
      expect(error.toString(), contains('Semantics node ${child.id}'));
    });

    test('reports a node that is included twice', () {
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1]),
          _update(1),
          _update(1),
        ],
        <String>['Node 1 was included more than once in the same update.'],
      );
    });

    test('reports an unknown child', () {
      expectValid(<DebugSemanticsNodeUpdate>[
        _update(0, children: <int>[1]),
        _update(1),
      ]);
      expectValid(<DebugSemanticsNodeUpdate>[_update(0)]);
      // Node 1 was dropped by the previous update, so it has to be sent again.
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1]),
        ],
        <String>[
          'Node 0 lists node 1 in its childrenInTraversalOrder, but node 1 was neither',
          'Node 0 lists node 1 in its childrenInHitTestOrder, but node 1 was neither',
        ],
      );
    });

    test('reports a duplicate child', () {
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1, 1], hitTestChildren: <int>[1]),
          _update(1),
        ],
        <String>[
          'Node 0 lists node 1 in its childrenInTraversalOrder, but it was already listed by node 0.',
        ],
      );
    });

    test('reports a node with two parents', () {
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1, 2]),
          _update(1, children: <int>[2], hitTestChildren: <int>[]),
          _update(2),
        ],
        <String>[
          'Node 1 lists node 2 in its childrenInTraversalOrder, but it was already listed by node 0.',
        ],
      );
    });

    test('reports cycles', () {
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1]),
          _update(1, children: <int>[2]),
          _update(2, children: <int>[1], hitTestChildren: <int>[0]),
        ],
        <String>[
          'Node 2 lists node 1 in its childrenInTraversalOrder, but it was already listed by node 0.',
          'Node 2 lists node 0 in its childrenInHitTestOrder, but it is the root node.',
        ],
      );
    });

    test('reports an orphan', () {
      expectProblems(
        <DebugSemanticsNodeUpdate>[_update(0), _update(1)],
        <String>['Node 1 was included in the update but is not reachable from the root.'],
      );
    });

    test('reports an unchanged node that is removed from only one child order', () {
      expectValid(<DebugSemanticsNodeUpdate>[
        _update(0, children: <int>[1, 2]),
        _update(1),
        _update(2),
      ]);
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1], hitTestChildren: <int>[1, 2]),
        ],
        <String>['Node 2 is reachable from the root through childrenInHitTestOrder, but is not'],
      );
      // Embedders dropped node 2, so it has to be sent again.
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1, 2]),
        ],
        <String>[
          'Node 0 lists node 2 in its childrenInTraversalOrder, but node 2 was neither',
          'Node 0 lists node 2 in its childrenInHitTestOrder, but node 2 was neither',
        ],
      );
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1], hitTestChildren: <int>[]),
        ],
        <String>['Node 1 is reachable from the root through childrenInTraversalOrder, but is not'],
      );
    });

    group('reparented nodes', () {
      setUp(() {
        expectValid(<DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1, 2]),
          _update(1, children: <int>[3]),
          _update(2),
          _update(3, children: <int>[4]),
          _update(4, children: <int>[5]),
          _update(5),
        ]);
      });

      test('are accepted when sent with all of their descendants', () {
        expectValid(<DebugSemanticsNodeUpdate>[
          _update(1),
          _update(2, children: <int>[3]),
          _update(3, children: <int>[4]),
          _update(4, children: <int>[5]),
          _update(5),
        ]);
      });

      test('are reported when missing from the update', () {
        expectProblems(
          <DebugSemanticsNodeUpdate>[
            _update(1),
            _update(2, children: <int>[3]),
            _update(4, children: <int>[5]),
            _update(5),
          ],
          <String>['Node 3 moved from parent 1 to parent 2, but node 3 was not included'],
        );
      });

      test('are reported when their descendants are missing from the update', () {
        expectProblems(
          <DebugSemanticsNodeUpdate>[
            _update(1),
            _update(2, children: <int>[3]),
            _update(3, children: <int>[4]),
          ],
          <String>[
            'Node 4 is a descendant of node 3, which moved from parent 1 to parent 2, but node 4',
            'Node 5 is a descendant of node 3, which moved from parent 1 to parent 2, but node 5',
          ],
        );
      });
    });

    test('reports a traversal parent that is not in the tree', () {
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1]),
          _update(1, traversalParent: 7),
        ],
        <String>['Node 1 has traversal parent 7, which is not part of the semantics tree.'],
      );
    });

    test('reports an unchanged node whose traversal parent is removed', () {
      expectValid(<DebugSemanticsNodeUpdate>[
        _update(0, children: <int>[1, 2]),
        _update(1),
        _update(2, traversalParent: 1),
      ]);
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[2]),
        ],
        <String>['Node 2 has traversal parent 1, which is not part of the semantics tree.'],
      );
    });

    test('reports a node that is its own traversal parent', () {
      expectProblems(
        <DebugSemanticsNodeUpdate>[
          _update(0, children: <int>[1]),
          _update(1, traversalParent: 1),
        ],
        <String>['Node 1 is its own traversal parent.'],
      );
    });
  });

  group('well-formed updates are accepted', () {
    test('adding, reordering, reparenting and removing nodes', () {
      final owner = SemanticsOwner(onSemanticsUpdate: (SemanticsUpdate update) {});
      addTearDown(owner.dispose);
      final root = SemanticsNode.root(owner: owner)..rect = _rect;
      final SemanticsNode a = _node();
      final SemanticsNode b = _node();
      final SemanticsNode leaf = _node();

      _setChildren(root, <SemanticsNode>[a, b]);
      _setChildren(a, <SemanticsNode>[leaf]);
      _setChildren(b, <SemanticsNode>[]);
      expect(owner.sendSemanticsUpdate, returnsNormally);

      // Reorder.
      _setChildren(root, <SemanticsNode>[b, a]);
      expect(owner.sendSemanticsUpdate, returnsNormally);

      // Move `leaf` from `a` to `b`.
      _setChildren(b, <SemanticsNode>[leaf]);
      _setChildren(a, <SemanticsNode>[]);
      expect(owner.sendSemanticsUpdate, returnsNormally);

      // Remove a subtree, then add it back.
      _setChildren(root, <SemanticsNode>[a]);
      expect(owner.sendSemanticsUpdate, returnsNormally);
      _setChildren(root, <SemanticsNode>[a, b]);
      expect(owner.sendSemanticsUpdate, returnsNormally);
    });

    test('replacing the root node', () {
      final owner = SemanticsOwner(onSemanticsUpdate: (SemanticsUpdate update) {});
      addTearDown(owner.dispose);
      final oldRoot = SemanticsNode.root(owner: owner)..rect = _rect;
      _setChildren(oldRoot, <SemanticsNode>[_node()]);
      expect(owner.sendSemanticsUpdate, returnsNormally);

      final newRoot = SemanticsNode.root(owner: owner)..rect = _rect;
      _setChildren(newRoot, <SemanticsNode>[_node()]);
      expect(newRoot.id, 0);
      expect(oldRoot.attached, isFalse);
      expect(owner.rootSemanticsNode, newRoot);
      expect(owner.sendSemanticsUpdate, returnsNormally);
    });

    testWidgets('traversal children follow their traversal parent', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(_column(<Widget>[_traversalParent('x'), _traversalChild('x')]));
      // Removing the traversal parent drops its traversal child.
      await tester.pumpWidget(_column(<Widget>[_traversalChild('x')]));
      await tester.pumpWidget(_column(<Widget>[_traversalParent('x'), _traversalChild('x')]));
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('opening and closing a menu', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final controller = MenuController();
      final entry = OverlayEntry(
        builder: (BuildContext context) => RawMenuAnchor(
          controller: controller,
          overlayBuilder: (BuildContext context, RawMenuOverlayInfo info) =>
              Semantics(container: true, child: const Text('Item')),
          child: const Text('anchor'),
        ),
      );
      addTearDown(() {
        entry.remove();
        entry.dispose();
      });
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(initialEntries: <OverlayEntry>[entry]),
        ),
      );
      for (var i = 0; i < 2; i += 1) {
        controller.open();
        await tester.pump();
        expect(find.text('Item'), findsOneWidget);
        controller.close();
        await tester.pump();
        expect(find.text('Item'), findsNothing);
      }
      expect(tester.takeException(), isNull);
      handle.dispose();
    });
  });

  // The cases below are framework bugs that the validation surfaces. They
  // document the current behavior and should be updated to expect no
  // exception once the underlying bugs are fixed. They do not occur on web,
  // where traversal children are not grafted in childrenInTraversalOrder.
  group('malformed updates are reported', () {
    testWidgets('a traversal child that switches traversal parents', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _column(<Widget>[_traversalParent('x'), _traversalParent('y'), _traversalChild('x')]),
      );
      await tester.pumpWidget(
        _column(<Widget>[_traversalParent('x'), _traversalParent('y'), _traversalChild('y')]),
      );
      // The old traversal parent is not resent, so the engine still believes
      // it owns the traversal child.
      final Object? exception = tester.takeException();
      expect(exception, isFlutterError);
      expect(
        exception.toString(),
        allOf(
          contains('The framework is about to send a malformed semantics update to the engine.'),
          contains('A node must appear exactly once in the tree'),
        ),
      );
      handle.dispose();
    });

    testWidgets('a traversal child that becomes a regular child', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(_column(<Widget>[_traversalParent('x'), _traversalChild('x')]));
      await tester.pumpWidget(_column(<Widget>[_traversalParent('x'), _traversalChild(null)]));
      // The old traversal parent is not resent, so it still lists the node
      // that is now a child of the root.
      final Object? exception = tester.takeException();
      expect(exception, isFlutterError);
      expect(exception.toString(), contains('A node must appear exactly once in the tree'));
      handle.dispose();
    });

    testWidgets('a traversal parent merged into an ancestor', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _column(<Widget>[
          MergeSemantics(child: Column(children: <Widget>[const Text('m'), _traversalParent('x')])),
          _traversalChild('x'),
        ]),
      );
      final Object? exception = tester.takeException();
      expect(exception, isFlutterError);
      expect(
        exception.toString(),
        allOf(contains('is not reachable from the root'), contains('which is not part of')),
      );
      handle.dispose();
    });
  }, skip: kIsWeb); // [intended] traversal children are not grafted on web.
}
