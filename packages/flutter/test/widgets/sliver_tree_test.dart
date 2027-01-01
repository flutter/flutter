// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// This file is run as part of a reduced test set in CI on Mac and Windows
// machines.
@Tags(<String>['reduced-test-set'])
library;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'button_tester.dart';

List<TreeSliverNode<String>> simpleNodeSet = <TreeSliverNode<String>>[
  TreeSliverNode<String>('Root 0'),
  TreeSliverNode<String>(
    'Root 1',
    expanded: true,
    children: <TreeSliverNode<String>>[
      TreeSliverNode<String>('Child 1:0'),
      TreeSliverNode<String>('Child 1:1'),
    ],
  ),
  TreeSliverNode<String>(
    'Root 2',
    children: <TreeSliverNode<String>>[
      TreeSliverNode<String>('Child 2:0'),
      TreeSliverNode<String>('Child 2:1'),
    ],
  ),
  TreeSliverNode<String>('Root 3'),
];

void main() {
  group('TreeSliverNode', () {
    setUp(() {
      // Reset node conditions for each test.
      simpleNodeSet = <TreeSliverNode<String>>[
        TreeSliverNode<String>('Root 0'),
        TreeSliverNode<String>(
          'Root 1',
          expanded: true,
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>('Child 1:0'),
            TreeSliverNode<String>('Child 1:1'),
          ],
        ),
        TreeSliverNode<String>(
          'Root 2',
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>('Child 2:0'),
            TreeSliverNode<String>('Child 2:1'),
          ],
        ),
        TreeSliverNode<String>('Root 3'),
      ];
    });

    test('getters, toString', () {
      final children = <TreeSliverNode<String>>[TreeSliverNode<String>('child')];
      final node = TreeSliverNode<String>('parent', children: children, expanded: true);
      expect(node.content, 'parent');
      expect(node.children, children);
      expect(node.isExpanded, isTrue);
      expect(node.children.first.content, 'child');
      expect(node.children.first.children.isEmpty, isTrue);
      expect(node.children.first.isExpanded, isFalse);
      // Set by TreeSliver when built for tree integrity
      expect(node.depth, isNull);
      expect(node.parent, isNull);
      expect(node.children.first.depth, isNull);
      expect(node.children.first.parent, isNull);

      expect(node.toString(), 'TreeSliverNode: parent, depth: null, parent, expanded: true');
      expect(node.children.first.toString(), 'TreeSliverNode: child, depth: null, leaf');
    });

    testWidgets('TreeSliverNode sets ups parent and depth properties', (WidgetTester tester) async {
      final children = <TreeSliverNode<String>>[TreeSliverNode<String>('child')];
      final node = TreeSliverNode<String>('parent', children: children, expanded: true);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              TreeSliver<String>(tree: <TreeSliverNode<String>>[node]),
            ],
          ),
        ),
      );
      expect(node.content, 'parent');
      expect(node.children, children);
      expect(node.isExpanded, isTrue);
      expect(node.children.first.content, 'child');
      expect(node.children.first.children.isEmpty, isTrue);
      expect(node.children.first.isExpanded, isFalse);
      // Set by TreeSliver when built for tree integrity
      expect(node.depth, 0);
      expect(node.parent, isNull);
      expect(node.children.first.depth, 1);
      expect(node.children.first.parent, node);

      expect(node.toString(), 'TreeSliverNode: parent, depth: root, parent, expanded: true');
      expect(node.children.first.toString(), 'TreeSliverNode: child, depth: 1, leaf');
    });
  });

  group('TreeController', () {
    setUp(() {
      // Reset node conditions for each test.
      simpleNodeSet = <TreeSliverNode<String>>[
        TreeSliverNode<String>('Root 0'),
        TreeSliverNode<String>(
          'Root 1',
          expanded: true,
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>('Child 1:0'),
            TreeSliverNode<String>('Child 1:1'),
          ],
        ),
        TreeSliverNode<String>(
          'Root 2',
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>('Child 2:0'),
            TreeSliverNode<String>('Child 2:1'),
          ],
        ),
        TreeSliverNode<String>('Root 3'),
      ];
    });

    testWidgets('Can set controller on TreeSliver', (WidgetTester tester) async {
      final controller = TreeSliverController();
      TreeSliverController? returnedController;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              TreeSliver<String>(
                tree: simpleNodeSet,
                controller: controller,
                treeNodeBuilder:
                    (
                      BuildContext context,
                      TreeSliverNode<Object?> node,
                      AnimationStyle toggleAnimationStyle,
                    ) {
                      returnedController ??= TreeSliverController.of(context);
                      return TreeSliver.defaultTreeNodeBuilder(context, node, toggleAnimationStyle);
                    },
              ),
            ],
          ),
        ),
      );
      expect(controller, returnedController);
    });

    testWidgets('Can get default controller on TreeSliver', (WidgetTester tester) async {
      TreeSliverController? returnedController;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              TreeSliver<String>(
                tree: simpleNodeSet,
                treeNodeBuilder:
                    (
                      BuildContext context,
                      TreeSliverNode<Object?> node,
                      AnimationStyle toggleAnimationStyle,
                    ) {
                      returnedController ??= TreeSliverController.maybeOf(context);
                      return TreeSliver.defaultTreeNodeBuilder(context, node, toggleAnimationStyle);
                    },
              ),
            ],
          ),
        ),
      );
      expect(returnedController, isNotNull);
    });

    testWidgets('Can get node for TreeSliverNode.content', (WidgetTester tester) async {
      final controller = TreeSliverController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[TreeSliver<String>(tree: simpleNodeSet, controller: controller)],
          ),
        ),
      );

      expect(controller.getNodeFor('Root 0'), simpleNodeSet[0]);
    });

    testWidgets('Can get isExpanded for a node', (WidgetTester tester) async {
      final controller = TreeSliverController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[TreeSliver<String>(tree: simpleNodeSet, controller: controller)],
          ),
        ),
      );
      expect(controller.isExpanded(simpleNodeSet[0]), isFalse);
      expect(controller.isExpanded(simpleNodeSet[1]), isTrue);
    });

    testWidgets('Can get isActive for a node', (WidgetTester tester) async {
      final controller = TreeSliverController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[TreeSliver<String>(tree: simpleNodeSet, controller: controller)],
          ),
        ),
      );
      expect(controller.isActive(simpleNodeSet[0]), isTrue);
      expect(controller.isActive(simpleNodeSet[1]), isTrue);
      // The parent 'Root 2' is not expanded, so its children are not active.
      expect(controller.isExpanded(simpleNodeSet[2]), isFalse);
      expect(controller.isActive(simpleNodeSet[2].children[0]), isFalse);
    });

    testWidgets('Can toggleNode, to collapse or expand', (WidgetTester tester) async {
      final controller = TreeSliverController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[TreeSliver<String>(tree: simpleNodeSet, controller: controller)],
          ),
        ),
      );

      // The parent 'Root 2' is not expanded, so its children are not active.
      expect(controller.isExpanded(simpleNodeSet[2]), isFalse);
      expect(controller.isActive(simpleNodeSet[2].children[0]), isFalse);
      // Toggle 'Root 2' to expand it
      controller.toggleNode(simpleNodeSet[2]);
      expect(controller.isExpanded(simpleNodeSet[2]), isTrue);
      expect(controller.isActive(simpleNodeSet[2].children[0]), isTrue);

      // The parent 'Root 1' is expanded, so its children are active.
      expect(controller.isExpanded(simpleNodeSet[1]), isTrue);
      expect(controller.isActive(simpleNodeSet[1].children[0]), isTrue);
      // Collapse 'Root 1'
      controller.toggleNode(simpleNodeSet[1]);
      expect(controller.isExpanded(simpleNodeSet[1]), isFalse);
      expect(controller.isActive(simpleNodeSet[1].children[0]), isTrue);
      // Nodes are not removed from the active list until the collapse animation
      // completes. The parent expansion state also updates.
      await tester.pumpAndSettle();
      expect(controller.isExpanded(simpleNodeSet[1]), isFalse);
      expect(controller.isActive(simpleNodeSet[1].children[0]), isFalse);
    });

    testWidgets('Can expandNode, then collapseAll', (WidgetTester tester) async {
      final controller = TreeSliverController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[TreeSliver<String>(tree: simpleNodeSet, controller: controller)],
          ),
        ),
      );

      // The parent 'Root 2' is not expanded, so its children are not active.
      expect(controller.isExpanded(simpleNodeSet[2]), isFalse);
      expect(controller.isActive(simpleNodeSet[2].children[0]), isFalse);
      // Expand 'Root 2'
      controller.expandNode(simpleNodeSet[2]);
      expect(controller.isExpanded(simpleNodeSet[2]), isTrue);
      expect(controller.isActive(simpleNodeSet[2].children[0]), isTrue);

      // Both parents from our simple node set are expanded.
      // 'Root 1'
      expect(controller.isExpanded(simpleNodeSet[1]), isTrue);
      // 'Root 2'
      expect(controller.isExpanded(simpleNodeSet[2]), isTrue);
      // Collapse both.
      controller.collapseAll();
      await tester.pumpAndSettle();
      // Both parents from our simple node set have collapsed.
      // 'Root 1'
      expect(controller.isExpanded(simpleNodeSet[1]), isFalse);
      // 'Root 2'
      expect(controller.isExpanded(simpleNodeSet[2]), isFalse);
    });

    testWidgets('Can collapseNode, then expandAll', (WidgetTester tester) async {
      final controller = TreeSliverController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[TreeSliver<String>(tree: simpleNodeSet, controller: controller)],
          ),
        ),
      );

      // The parent 'Root 1' is expanded, so its children are active.
      expect(controller.isExpanded(simpleNodeSet[1]), isTrue);
      expect(controller.isActive(simpleNodeSet[1].children[0]), isTrue);
      // Collapse 'Root 1'
      controller.collapseNode(simpleNodeSet[1]);
      expect(controller.isExpanded(simpleNodeSet[1]), isFalse);
      expect(controller.isActive(simpleNodeSet[1].children[0]), isTrue);
      // Nodes are not removed from the active list until the collapse animation
      // completes.
      await tester.pumpAndSettle();
      expect(controller.isActive(simpleNodeSet[1].children[0]), isFalse);

      // Both parents from our simple node set are collapsed.
      // 'Root 1'
      expect(controller.isExpanded(simpleNodeSet[1]), isFalse);
      // 'Root 2'
      expect(controller.isExpanded(simpleNodeSet[2]), isFalse);
      // Expand both.
      controller.expandAll();
      // Both parents from our simple node set are expanded.
      // 'Root 1'
      expect(controller.isExpanded(simpleNodeSet[1]), isTrue);
      // 'Root 2'
      expect(controller.isExpanded(simpleNodeSet[2]), isTrue);
    });
  });

  test('TreeSliverIndentationType values are properly reflected', () {
    double value = TreeSliverIndentationType.standard.value;
    expect(value, 10.0);

    value = TreeSliverIndentationType.none.value;
    expect(value, 0.0);

    value = TreeSliverIndentationType.custom(50.0).value;
    expect(value, 50.0);
  });

  testWidgets('.toggleNodeWith, onNodeToggle', (WidgetTester tester) async {
    simpleNodeSet = <TreeSliverNode<String>>[
      TreeSliverNode<String>('Root 0'),
      TreeSliverNode<String>(
        'Root 1',
        expanded: true,
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('Child 1:0'),
          TreeSliverNode<String>('Child 1:1'),
        ],
      ),
      TreeSliverNode<String>(
        'Root 2',
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('Child 2:0'),
          TreeSliverNode<String>('Child 2:1'),
        ],
      ),
      TreeSliverNode<String>('Root 3'),
    ];

    final controller = TreeSliverController();
    // The default node builder wraps the leading icon with toggleNodeWith.
    var toggled = false;
    TreeSliverNode<String>? toggledNode;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<String>(
              tree: simpleNodeSet,
              controller: controller,
              onNodeToggle: (TreeSliverNode<Object?> node) {
                toggled = true;
                toggledNode = node as TreeSliverNode<String>;
              },
            ),
          ],
        ),
      ),
    );
    expect(controller.isExpanded(simpleNodeSet[1]), isTrue);
    await tester.tap(find.byType(Icon).first);
    await tester.pump();
    expect(controller.isExpanded(simpleNodeSet[1]), isFalse);
    expect(toggled, isTrue);
    expect(toggledNode, simpleNodeSet[1]);
    await tester.pumpAndSettle();
    expect(controller.isExpanded(simpleNodeSet[1]), isFalse);
    toggled = false;
    toggledNode = null;
    // Use toggleNodeWith to make the whole row trigger the node state.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<String>(
              tree: simpleNodeSet,
              controller: controller,
              onNodeToggle: (TreeSliverNode<Object?> node) {
                toggled = true;
                toggledNode = node as TreeSliverNode<String>;
              },
              treeNodeBuilder:
                  (
                    BuildContext context,
                    TreeSliverNode<Object?> node,
                    AnimationStyle toggleAnimationStyle,
                  ) {
                    final Duration animationDuration =
                        toggleAnimationStyle.duration ?? TreeSliver.defaultAnimationDuration;
                    final Curve animationCurve =
                        toggleAnimationStyle.curve ?? TreeSliver.defaultAnimationCurve;
                    // This makes the whole row trigger toggling.
                    return TreeSliver.wrapChildToToggleNode(
                      node: node,
                      child: Padding(
                        padding: const EdgeInsets.all(8.0),
                        child: Row(
                          children: <Widget>[
                            // Icon for parent nodes
                            SizedBox.square(
                              dimension: 30.0,
                              child: node.children.isNotEmpty
                                  ? AnimatedRotation(
                                      turns: node.isExpanded ? 0.25 : 0.0,
                                      duration: animationDuration,
                                      curve: animationCurve,
                                      child: const Icon(IconData(0x25BA), size: 14),
                                    )
                                  : null,
                            ),
                            // Spacer
                            const SizedBox(width: 8.0),
                            // Content
                            Text(node.content.toString()),
                          ],
                        ),
                      ),
                    );
                  },
            ),
          ],
        ),
      ),
    );
    // Still collapsed from earlier
    expect(controller.isExpanded(simpleNodeSet[1]), isFalse);
    // Tapping on the text instead of the Icon.
    await tester.tap(find.text('Root 1'));
    await tester.pump();
    expect(controller.isExpanded(simpleNodeSet[1]), isTrue);
    expect(toggled, isTrue);
    expect(toggledNode, simpleNodeSet[1]);
  });

  testWidgets('AnimationStyle is piped through to node builder', (WidgetTester tester) async {
    simpleNodeSet = <TreeSliverNode<String>>[
      TreeSliverNode<String>('Root 0'),
      TreeSliverNode<String>(
        'Root 1',
        expanded: true,
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('Child 1:0'),
          TreeSliverNode<String>('Child 1:1'),
        ],
      ),
      TreeSliverNode<String>(
        'Root 2',
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('Child 2:0'),
          TreeSliverNode<String>('Child 2:1'),
        ],
      ),
      TreeSliverNode<String>('Root 3'),
    ];

    AnimationStyle? style;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<String>(
              tree: simpleNodeSet,
              treeNodeBuilder:
                  (
                    BuildContext context,
                    TreeSliverNode<Object?> node,
                    AnimationStyle toggleAnimationStyle,
                  ) {
                    style ??= toggleAnimationStyle;
                    return Text(node.content.toString());
                  },
            ),
          ],
        ),
      ),
    );
    // Default
    expect(style, TreeSliver.defaultToggleAnimationStyle);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<String>(
              tree: simpleNodeSet,
              toggleAnimationStyle: AnimationStyle.noAnimation,
              treeNodeBuilder:
                  (
                    BuildContext context,
                    TreeSliverNode<Object?> node,
                    AnimationStyle toggleAnimationStyle,
                  ) {
                    style = toggleAnimationStyle;
                    return Text(node.content.toString());
                  },
            ),
          ],
        ),
      ),
    );
    expect(style, isNotNull);
    expect(style!.curve, isNull);
    expect(style!.duration, Duration.zero);
    style = null;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<String>(
              tree: simpleNodeSet,
              toggleAnimationStyle: const AnimationStyle(
                curve: Curves.easeIn,
                duration: Duration(milliseconds: 200),
              ),
              treeNodeBuilder:
                  (
                    BuildContext context,
                    TreeSliverNode<Object?> node,
                    AnimationStyle toggleAnimationStyle,
                  ) {
                    style ??= toggleAnimationStyle;
                    return Text(node.content.toString());
                  },
            ),
          ],
        ),
      ),
    );
    expect(style, isNotNull);
    expect(style!.curve, Curves.easeIn);
    expect(style!.duration, const Duration(milliseconds: 200));
  });

  testWidgets('Adding more root TreeViewNodes are reflected in the tree', (
    WidgetTester tester,
  ) async {
    simpleNodeSet = <TreeSliverNode<String>>[
      TreeSliverNode<String>('Root 0'),
      TreeSliverNode<String>(
        'Root 1',
        expanded: true,
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('Child 1:0'),
          TreeSliverNode<String>('Child 1:1'),
        ],
      ),
      TreeSliverNode<String>(
        'Root 2',
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('Child 2:0'),
          TreeSliverNode<String>('Child 2:1'),
        ],
      ),
      TreeSliverNode<String>('Root 3'),
    ];
    final controller = TreeSliverController();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return Column(
              children: [
                TestButton(
                  onPressed: () {
                    setState(() {
                      simpleNodeSet.add(TreeSliverNode<String>('Added root'));
                    });
                  },
                  child: const Text('Add root'),
                ),
                Expanded(
                  child: CustomScrollView(
                    slivers: <Widget>[
                      TreeSliver<String>(tree: simpleNodeSet, controller: controller),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Root 0'), findsOneWidget);
    expect(find.text('Root 1'), findsOneWidget);
    expect(find.text('Child 1:0'), findsOneWidget);
    expect(find.text('Child 1:1'), findsOneWidget);
    expect(find.text('Root 2'), findsOneWidget);
    expect(find.text('Child 2:0'), findsNothing);
    expect(find.text('Child 2:1'), findsNothing);
    expect(find.text('Root 3'), findsOneWidget);
    expect(find.text('Added root'), findsNothing);

    await tester.tap(find.text('Add root'));
    await tester.pump();

    expect(find.text('Root 0'), findsOneWidget);
    expect(find.text('Root 1'), findsOneWidget);
    expect(find.text('Child 1:0'), findsOneWidget);
    expect(find.text('Child 1:1'), findsOneWidget);
    expect(find.text('Root 2'), findsOneWidget);
    expect(find.text('Child 2:0'), findsNothing);
    expect(find.text('Child 2:1'), findsNothing);
    expect(find.text('Root 3'), findsOneWidget);
    // Node was added
    expect(find.text('Added root'), findsOneWidget);
  });

  testWidgets('Adding more TreeViewNodes below the root are reflected in the tree', (
    WidgetTester tester,
  ) async {
    simpleNodeSet = <TreeSliverNode<String>>[
      TreeSliverNode<String>('Root 0'),
      TreeSliverNode<String>(
        'Root 1',
        expanded: true,
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('Child 1:0'),
          TreeSliverNode<String>('Child 1:1'),
        ],
      ),
      TreeSliverNode<String>(
        'Root 2',
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('Child 2:0'),
          TreeSliverNode<String>('Child 2:1'),
        ],
      ),
      TreeSliverNode<String>('Root 3'),
    ];
    final controller = TreeSliverController();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return Column(
              children: [
                TestButton(
                  onPressed: () {
                    setState(() {
                      simpleNodeSet[1].children.add(TreeSliverNode<String>('Added child'));
                    });
                  },
                  child: const Text('Add child'),
                ),
                Expanded(
                  child: CustomScrollView(
                    slivers: <Widget>[
                      TreeSliver<String>(tree: simpleNodeSet, controller: controller),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Root 0'), findsOneWidget);
    expect(find.text('Root 1'), findsOneWidget);
    expect(find.text('Child 1:0'), findsOneWidget);
    expect(find.text('Child 1:1'), findsOneWidget);
    expect(find.text('Added child'), findsNothing);
    expect(find.text('Root 2'), findsOneWidget);
    expect(find.text('Child 2:0'), findsNothing);
    expect(find.text('Child 2:1'), findsNothing);
    expect(find.text('Root 3'), findsOneWidget);
    await tester.tap(find.text('Add child'));
    await tester.pump();
    expect(find.text('Root 0'), findsOneWidget);
    expect(find.text('Root 1'), findsOneWidget);
    expect(find.text('Child 1:0'), findsOneWidget);
    expect(find.text('Child 1:1'), findsOneWidget);
    // Child node was added
    expect(find.text('Added child'), findsOneWidget);
    expect(find.text('Root 2'), findsOneWidget);
    expect(find.text('Child 2:0'), findsNothing);
    expect(find.text('Child 2:1'), findsNothing);
    expect(find.text('Root 3'), findsOneWidget);
  });

  testWidgets(
    'TreeSliverNode should close all children when collapsed when animation is disabled',
    (WidgetTester tester) async {
      // Regression test for https://github.com/flutter/flutter/issues/153889
      final controller = TreeSliverController();
      final tree = <TreeSliverNode<String>>[
        TreeSliverNode<String>('First'),
        TreeSliverNode<String>(
          'Second',
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>(
              'alpha',
              children: <TreeSliverNode<String>>[
                TreeSliverNode<String>('uno'),
                TreeSliverNode<String>('dos'),
                TreeSliverNode<String>('tres'),
              ],
            ),
            TreeSliverNode<String>('beta'),
            TreeSliverNode<String>('kappa'),
          ],
        ),
        TreeSliverNode<String>(
          'Third',
          expanded: true,
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>('gamma'),
            TreeSliverNode<String>('delta'),
            TreeSliverNode<String>('epsilon'),
          ],
        ),
        TreeSliverNode<String>('Fourth'),
      ];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[
              TreeSliver<String>(
                tree: tree,
                controller: controller,
                toggleAnimationStyle: AnimationStyle.noAnimation,
                treeNodeBuilder:
                    (
                      BuildContext context,
                      TreeSliverNode<Object?> node,
                      AnimationStyle animationStyle,
                    ) {
                      final Widget child = GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () => controller.toggleNode(node),
                        child: TreeSliver.defaultTreeNodeBuilder(context, node, animationStyle),
                      );

                      return child;
                    },
              ),
            ],
          ),
        ),
      );

      expect(find.text('First'), findsOneWidget);
      expect(find.text('Second'), findsOneWidget);
      expect(find.text('Third'), findsOneWidget);
      expect(find.text('Fourth'), findsOneWidget);
      expect(find.text('alpha'), findsNothing);
      expect(find.text('beta'), findsNothing);
      expect(find.text('kappa'), findsNothing);
      expect(find.text('gamma'), findsOneWidget);
      expect(find.text('delta'), findsOneWidget);
      expect(find.text('epsilon'), findsOneWidget);
      expect(find.text('uno'), findsNothing);
      expect(find.text('dos'), findsNothing);
      expect(find.text('tres'), findsNothing);

      await tester.tap(find.text('Second'));
      await tester.pumpAndSettle();

      expect(find.text('alpha'), findsOneWidget);

      await tester.tap(find.text('alpha'));
      await tester.pumpAndSettle();

      expect(find.text('uno'), findsOneWidget);
      expect(find.text('dos'), findsOneWidget);
      expect(find.text('tres'), findsOneWidget);

      await tester.tap(find.text('alpha'));
      await tester.pumpAndSettle();

      expect(find.text('uno'), findsNothing);
      expect(find.text('dos'), findsNothing);
      expect(find.text('tres'), findsNothing);
    },
  );

  testWidgets(
    'TreeSliverNode should close all children when collapsed when animation is completed',
    (WidgetTester tester) async {
      final controller = TreeSliverController();
      final tree = <TreeSliverNode<String>>[
        TreeSliverNode<String>(
          'First',
          expanded: true,
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>(
              'alpha',
              expanded: true,
              children: <TreeSliverNode<String>>[
                TreeSliverNode<String>('uno'),
                TreeSliverNode<String>('dos'),
                TreeSliverNode<String>('tres'),
              ],
            ),
            TreeSliverNode<String>('beta'),
            TreeSliverNode<String>('kappa'),
          ],
        ),
      ];

      Widget buildTreeSliver(TreeSliverController controller) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            shrinkWrap: true,
            slivers: <Widget>[
              TreeSliver<String>(
                tree: tree,
                controller: controller,
                toggleAnimationStyle: const AnimationStyle(
                  curve: Curves.easeInOut,
                  duration: Duration(milliseconds: 200),
                ),
                treeNodeBuilder:
                    (
                      BuildContext context,
                      TreeSliverNode<Object?> node,
                      AnimationStyle animationStyle,
                    ) {
                      final Widget child = GestureDetector(
                        key: ValueKey<String>(node.content! as String),
                        behavior: HitTestBehavior.translucent,
                        onTap: () => controller.toggleNode(node),
                        child: TreeSliver.defaultTreeNodeBuilder(context, node, animationStyle),
                      );
                      return child;
                    },
              ),
            ],
          ),
        );
      }

      await tester.pumpWidget(buildTreeSliver(controller));

      expect(find.text('alpha'), findsOneWidget);
      expect(find.text('uno'), findsOneWidget);
      expect(find.text('dos'), findsOneWidget);
      expect(find.text('tres'), findsOneWidget);

      // Using runAsync to handle collapse and animations properly.
      await tester.runAsync(() async {
        await tester.tap(find.text('alpha'));
        await tester.pumpAndSettle();

        expect(find.text('uno'), findsNothing);
        expect(find.text('dos'), findsNothing);
        expect(find.text('tres'), findsNothing);
      });
    },
  );

  testWidgets('TreeSliver and PinnedHeaderSliver can render correctly when used together.', (
    WidgetTester tester,
  ) async {
    const key = ValueKey<String>('sliver_tree_pined_header');
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: key,
            child: SizedBox.square(
              dimension: 20,
              child: CustomScrollView(
                slivers: <Widget>[
                  const PinnedHeaderSliver(child: SizedBox(height: 10)),
                  TreeSliver<Object>(
                    tree: <TreeSliverNode<Object>>[TreeSliverNode<Object>(Object())],
                    treeRowExtentBuilder: (_, _) => 10,
                    treeNodeBuilder:
                        (
                          BuildContext context,
                          TreeSliverNode<Object?> node,
                          AnimationStyle animationStyle,
                        ) {
                          return const ColoredBox(color: Color(0xFFF44336));
                        },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await expectLater(find.byKey(key), matchesGoldenFile('sliver_tree.pined_header.0.png'));
    expect(tester.getTopLeft(find.byType(ColoredBox)), const Offset(0, 10));
  });

  testWidgets('The child node positions of TreeSliver are correct.', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<Object>(
              indentation: TreeSliverIndentationType.custom(20),
              tree: <TreeSliverNode<Key>>[
                TreeSliverNode<Key>(
                  const ValueKey<int>(0),
                  expanded: true,
                  children: <TreeSliverNode<Key>>[TreeSliverNode<Key>(const ValueKey<int>(1))],
                ),
              ],
              treeRowExtentBuilder: (_, _) => 20,
              treeNodeBuilder:
                  (
                    BuildContext context,
                    TreeSliverNode<Object?> node,
                    AnimationStyle animationStyle,
                  ) {
                    return Container(key: node.content! as Key);
                  },
            ),
          ],
        ),
      ),
    );
    expect(tester.getTopLeft(find.byKey(const ValueKey<int>(1))), const Offset(20, 20));
  });

  testWidgets('TreeSliver renders correctly after scrolling.', (WidgetTester tester) async {
    const key = ValueKey<String>('sliver_scrolling');
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: key,
            child: SizedBox.square(
              dimension: 20,
              child: CustomScrollView(
                controller: scrollController,
                slivers: <Widget>[
                  TreeSliver<Object>(
                    tree: <TreeSliverNode<Object>>[TreeSliverNode<Object>(Object())],
                    treeRowExtentBuilder: (_, _) => 10,
                    treeNodeBuilder:
                        (
                          BuildContext context,
                          TreeSliverNode<Object?> node,
                          AnimationStyle animationStyle,
                        ) {
                          return const ColoredBox(color: Color(0xFFF44336));
                        },
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 20)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    scrollController.jumpTo(5);
    await tester.pumpAndSettle();
    await expectLater(find.byKey(key), matchesGoldenFile('sliver_tree.scrolling.1.png'));
    expect(tester.getTopLeft(find.byType(ColoredBox)), const Offset(0, -5));
  });

  group('Animating node clips children below its trailing edge', () {
    // Regression test for https://github.com/flutter/flutter/issues/188305.
    // While a node expands, its children must be clipped beneath the node (at the
    // node's trailing edge) - including the first node, which used to clip at its
    // leading edge and let its children paint over it.
    const rowExtent = 40.0;
    const animationDuration = Duration(seconds: 1);

    // The top edge of every clip rect the sliver paints.
    List<double> recordedClipTops(RenderObject renderObject) {
      final tops = <double>[];
      final canvas = TestRecordingCanvas();
      final context = TestRecordingPaintingContext(canvas);
      renderObject.paint(context, Offset.zero);
      for (final RecordedInvocation recorded in canvas.invocations) {
        if (recorded.invocation.memberName == #clipRect) {
          tops.add((recorded.invocation.positionalArguments[0] as Rect).top);
        }
      }
      return tops;
    }

    Widget buildTree(TreeSliverController controller) {
      final tree = <TreeSliverNode<String>>[
        TreeSliverNode<String>(
          'First',
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>('First:0'),
            TreeSliverNode<String>('First:1'),
          ],
        ),
        TreeSliverNode<String>(
          'Second',
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>('Second:0'),
            TreeSliverNode<String>('Second:1'),
          ],
        ),
      ];
      return Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<String>(
              tree: tree,
              controller: controller,
              treeRowExtentBuilder: (_, _) => rowExtent,
              toggleAnimationStyle: const AnimationStyle(
                curve: Curves.linear,
                duration: animationDuration,
              ),
              treeNodeBuilder:
                  (
                    BuildContext context,
                    TreeSliverNode<Object?> node,
                    AnimationStyle animationStyle,
                  ) {
                    return GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => controller.toggleNode(node),
                      child: TreeSliver.defaultTreeNodeBuilder(context, node, animationStyle),
                    );
                  },
            ),
          ],
        ),
      );
    }

    testWidgets('first node (index 0) clips at its trailing edge', (WidgetTester tester) async {
      final controller = TreeSliverController();
      await tester.pumpWidget(buildTree(controller));

      await tester.tap(find.text('First'));
      await tester.pump();
      await tester.pump(animationDuration ~/ 2); // Mid-animation.

      final RenderTreeSliver renderTree = tester.renderObject<RenderTreeSliver>(
        find.byType(TreeSliver<String>),
      );
      final List<double> clipTops = recordedClipTops(renderTree);
      // One row down (the node's trailing edge), not at the top (0.0).
      expect(clipTops, isNotEmpty);
      expect(clipTops, contains(rowExtent));
      expect(clipTops, isNot(contains(0.0)));
    });

    testWidgets('non-first node (index 1) clips at its trailing edge', (WidgetTester tester) async {
      final controller = TreeSliverController();
      await tester.pumpWidget(buildTree(controller));

      await tester.tap(find.text('Second'));
      await tester.pump();
      await tester.pump(animationDuration ~/ 2); // Mid-animation.

      final RenderTreeSliver renderTree = tester.renderObject<RenderTreeSliver>(
        find.byType(TreeSliver<String>),
      );
      final List<double> clipTops = recordedClipTops(renderTree);
      // The second node is at index 1, so its trailing edge is two rows down.
      expect(clipTops, isNotEmpty);
      expect(clipTops, contains(rowExtent * 2));
      expect(clipTops, isNot(contains(0.0)));
    });
  });

  for (final expanding in <bool>[true, false]) {
    testWidgets('TreeSliver can shrink while ${expanding ? 'expanding' : 'collapsing'}', (
      WidgetTester tester,
    ) async {
      final controller = TreeSliverController();
      final first = TreeSliverNode<String>('First');
      final parent = TreeSliverNode<String>(
        'Parent',
        expanded: !expanding,
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('Child 0'),
          TreeSliverNode<String>('Child 1'),
        ],
      );

      Widget buildTree(List<TreeSliverNode<String>> tree) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[TreeSliver<String>(tree: tree, controller: controller)],
          ),
        );
      }

      await tester.pumpWidget(buildTree(<TreeSliverNode<String>>[first, parent]));
      controller.toggleNode(parent);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(buildTree(<TreeSliverNode<String>>[first]));

      expect(tester.takeException(), isNull);
      expect(find.text('First'), findsOneWidget);
      expect(controller.isActive(parent), isFalse);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('TreeSliver animations must follow their parent', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<String>(tree: <TreeSliverNode<String>>[TreeSliverNode<String>('Parent')]),
          ],
        ),
      ),
    );
    final RenderTreeSliver renderTree = tester.renderObject<RenderTreeSliver>(
      find.byType(TreeSliver<String>),
    );
    renderTree.activeAnimations = <UniqueKey, TreeSliverNodesAnimation>{
      UniqueKey(): (fromIndex: 0, toIndex: 0, value: 0.5),
    };
    await tester.pump();
    expect(tester.takeException(), isAssertionError);
    renderTree.activeAnimations = <UniqueKey, TreeSliverNodesAnimation>{};
    await tester.pump();
  });

  testWidgets('Hidden node animations stop rebuilding and laying out the tree', (
    WidgetTester tester,
  ) async {
    final controller = TreeSliverController();
    final child = TreeSliverNode<String>(
      'Child',
      children: <TreeSliverNode<String>>[TreeSliverNode<String>('Grandchild')],
    );
    final parent = TreeSliverNode<String>(
      'Parent',
      expanded: true,
      children: <TreeSliverNode<String>>[child],
    );
    final tree = <TreeSliverNode<String>>[parent, TreeSliverNode<String>('Tail')];
    var builds = 0;
    var layouts = 0;

    Widget buildTree(Duration duration) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<String>(
              tree: tree,
              controller: controller,
              toggleAnimationStyle: AnimationStyle(curve: Curves.linear, duration: duration),
              treeRowExtentBuilder: (_, _) {
                layouts += 1;
                return 40.0;
              },
              treeNodeBuilder:
                  (
                    BuildContext context,
                    TreeSliverNode<Object?> node,
                    AnimationStyle animationStyle,
                  ) {
                    builds += 1;
                    return Text(node.content.toString());
                  },
            ),
          ],
        ),
      );
    }

    await tester.pumpWidget(buildTree(const Duration(milliseconds: 400)));
    controller.expandNode(child);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(buildTree(const Duration(milliseconds: 200)));
    controller.collapseNode(parent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 210));
    expect(controller.isActive(child), isFalse);
    builds = 0;
    layouts = 0;
    await tester.pump(const Duration(milliseconds: 50));
    expect(<int>[builds, layouts, tester.binding.transientCallbackCount], <int>[0, 0, 0]);
  });

  testWidgets('TreeSliver skips animation segments beyond the laid out children', (
    WidgetTester tester,
  ) async {
    final controller = TreeSliverController();
    final tree = List<TreeSliverNode<String>>.generate(
      100,
      (int i) => TreeSliverNode<String>(
        'Row $i',
        children: <TreeSliverNode<String>>[TreeSliverNode<String>('Child $i')],
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Opacity(
          opacity: 0.0,
          child: CustomScrollView(
            slivers: <Widget>[TreeSliver<String>(tree: tree, controller: controller)],
          ),
        ),
      ),
    );
    controller.toggleNode(tree[80]);
    controller.toggleNode(tree[90]);
    await tester.pump();
    expect(find.text('Row 0').hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('TreeSliver allows removing the last root during expansion', (
    WidgetTester tester,
  ) async {
    final controller = TreeSliverController();
    final tree = <TreeSliverNode<String>>[
      TreeSliverNode<String>(
        'Root',
        children: <TreeSliverNode<String>>[TreeSliverNode<String>('Child')],
      ),
    ];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: <Widget>[
            TreeSliver<String>(
              tree: tree,
              controller: controller,
              onNodeToggle: (TreeSliverNode<Object?> node) => tree.clear(),
            ),
          ],
        ),
      ),
    );
    controller.toggleNode(tree.single);
    await tester.pumpAndSettle();
    expect(find.text('Root'), findsNothing);
  });

  testWidgets('TreeSliver can handle rapid taps while collapsing', (WidgetTester tester) async {
    // Regression test for https://github.com/flutter/flutter/issues/170757.
    final controller = TreeSliverController();
    final parent = TreeSliverNode<String>(
      'Second',
      children: <TreeSliverNode<String>>[
        TreeSliverNode<String>(
          'alpha',
          children: <TreeSliverNode<String>>[
            TreeSliverNode<String>('uno'),
            TreeSliverNode<String>('dos'),
            TreeSliverNode<String>('tres'),
          ],
        ),
        TreeSliverNode<String>('beta'),
        TreeSliverNode<String>('kappa'),
      ],
    );
    final tree = <TreeSliverNode<String>>[
      TreeSliverNode<String>('First'),
      parent,
      TreeSliverNode<String>(
        'Third',
        expanded: true,
        children: <TreeSliverNode<String>>[
          TreeSliverNode<String>('gamma'),
          TreeSliverNode<String>('delta'),
          TreeSliverNode<String>('epsilon'),
        ],
      ),
      TreeSliverNode<String>('Fourth'),
    ];

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return CustomScrollView(
              slivers: <Widget>[
                TreeSliver<String>(
                  tree: tree,
                  controller: controller,
                  treeNodeBuilder:
                      (
                        BuildContext context,
                        TreeSliverNode<Object?> node,
                        AnimationStyle animationStyle,
                      ) {
                        return GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () => setState(() => controller.toggleNode(node)),
                          child: TreeSliver.defaultTreeNodeBuilder(context, node, animationStyle),
                        );
                      },
                ),
              ],
            );
          },
        ),
      ),
    );

    final Offset position = tester.getCenter(find.text('Second'));
    await tester.tapAt(position);
    await tester.pumpAndSettle();
    expect(find.text('alpha'), findsOneWidget);

    await tester.tapAt(position);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    // The collapsing child overlaps the parent, but is clipped below its trailing edge.
    expect(tester.getRect(find.text('alpha')).contains(position), isTrue);
    expect(find.text('Second').hitTestable(), findsOneWidget);
    await tester.tapAt(position);
    // Another pointer can arrive before the next layout.
    expect(find.text('Second').hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();

    expect(parent.isExpanded, isTrue);
    expect(parent.children.first.isExpanded, isFalse);
    expect(find.text('alpha'), findsOneWidget);
    expect(find.text('Fourth'), findsOneWidget);
  });

  for (final childStartsFirst in <bool>[false, true]) {
    final animationOrder = childStartsFirst ? 'child' : 'parent';
    testWidgets(
      'Hidden node animations do not move visible nodes ($animationOrder animates first)',
      (WidgetTester tester) async {
        final controller = TreeSliverController();
        final child = TreeSliverNode<String>(
          'Child',
          children: <TreeSliverNode<String>>[TreeSliverNode<String>('Grandchild')],
        );
        final parent = TreeSliverNode<String>(
          'Parent',
          expanded: true,
          children: <TreeSliverNode<String>>[child],
        );

        Widget buildTree(Duration duration) {
          return Directionality(
            textDirection: TextDirection.ltr,
            child: CustomScrollView(
              slivers: <Widget>[
                TreeSliver<String>(
                  tree: <TreeSliverNode<String>>[parent, TreeSliverNode<String>('Tail')],
                  controller: controller,
                  toggleAnimationStyle: AnimationStyle(curve: Curves.linear, duration: duration),
                  treeNodeBuilder:
                      (
                        BuildContext context,
                        TreeSliverNode<Object?> node,
                        AnimationStyle animationStyle,
                      ) {
                        return Text(node.content.toString());
                      },
                ),
              ],
            ),
          );
        }

        await tester.pumpWidget(buildTree(Duration(milliseconds: childStartsFirst ? 400 : 200)));
        if (childStartsFirst) {
          controller.expandNode(child);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          // Keep the child's existing controller, but give the parent's new
          // controller a shorter duration so its collapse completes first.
          await tester.pumpWidget(buildTree(const Duration(milliseconds: 200)));
          controller.collapseNode(parent);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 210));
        } else {
          controller.collapseNode(parent);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          controller.expandNode(child);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 160));
        }

        // The parent's collapse has finished while its child is still expanding.
        expect(tester.takeException(), isNull);
        expect(controller.isActive(child), isFalse);
        expect(find.text('Child'), findsNothing);
        expect(tester.getTopLeft(find.text('Tail')).dy, 40.0);

        // Advance the child's unfinished animation while it is hidden.
        await tester.pump(const Duration(milliseconds: 20));
        expect(tester.takeException(), isNull);
        expect(tester.getTopLeft(find.text('Tail')).dy, 40.0);
        expect(tester.binding.transientCallbackCount, 0);

        // Reopening the parent preserves its child's expanded state.
        controller.expandNode(parent);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(controller.isActive(child), isTrue);
        expect(find.text('Grandchild'), findsOneWidget);
        expect(tester.getTopLeft(find.text('Tail')).dy, 120.0);
      },
    );
  }
}
