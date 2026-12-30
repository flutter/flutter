// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'rendering_tester.dart';

void main() {
  TestRenderingFlutterBinding.ensureInitialized();

  test('semantics size updates when layout size changes', () {
    // The parent won't use child's size, so child is a relayout boundary.
    // The child also sets itself as a semantic boundary.
    final child = RenderTestLayoutSemanticsBoundary();
    child.isSemanticBoundary = true;
    final parent = RenderTestParent(child: child);

    TestRenderingFlutterBinding.instance.pipelineOwner.ensureSemantics();
    layout(parent, phase: EnginePhase.flushSemantics);

    // Verify initial state.
    expect(child.size, const Size(100.0, 100.0));
    expect(child.debugSemantics!.rect, const Rect.fromLTWH(0.0, 0.0, 100.0, 100.0));

    // Change size.
    child.targetSize = const Size(200.0, 200.0);
    child.markNeedsLayout();

    pumpFrame(phase: EnginePhase.flushSemantics);

    // Verify updated state.
    expect(child.size, const Size(200.0, 200.0));
    expect(child.debugSemantics!.rect, const Rect.fromLTWH(0.0, 0.0, 200.0, 200.0));
  });

  test('semantics blocksemantics corner case', () {
    final child = RenderTestLayoutSemanticsBoundary();
    final middle1 = RenderTestParent(child: child);
    middle1.isSemanticBoundary = true;
    middle1.explicitChildNode = true;
    final middle2 = RenderTestParent(child: middle1);
    final parent = RenderTestMultiChildParent(children: [middle2]);
    parent.explicitChildNode = true;

    TestRenderingFlutterBinding.instance.pipelineOwner.ensureSemantics();
    layout(parent, phase: EnginePhase.flushSemantics);

    // Verify initial state.
    expect(child.size, const Size(100.0, 100.0));
    expect(child.debugSemantics!.rect, const Rect.fromLTWH(0.0, 0.0, 100.0, 100.0));
    middle1.markNeedsLayout();
    middle2.markNeedsLayout();
    child.markNeedsLayout();

    final child2 = RenderBlockSemanticsBoundary();
    parent.add(child2);
    pumpFrame(phase: EnginePhase.flushSemantics);

    middle1.markNeedsLayout();
    child.markNeedsLayout();
    pumpFrame(phase: EnginePhase.flushSemantics);
    // Does not crash.
  });

  test('semantics size updates to zero size', () {
    final child = RenderTestLayoutSemanticsBoundary();
    child.isSemanticBoundary = true;
    final parent = RenderTestParent(child: child);
    parent.isSemanticBoundary = true;

    TestRenderingFlutterBinding.instance.pipelineOwner.ensureSemantics();
    layout(parent, phase: EnginePhase.flushSemantics);

    // Verify initial state.
    expect(child.size, const Size(100.0, 100.0));
    expect(child.debugSemantics!.rect, const Rect.fromLTWH(0.0, 0.0, 100.0, 100.0));

    // Change size.
    child.targetSize = Size.zero;
    child.markNeedsLayout();

    pumpFrame(phase: EnginePhase.flushSemantics);
  });

  test('semantics updates when child changes in RenderTestLastChildSemanticsMultiChildParent', () {
    final childOfChild = RenderTestLayoutSemanticsBoundary();
    final originalChild = RenderTestParent(child: childOfChild);
    originalChild.isSemanticBoundary = true;
    originalChild.explicitChildNode = true;

    final parent = RenderTestLastChildSemanticsMultiChildParent(
      children: <RenderBox>[originalChild],
    );
    parent.explicitChildNode = true;

    TestRenderingFlutterBinding.instance.pipelineOwner.ensureSemantics();
    // RenderTestLastChildSemanticsMultiChildParent is the parent.
    layout(parent, phase: EnginePhase.flushSemantics);

    final SemanticsNode parentSemantics = parent.debugSemantics!;

    // Initial state: exposes originalChild.
    expect(parentSemantics.childrenCount, 1);

    // Add new child.
    final newChild = RenderTestLayoutSemanticsBoundary();
    newChild.isSemanticBoundary = true;
    parent.add(newChild);

    pumpFrame(phase: EnginePhase.flushSemantics);

    // This adds originalChild to the dirty list, but shouldn't be updated.
    childOfChild.markNeedsLayout();
    pumpFrame(phase: EnginePhase.flushSemantics);

    // Remove the new child.
    parent.remove(newChild);

    pumpFrame(phase: EnginePhase.flushSemantics);

    // State after removal: exposes originalChild again.
    expect(parentSemantics.childrenCount, 1);
  });

  test('Skip update for invisible child being dropped from tree', () {
    final child = RenderTestLayoutSemanticsBoundary();
    child.isSemanticBoundary = true;
    child.targetSize = Size.zero; // Geometry will be invisible.

    final parent = RenderTestParentUsesSize(child: child);
    parent.isSemanticBoundary = true;
    parent.explicitChildNode = true;

    final grandParent = RenderTestLastChildSemanticsMultiChildParent(children: <RenderBox>[parent]);
    grandParent.explicitChildNode = true;

    TestRenderingFlutterBinding.instance.pipelineOwner.ensureSemantics();
    layout(grandParent, phase: EnginePhase.flushSemantics);

    // Initial state: grandParent visits parent (because parent is the last child).
    // parent visits child. Thus all nodes are in the semantics tree.
    expect(grandParent.debugSemantics!.childrenCount, 1);

    // To trigger the scenario, we need grandParent to drop parent,
    // explicitly marking parent and child as needing semantics update.
    parent.markNeedsLayout();
    child.markNeedsLayout();

    // Adding a new child to grandParent makes it the new `lastChild`.
    // Because grandParent only visits `lastChild` in `visitChildrenForSemantics`,
    // the original `parent` and `child` will be dropped from the semantics tree
    // without their parentDataDirty flags being cleared during the update phase.
    final newChild = RenderTestLayoutSemanticsBoundary();
    newChild.isSemanticBoundary = true;
    grandParent.add(newChild);

    pumpFrame(phase: EnginePhase.flushSemantics);
  });

  test('semantics geometry updates when dropped child with dirty parent data rejoins the semantics tree', () {
    final greatGrandChild = RenderTestParent();
    greatGrandChild.explicitChildNode = true;

    final grandChild = RenderTestTransformParent(child: greatGrandChild);
    grandChild.explicitChildNode = true;

    final child = RenderTestParent(child: grandChild);
    child.explicitChildNode = true;

    final container = RenderTestParent(child: child);
    container.explicitChildNode = true;

    final root = RenderTestLastChildSemanticsMultiChildParent(children: <RenderBox>[container]);
    root.explicitChildNode = true;

    TestRenderingFlutterBinding.instance.pipelineOwner.ensureSemantics();
    layout(root, phase: EnginePhase.flushSemantics);

    // Initial state: root visits container, child, grandChild, and greatGrandChild.
    expect(root.debugSemantics!.childrenCount, 1);
    expect(greatGrandChild.debugSemantics!.transform, null);

    // To trigger the scenario:
    // Mark greatGrandChild as needing semantics update (setting parentData = null, parentDataDirty = true).
    greatGrandChild.markNeedsSemanticsUpdate();

    // Adding a new child to root makes it drop container and its subtree from semantics tree.
    final newChild = RenderTestLayoutSemanticsBoundary();
    newChild.isSemanticBoundary = true;
    root.add(newChild);

    pumpFrame(phase: EnginePhase.flushSemantics);

    // Verify container and subtree were dropped.
    expect(root.debugSemantics!.childrenCount, 1);
    final children = <SemanticsNode>[];
    root.debugSemantics!.visitChildren((SemanticsNode child) {
      children.add(child);
      return true;
    });
    expect(children.single, newChild.debugSemantics);

    // Update grandChild's transform and remove newChild so subtree rejoins the semantics tree.
    grandChild.transform = Matrix4.translationValues(20.0, 30.0, 0.0);
    root.remove(newChild);

    pumpFrame(phase: EnginePhase.flushSemantics);

    // Verify greatGrandChild is back in the semantics tree and its geometry was updated with transform.
    expect(root.debugSemantics!.childrenCount, 1);
    expect(greatGrandChild.debugSemantics!.transform, Matrix4.translationValues(20.0, 30.0, 0.0));
  });

  test('semantics transform updates when a child moves without changing its size', () {
    final first = RenderTestLayoutSemanticsBoundary()..targetSize = const Size(100.0, 40.0);
    final second = RenderTestLayoutSemanticsBoundary()
      ..targetSize = const Size(100.0, 20.0)
      ..isSemanticBoundary = true;
    // The parent forms a semantics node and is a relayout boundary, so only the
    // parent is laid out again, not the render object above it.
    final parent = RenderTestColumnParent(children: <RenderBox>[first, second]);

    TestRenderingFlutterBinding.instance.pipelineOwner.ensureSemantics();
    layout(parent, phase: EnginePhase.flushSemantics);
    expect(second.debugSemantics!.transform, Matrix4.translationValues(0.0, 40.0, 0.0));

    // The second child moves down, its size stays the same.
    first.targetSize = const Size(100.0, 70.0);
    first.markNeedsLayout();
    pumpFrame(phase: EnginePhase.flushSemantics);

    expect(second.debugSemantics!.transform, Matrix4.translationValues(0.0, 70.0, 0.0));
  });

  test('semantics transform updates when only the device pixel ratio changes', () {
    final RenderView renderView = TestRenderingFlutterBinding.instance.renderView;
    final child = RenderTestLayoutSemanticsBoundary()..isSemanticBoundary = true;

    TestRenderingFlutterBinding.instance.pipelineOwner.ensureSemantics();
    layout(child, phase: EnginePhase.flushSemantics);

    final ViewConfiguration oldConfiguration = renderView.configuration;
    addTearDown(() => renderView.configuration = oldConfiguration);
    void setDevicePixelRatio(double devicePixelRatio) {
      renderView.configuration = ViewConfiguration(
        logicalConstraints: oldConfiguration.logicalConstraints,
        physicalConstraints: oldConfiguration.logicalConstraints * devicePixelRatio,
        devicePixelRatio: devicePixelRatio,
      );
      pumpFrame(phase: EnginePhase.flushSemantics);
    }

    // The scale from the logical pixels of the child to physical pixels.
    double scale() => child.debugSemantics!.transform?.getMaxScaleOnAxis() ?? 1.0;

    setDevicePixelRatio(2.0);
    final Size logicalSize = renderView.size;
    expect(scale(), 2.0);

    setDevicePixelRatio(3.0);
    expect(renderView.size, logicalSize);
    expect(scale(), 3.0);
  });

  test('semantics clip of an overflowing child updates when its parent moves', () {
    final spacer = RenderTestLayoutSemanticsBoundary()..targetSize = const Size(100.0, 120.0);
    final overflowing = RenderTestLayoutSemanticsBoundary()
      ..targetSize = const Size(100.0, 150.0)
      ..isSemanticBoundary = true;
    final moving = RenderConstrainedBox(
      additionalConstraints: const BoxConstraints.tightFor(width: 100.0, height: 50.0),
      child: RenderSemanticsAnnotations(
        container: true,
        explicitChildNodes: true,
        properties: const SemanticsProperties(label: 'moving'),
        textDirection: TextDirection.ltr,
        child: RenderConstrainedOverflowBox(
          alignment: Alignment.topLeft,
          textDirection: TextDirection.ltr,
          minHeight: 0.0,
          maxHeight: 150.0,
          child: overflowing,
        ),
      ),
    );
    final column = RenderTestColumnParent(children: <RenderBox>[spacer, moving]);

    TestRenderingFlutterBinding.instance.pipelineOwner.ensureSemantics();
    layout(
      RenderClipRect(child: column),
      constraints: BoxConstraints.tight(const Size(100.0, 200.0)),
      phase: EnginePhase.flushSemantics,
    );
    // The child starts at 120 and is cut off at 200.
    expect(overflowing.debugSemantics!.rect, const Rect.fromLTWH(0.0, 0.0, 100.0, 80.0));

    // The parent keeps its size and is never clipped, but its child now fits.
    spacer.targetSize = const Size(100.0, 20.0);
    spacer.markNeedsLayout();
    pumpFrame(phase: EnginePhase.flushSemantics);

    expect(overflowing.debugSemantics!.rect, const Rect.fromLTWH(0.0, 0.0, 100.0, 150.0));
  });

  test('visitChildrenForSemantics throws descriptive FlutterError for never-laid-out child', () {
    final child = RenderTestLayoutSemanticsBoundary()..isSemanticBoundary = true;
    final gate = RenderTestGate(child: child, layoutChild: false);

    final SemanticsHandle handle = TestRenderingFlutterBinding.instance.pipelineOwner
        .ensureSemantics();
    addTearDown(() {
      TestRenderingFlutterBinding.instance.renderView.child = null;
      TestRenderingFlutterBinding.instance.drawFrame();
      handle.dispose();
    });

    expect(
      () => layout(gate, phase: EnginePhase.flushSemantics),
      throwsA(
        isA<FlutterError>().having(
          (FlutterError e) => e.message,
          'message',
          allOf(
            contains('A RenderObject visited by visitChildrenForSemantics still needs layout.'),
            contains('RenderTestGate'),
            contains('RenderTestLayoutSemanticsBoundary'),
            contains('visitChildrenForSemantics'),
          ),
        ),
      ),
    );
  });

  test('visitChildrenForSemantics throws descriptive FlutterError for layout-dirty child', () {
    final child = RenderTestLayoutSemanticsBoundary()..isSemanticBoundary = true;
    final gate = RenderTestGate(child: child);

    final SemanticsHandle handle = TestRenderingFlutterBinding.instance.pipelineOwner
        .ensureSemantics();
    addTearDown(() {
      TestRenderingFlutterBinding.instance.renderView.child = null;
      TestRenderingFlutterBinding.instance.drawFrame();
      handle.dispose();
    });
    layout(gate, phase: EnginePhase.flushSemantics);
    expect(child.debugSemantics, isNotNull);

    // Gate stops laying out its child, then the child is marked needing layout
    // while still exposed by visitChildrenForSemantics.
    gate.layoutChild = false;
    pumpFrame(phase: EnginePhase.flushSemantics);

    child.markNeedsLayout();
    expect(
      () => pumpFrame(phase: EnginePhase.flushSemantics),
      throwsA(
        isA<FlutterError>().having(
          (FlutterError e) => e.message,
          'message',
          allOf(
            contains('A RenderObject visited by visitChildrenForSemantics still needs layout.'),
            contains('RenderTestGate'),
            contains('RenderTestLayoutSemanticsBoundary'),
            contains('visitChildrenForSemantics'),
          ),
        ),
      ),
    );
  });

  test('visitChildrenForSemantics throws descriptive FlutterError when a layout-dirty child is newly admitted', () {
    final leaf = RenderTestLayoutSemanticsBoundary()..isSemanticBoundary = true;
    final gate = RenderTestGate(child: leaf, includeInSemantics: false, isSemanticBoundary: true);

    final SemanticsHandle handle = TestRenderingFlutterBinding.instance.pipelineOwner
        .ensureSemantics();
    addTearDown(() {
      TestRenderingFlutterBinding.instance.renderView.child = null;
      TestRenderingFlutterBinding.instance.drawFrame();
      handle.dispose();
    });
    layout(gate, phase: EnginePhase.flushSemantics);

    // Gate stops laying out leaf while omitting it from semantics.
    gate.layoutChild = false;
    pumpFrame(phase: EnginePhase.flushSemantics);

    // Mark leaf layout-dirty and newly admit it into visitChildrenForSemantics.
    leaf.markNeedsLayout();
    gate.includeInSemantics = true;
    expect(
      () => pumpFrame(phase: EnginePhase.flushSemantics),
      throwsA(
        isA<FlutterError>().having(
          (FlutterError e) => e.message,
          'message',
          allOf(
            contains('A RenderObject visited by visitChildrenForSemantics still needs layout.'),
            contains('RenderTestGate'),
            contains('RenderTestLayoutSemanticsBoundary'),
          ),
        ),
      ),
    );
  });

  test('layout-dirty BlockSemantics grandchild does not block earlier dirty sibling in isBlockingPreviousSibling', () {
    final dirtySibling = RenderTestLayoutSemanticsBoundary()..isSemanticBoundary = true;
    final dirtyBlocker = RenderBlockSemanticsBoundary();
    final gate = RenderTestGate(child: dirtyBlocker);
    final parent = RenderTestSkipFirstChildMultiChildParent(
      children: <RenderBox>[dirtySibling, gate],
    )..explicitChildNode = true;

    final SemanticsHandle handle = TestRenderingFlutterBinding.instance.pipelineOwner
        .ensureSemantics();
    addTearDown(() {
      TestRenderingFlutterBinding.instance.renderView.child = null;
      TestRenderingFlutterBinding.instance.drawFrame();
      handle.dispose();
    });
    layout(parent, phase: EnginePhase.flushSemantics);

    parent.skipFirstChildLayout = true;
    gate.layoutChild = false;
    pumpFrame(phase: EnginePhase.flushSemantics);

    dirtySibling.markNeedsLayout();
    dirtyBlocker.markNeedsLayout();
    gate.markNeedsSemanticsUpdate();
    expect(
      () => pumpFrame(phase: EnginePhase.flushSemantics),
      throwsA(
        isA<FlutterError>().having(
          (FlutterError e) => e.message,
          'message',
          allOf(
            contains('A RenderObject visited by visitChildrenForSemantics still needs layout.'),
            contains('RenderTestSkipFirstChildMultiChildParent'),
            contains('RenderTestLayoutSemanticsBoundary'),
          ),
        ),
      ),
    );
  });

  test('visitChildrenForSemantics throws descriptive FlutterError for layout-dirty BlockSemantics child', () {
    final blocking = RenderBlockSemanticsBoundary();
    final gate = RenderTestGate(child: blocking);
    final sibling = RenderTestLayoutSemanticsBoundary()..isSemanticBoundary = true;
    final parent = RenderTestMultiChildParent(children: <RenderBox>[sibling, gate])
      ..explicitChildNode = true;

    final SemanticsHandle handle = TestRenderingFlutterBinding.instance.pipelineOwner
        .ensureSemantics();
    addTearDown(() {
      TestRenderingFlutterBinding.instance.renderView.child = null;
      TestRenderingFlutterBinding.instance.drawFrame();
      handle.dispose();
    });
    layout(parent, phase: EnginePhase.flushSemantics);

    gate.layoutChild = false;
    pumpFrame(phase: EnginePhase.flushSemantics);

    blocking.markNeedsLayout();
    expect(
      () => pumpFrame(phase: EnginePhase.flushSemantics),
      throwsA(
        isA<FlutterError>().having(
          (FlutterError e) => e.message,
          'message',
          allOf(
            contains('A RenderObject visited by visitChildrenForSemantics still needs layout.'),
            contains('RenderTestGate'),
            contains('RenderBlockSemanticsBoundary'),
          ),
        ),
      ),
    );
  });

  test('layout-dirty child behind a clean BlockSemantics sibling does not throw', () {
    final child = RenderTestLayoutSemanticsBoundary()..isSemanticBoundary = true;
    final gate = RenderTestGate(child: child);
    final blocker = RenderBlockSemanticsBoundary();
    final parent = RenderTestMultiChildParent(children: <RenderBox>[gate, blocker])
      ..explicitChildNode = true;

    final SemanticsHandle handle = TestRenderingFlutterBinding.instance.pipelineOwner
        .ensureSemantics();
    addTearDown(() {
      TestRenderingFlutterBinding.instance.renderView.child = null;
      TestRenderingFlutterBinding.instance.drawFrame();
      handle.dispose();
    });
    layout(parent, phase: EnginePhase.flushSemantics);

    gate.layoutChild = false;
    pumpFrame(phase: EnginePhase.flushSemantics);

    child.markNeedsLayout();
    pumpFrame(phase: EnginePhase.flushSemantics);
    expect(child.debugNeedsLayout, isTrue);
  });

  test('direct layout-dirty sibling behind a clean BlockSemantics sibling does not throw', () {
    final child = RenderTestLayoutSemanticsBoundary()..isSemanticBoundary = true;
    final blocker = RenderBlockSemanticsBoundary();
    final parent = RenderTestSkipFirstChildMultiChildParent(children: <RenderBox>[child, blocker])
      ..explicitChildNode = true;

    final SemanticsHandle handle = TestRenderingFlutterBinding.instance.pipelineOwner
        .ensureSemantics();
    addTearDown(() {
      TestRenderingFlutterBinding.instance.renderView.child = null;
      TestRenderingFlutterBinding.instance.drawFrame();
      handle.dispose();
    });
    layout(parent, phase: EnginePhase.flushSemantics);

    parent.skipFirstChildLayout = true;
    child.markNeedsLayout();
    pumpFrame(phase: EnginePhase.flushSemantics);
    expect(child.debugNeedsLayout, isTrue);
  });

  test('omitting unlaid-out child from visitChildrenForSemantics succeeds and rejoins cleanly', () {
    final child = RenderTestLayoutSemanticsBoundary()..isSemanticBoundary = true;
    final gate = RenderTestGate(child: child, isSemanticBoundary: true);

    final SemanticsHandle handle = TestRenderingFlutterBinding.instance.pipelineOwner
        .ensureSemantics();
    addTearDown(() {
      TestRenderingFlutterBinding.instance.renderView.child = null;
      TestRenderingFlutterBinding.instance.drawFrame();
      handle.dispose();
    });
    layout(gate, phase: EnginePhase.flushSemantics);
    expect(gate.debugSemantics!.childrenCount, 1);
    expect(child.debugSemantics!.rect, const Rect.fromLTWH(0.0, 0.0, 100.0, 100.0));

    // Stop laying out child AND omit it from visitChildrenForSemantics.
    gate
      ..layoutChild = false
      ..includeInSemantics = false;
    pumpFrame(phase: EnginePhase.flushSemantics);
    expect(gate.debugSemantics!.childrenCount, 0);

    child
      ..targetSize = const Size(200.0, 150.0)
      ..markNeedsLayout();
    pumpFrame(phase: EnginePhase.flushSemantics);
    expect(child.debugNeedsLayout, isTrue);
    expect(gate.debugSemantics!.childrenCount, 0);

    // Resume laying out child and exposing it in visitChildrenForSemantics.
    gate
      ..layoutChild = true
      ..includeInSemantics = true;
    pumpFrame(phase: EnginePhase.flushSemantics);
    expect(child.debugNeedsLayout, isFalse);
    expect(gate.debugSemantics!.childrenCount, 1);
    expect(child.debugSemantics!.rect, const Rect.fromLTWH(0.0, 0.0, 200.0, 150.0));
  });
}

class RenderTestTransformParent extends RenderBox with RenderObjectWithChildMixin<RenderBox> {
  RenderTestTransformParent({RenderBox? child}) {
    this.child = child;
  }

  bool isSemanticBoundary = false;
  bool explicitChildNode = false;
  Matrix4? transform = Matrix4.identity();

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = isSemanticBoundary;
    config.explicitChildNodes = explicitChildNode;
    config.label = 'Transform Parent';
    config.textDirection = TextDirection.ltr;
  }

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! BoxParentData) {
      child.parentData = BoxParentData();
    }
  }

  @override
  void performLayout() {
    if (child != null) {
      child!.layout(constraints.loosen());
    }
    size = constraints.biggest;
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (this.transform != null) {
      transform.multiply(this.transform!);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) {
      if (transform != null) {
        context.pushTransform(needsCompositing, offset, transform!, (
          PaintingContext context,
          Offset offset,
        ) {
          context.paintChild(child!, offset);
        });
      } else {
        context.paintChild(child!, offset);
      }
    }
  }
}

class RenderTestParentUsesSize extends RenderTestParent {
  RenderTestParentUsesSize({super.child});

  @override
  void performLayout() {
    if (child != null) {
      child!.layout(constraints.loosen(), parentUsesSize: true);
    }
    size = constraints.biggest;
  }
}

class RenderTestParent extends RenderBox with RenderObjectWithChildMixin<RenderBox> {
  RenderTestParent({RenderBox? child}) {
    this.child = child;
  }
  bool isSemanticBoundary = false;
  bool explicitChildNode = false;

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! BoxParentData) {
      child.parentData = BoxParentData();
    }
  }

  @override
  void performLayout() {
    if (child != null) {
      child!.layout(constraints.loosen());
    }
    size = constraints.biggest;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) {
      context.paintChild(child!, offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (child != null) {
      return child!.hitTest(result, position: position);
    }
    return false;
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.explicitChildNodes = explicitChildNode;
    config.isSemanticBoundary = isSemanticBoundary;
    config.label = 'Test Parent';
    config.textDirection = TextDirection.ltr;
  }
}

class TestParentData extends ContainerBoxParentData<RenderBox> {}

class RenderTestMultiChildParent extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, TestParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, TestParentData> {
  RenderTestMultiChildParent({List<RenderBox>? children}) {
    if (children != null) {
      addAll(children);
    }
  }

  bool explicitChildNode = false;

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! TestParentData) {
      child.parentData = TestParentData();
    }
  }

  @override
  void performLayout() {
    RenderBox? child = firstChild;
    while (child != null) {
      child.layout(constraints.loosen());
      child = childAfter(child);
    }
    size = constraints.biggest;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = true;
    config.explicitChildNodes = explicitChildNode;
    config.label = 'Test Parent';
    config.textDirection = TextDirection.ltr;
  }
}

class RenderTestColumnParent extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, TestParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, TestParentData> {
  RenderTestColumnParent({List<RenderBox>? children}) {
    if (children != null) {
      addAll(children);
    }
  }

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! TestParentData) {
      child.parentData = TestParentData();
    }
  }

  @override
  void performLayout() {
    var top = 0.0;
    RenderBox? child = firstChild;
    while (child != null) {
      child.layout(constraints.loosen(), parentUsesSize: true);
      (child.parentData! as TestParentData).offset = Offset(0.0, top);
      top += child.size.height;
      child = childAfter(child);
    }
    size = constraints.biggest;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = true;
    config.explicitChildNodes = true;
    config.label = 'Test Parent';
    config.textDirection = TextDirection.ltr;
  }
}

class RenderTestLastChildSemanticsMultiChildParent extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, TestParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, TestParentData> {
  RenderTestLastChildSemanticsMultiChildParent({List<RenderBox>? children}) {
    if (children != null) {
      addAll(children);
    }
  }

  bool explicitChildNode = false;

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! TestParentData) {
      child.parentData = TestParentData();
    }
  }

  @override
  void performLayout() {
    RenderBox? child = firstChild;
    while (child != null) {
      child.layout(constraints.loosen());
      child = childAfter(child);
    }
    size = constraints.biggest;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = true;
    config.explicitChildNodes = explicitChildNode;
    config.label = 'Test Parent';
    config.textDirection = TextDirection.ltr;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (lastChild != null) {
      visitor(lastChild!);
    }
  }
}

class RenderTestLayoutSemanticsBoundary extends RenderBox {
  Size targetSize = const Size(100.0, 100.0);

  bool isSemanticBoundary = false;

  @override
  void performLayout() {
    size = constraints.constrain(targetSize);
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = isSemanticBoundary;
    config.label = 'Test Node';
    config.textDirection = TextDirection.ltr;
  }
}

class RenderBlockSemanticsBoundary extends RenderBox {
  @override
  void performLayout() {
    size = constraints.constrain(const Size(100, 100));
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = true;
    config.isBlockingSemanticsOfPreviouslyPaintedNodes = true;
    config.label = 'Test Node2';
    config.textDirection = TextDirection.ltr;
  }
}

class RenderTestGate extends RenderBox with RenderObjectWithChildMixin<RenderBox> {
  RenderTestGate({
    RenderBox? child,
    this._layoutChild = true,
    this._includeInSemantics = true,
    this.isSemanticBoundary = false,
  }) {
    this.child = child;
  }

  bool _layoutChild;
  bool get layoutChild => _layoutChild;
  set layoutChild(bool value) {
    if (_layoutChild == value) {
      return;
    }
    _layoutChild = value;
    markNeedsLayout();
  }

  bool _includeInSemantics;
  bool get includeInSemantics => _includeInSemantics;
  set includeInSemantics(bool value) {
    if (_includeInSemantics == value) {
      return;
    }
    _includeInSemantics = value;
    markNeedsSemanticsUpdate();
  }

  final bool isSemanticBoundary;

  @override
  void performLayout() {
    size = constraints.biggest;
    final RenderBox? child = this.child;
    if (layoutChild && child != null) {
      child.layout(BoxConstraints.loose(constraints.biggest), parentUsesSize: true);
    }
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    final RenderBox? child = this.child;
    if (includeInSemantics && child != null) {
      visitor(child);
    }
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = isSemanticBoundary;
  }

  @override
  void paint(PaintingContext context, Offset offset) {}
}

class RenderTestSkipFirstChildMultiChildParent extends RenderTestMultiChildParent {
  RenderTestSkipFirstChildMultiChildParent({super.children});

  bool skipFirstChildLayout = false;

  @override
  void performLayout() {
    RenderBox? child = firstChild;
    while (child != null) {
      if (!skipFirstChildLayout || child != firstChild) {
        child.layout(constraints.loosen(), parentUsesSize: true);
      }
      child = childAfter(child);
    }
    size = constraints.biggest;
  }
}
