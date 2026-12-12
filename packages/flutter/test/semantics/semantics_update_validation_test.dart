// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Tests for the debug-mode validation of semantics updates sent to the engine.
// See https://github.com/flutter/flutter/issues/198068.

import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

void main() {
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
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MenuAnchor(
              controller: controller,
              menuChildren: <Widget>[MenuItemButton(onPressed: () {}, child: const Text('Item'))],
              child: const Text('anchor'),
            ),
          ),
        ),
      );
      for (var i = 0; i < 2; i += 1) {
        controller.open();
        await tester.pumpAndSettle();
        controller.close();
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      handle.dispose();
    });
  });

  // The cases below are framework bugs that the validation surfaces. They
  // document the current behavior and should be updated to expect no
  // exception once the underlying bugs are fixed.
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
  });
}
