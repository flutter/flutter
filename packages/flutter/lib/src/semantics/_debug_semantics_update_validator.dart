// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';

import 'semantics.dart';

/// The parts of a single node update that describe the shape of the semantics
/// tree, recorded in debug mode so the update can be validated before it is
/// sent to the engine.
@internal
class DebugSemanticsNodeUpdate {
  /// Creates a record of a node update.
  const DebugSemanticsNodeUpdate({
    required this.id,
    required this.childrenInTraversalOrder,
    required this.childrenInHitTestOrder,
    required this.traversalParent,
  });

  /// The id of the updated node.
  final int id;

  /// The ids of the node's children, in traversal order.
  final Int32List childrenInTraversalOrder;

  /// The ids of the node's children, in hit-test order.
  final Int32List childrenInHitTestOrder;

  /// The id of the node's traversal parent, or -1 if it has none.
  final int traversalParent;
}

/// Validates, in debug mode, that the semantics updates a [SemanticsOwner]
/// sends to the engine are well-formed.
///
/// Embedders apply semantics updates incrementally: an update only contains
/// the nodes that changed, and the embedder merges it into the tree it built
/// from earlier updates. If an update describes a malformed tree, embedders
/// end up out of sync with the framework, which can crash or freeze
/// assistive technologies in ways that are hard to debug.
///
/// To catch these bugs early, this class mirrors the tree the engine has
/// received so far and checks that each update, once merged into it:
///
///  * contains the root node (id 0) in the first update,
///  * only references children that are in the update or were sent before,
///  * forms a tree in both [SemanticsNode] child orders: no node is listed
///    twice, has two parents, or is part of a cycle,
///  * reaches the same nodes from the root in both child orders,
///  * leaves no node that was sent in the update unreachable from the root
///    (an orphan),
///  * includes every node that moved to a new parent, along with all of its
///    descendants, and
///  * leaves no node with a traversal parent that is itself or that is not in
///    the tree.
@internal
class DebugSemanticsUpdateValidator {
  /// Creates a validator for the updates sent by [owner].
  DebugSemanticsUpdateValidator(this.owner);

  /// The owner whose updates are validated, used to describe offending nodes.
  final SemanticsOwner owner;

  /// The nodes the engine currently knows about, keyed by id.
  final Map<int, DebugSemanticsNodeUpdate> _nodes = <int, DebugSemanticsNodeUpdate>{};

  /// The parent of each non-root node in [_nodes], by traversal order.
  Map<int, int> _traversalParents = <int, int>{};

  static const int _rootId = 0;

  /// Problems found while validating the current update.
  final List<DiagnosticsNode> _problems = <DiagnosticsNode>[];

  /// Ids of the nodes involved in [_problems], used to describe them.
  final Set<int> _offendingIds = <int>{};

  void _report(String message, Iterable<int> ids) {
    _problems.add(ErrorDescription(message));
    _offendingIds.addAll(ids);
  }

  /// Merges `updates` into the mirrored tree and returns an error describing
  /// every problem found, or null if the update is well-formed.
  FlutterError? validate(List<DebugSemanticsNodeUpdate> updates) {
    if (updates.isEmpty) {
      return null;
    }
    _problems.clear();
    _offendingIds.clear();

    final updatesById = <int, DebugSemanticsNodeUpdate>{};
    for (final update in updates) {
      if (updatesById.containsKey(update.id)) {
        _report('Node ${update.id} was included more than once in the same update.', <int>[
          update.id,
        ]);
      }
      updatesById[update.id] = update;
    }

    // Without a root there is no tree to merge into, so leave the mirror empty.
    // Otherwise, a later update could reference nodes that were never sent.
    if (!_nodes.containsKey(_rootId) && !updatesById.containsKey(_rootId)) {
      _report(
        'The root node (id $_rootId) was not included in this update and was '
        'not sent in an earlier update.',
        updatesById.keys,
      );
      return _buildError();
    }

    _nodes.addAll(updatesById);

    final Map<int, int> traversalParents = _walk(
      (DebugSemanticsNodeUpdate node) => node.childrenInTraversalOrder,
      'childrenInTraversalOrder',
    );
    final Map<int, int> hitTestParents = _walk(
      (DebugSemanticsNodeUpdate node) => node.childrenInHitTestOrder,
      'childrenInHitTestOrder',
    );

    _checkReachability(updatesById, traversalParents, hitTestParents);
    _checkReparentedNodes(updatesById, traversalParents);

    // Embedders drop nodes that are no longer reachable from the root in
    // traversal order, so the mirror does too. It is updated even when there
    // are problems, so that later updates are only checked against the nodes
    // the engine would still have.
    _nodes.removeWhere(
      (int id, DebugSemanticsNodeUpdate _) => id != _rootId && !traversalParents.containsKey(id),
    );
    _traversalParents = traversalParents;

    // Besides the nodes in this update, check the nodes that were sent earlier,
    // since this update may have removed their traversal parent.
    _checkTraversalParents(<int, DebugSemanticsNodeUpdate>{..._nodes, ...updatesById}.values);

    return _problems.isEmpty ? null : _buildError();
  }

  /// Walks the tree from the root using `childrenOf`, reporting problems and
  /// returning the parent of each reachable non-root node.
  Map<int, int> _walk(
    Int32List Function(DebugSemanticsNodeUpdate node) childrenOf,
    String listName,
  ) {
    final parents = <int, int>{};
    final stack = <int>[_rootId];
    while (stack.isNotEmpty) {
      final int id = stack.removeLast();
      for (final int childId in childrenOf(_nodes[id]!)) {
        if (!_nodes.containsKey(childId)) {
          _report(
            'Node $id lists node $childId in its $listName, but node '
            '$childId was neither included in this update nor sent in an '
            'earlier update.',
            <int>[id, childId],
          );
          continue;
        }
        if (childId == _rootId || parents.containsKey(childId)) {
          final previousParent = childId == _rootId
              ? 'it is the root node'
              : 'it was already listed by node ${parents[childId]}';
          _report(
            'Node $id lists node $childId in its $listName, but $previousParent. '
            'A node must appear exactly once in the tree, so this indicates '
            'a duplicate child, a node with two parents, or a cycle.',
            <int>[id, childId, ?parents[childId]],
          );
          continue;
        }
        parents[childId] = id;
        stack.add(childId);
      }
    }
    return parents;
  }

  /// Checks that both child orders reach the same nodes, and that every node in
  /// the update is reachable.
  void _checkReachability(
    Map<int, DebugSemanticsNodeUpdate> updatesById,
    Map<int, int> traversalParents,
    Map<int, int> hitTestParents,
  ) {
    for (final int id in _nodes.keys) {
      if (id == _rootId) {
        continue;
      }
      final bool inTraversalOrder = traversalParents.containsKey(id);
      final bool inHitTestOrder = hitTestParents.containsKey(id);
      if (inTraversalOrder != inHitTestOrder) {
        final (String reachable, String unreachable) = inTraversalOrder
            ? ('childrenInTraversalOrder', 'childrenInHitTestOrder')
            : ('childrenInHitTestOrder', 'childrenInTraversalOrder');
        _report(
          'Node $id is reachable from the root through $reachable, but is not '
          'reachable from the root through $unreachable. Both child orders '
          'must contain the same nodes.',
          <int>[id, ?traversalParents[id], ?hitTestParents[id]],
        );
      } else if (!inTraversalOrder && updatesById.containsKey(id)) {
        _report(
          'Node $id was included in the update but is not reachable from the '
          'root. Embedders cannot attach such an orphan node to their '
          'accessibility tree.',
          <int>[id],
        );
      }
    }
  }

  /// Checks that nodes that moved to a new parent were included in the update
  /// along with all of their descendants.
  ///
  /// Embedders that use `ui::AXTree` delete the whole subtree of a node when
  /// they remove it from its old parent, so the update has to recreate it.
  void _checkReparentedNodes(
    Map<int, DebugSemanticsNodeUpdate> updatesById,
    Map<int, int> traversalParents,
  ) {
    final checked = <int>{};
    for (final MapEntry<int, int>(key: int id, value: int oldParent) in _traversalParents.entries) {
      final int? newParent = traversalParents[id];
      if (newParent == null || newParent == oldParent) {
        continue;
      }
      if (!updatesById.containsKey(id)) {
        _report(
          'Node $id moved from parent $oldParent to parent $newParent, but '
          'node $id was not included in the update. Embedders require a node '
          'that changes parents to be part of the same update.',
          <int>[id, oldParent, newParent],
        );
      }
      final stack = <int>[id];
      while (stack.isNotEmpty) {
        final int ancestor = stack.removeLast();
        if (!checked.add(ancestor)) {
          continue;
        }
        for (final int childId in _nodes[ancestor]!.childrenInTraversalOrder) {
          // In a malformed tree the child may be missing or may have been
          // reached through another parent. Those problems are already reported.
          if (traversalParents[childId] != ancestor) {
            continue;
          }
          stack.add(childId);
          // A child that itself changed parents is reported on its own.
          if (!updatesById.containsKey(childId) && _traversalParents[childId] == ancestor) {
            _report(
              'Node $childId is a descendant of node $id, which moved from '
              'parent $oldParent to parent $newParent, but node $childId was '
              'not included in the update. Embedders require all descendants '
              'of a node that changes parents to be part of the same update.',
              <int>[childId, id],
            );
          }
        }
      }
    }
  }

  /// Checks that the traversal parent of each of the `nodes` is another node in
  /// the tree.
  void _checkTraversalParents(Iterable<DebugSemanticsNodeUpdate> nodes) {
    for (final node in nodes) {
      final int traversalParent = node.traversalParent;
      if (traversalParent == -1) {
        continue;
      }
      if (traversalParent == node.id) {
        _report('Node ${node.id} is its own traversal parent.', <int>[node.id]);
      } else if (!_nodes.containsKey(traversalParent)) {
        _report(
          'Node ${node.id} has traversal parent $traversalParent, which is '
          'not part of the semantics tree.',
          <int>[node.id, traversalParent],
        );
      }
    }
  }

  FlutterError _buildError() {
    return FlutterError.fromParts(<DiagnosticsNode>[
      ErrorSummary('The framework is about to send a malformed semantics update to the engine.'),
      ..._problems,
      for (final int id in _offendingIds.take(5))
        if (owner.getSemanticsNode(id) case final SemanticsNode node?)
          node.toDiagnosticsNode(
            name: 'Semantics node $id',
            style: DiagnosticsTreeStyle.errorProperty,
          ),
      ErrorHint(
        'Malformed semantics updates cause platform embedders to get out of '
        'sync with the framework, which can break assistive technologies '
        'such as screen readers. This is likely a bug in the framework or in '
        'a RenderObject.assembleSemanticsNode or describeSemanticsConfiguration '
        'implementation. Consider filing a bug on GitHub:\n'
        '  https://github.com/flutter/flutter/issues/new?template=02_bug.yml',
      ),
    ]);
  }
}
