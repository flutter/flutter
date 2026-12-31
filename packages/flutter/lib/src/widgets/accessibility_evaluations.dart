// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'package:flutter/material.dart';
///
/// @docImport 'accessibility_inspector.dart';
/// @docImport 'service_extensions.dart';
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';

import 'binding.dart';
import 'editable_text.dart';
import 'framework.dart';
import 'text.dart';
import 'title.dart';

/// Types of accessibility evaluations that can be performed on the semantics tree.
///
/// Each service extension only supports a subset of these values. The `.name`
/// of supported enum values is used:
/// * As the `type` parameter value in the
///   [WidgetsServiceExtensions.accessibilityEvaluations] service extension
///   (which supports [minimumTapTarget], [labeledTapTarget], and
///   [minimumTextContrast]).
/// * As the `rule` field value in each issue map returned by the
///   [AccessibilityServiceExtensions.getIssuesAndSemanticsTree] service
///   extension (which emits [minimumTapTarget], [labeledTapTarget], and
///   [unlabeledLeafNode]).
enum AccessibilityEvaluationType {
  /// Enforces that all tappable semantics nodes have a minimum size.
  ///
  /// Evaluated by [MinimumTapTargetEvaluation].
  minimumTapTarget,

  /// Enforces that all nodes with a tap or long press action also have a label.
  ///
  /// Evaluated by [LabeledTapTargetEvaluation].
  labeledTapTarget,

  /// Enforces that all text nodes meet minimum color contrast levels.
  ///
  /// Evaluated by [MinimumTextContrastEvaluation].
  minimumTextContrast,

  /// Enforces that all nodes representing non-text controls meet minimum
  /// contrast levels.
  ///
  /// Evaluated by [MinimumNonTextContrastEvaluation].
  minimumNonTextContrast,

  /// Enforces that all leaf semantics nodes have a label, value, hint, or tooltip.
  ///
  /// Evaluated by [UnlabeledLeafNodeEvaluation].
  unlabeledLeafNode,

  /// Enforces that the application has at least one [Title] widget to set the
  /// web page title.
  ///
  /// Evaluated by [TitleEvaluation].
  title,
}

/// Signature for a predicate that determines whether a [SemanticsNode] should
/// be skipped during an [AccessibilityEvaluation].
///
/// Used by [MinimumTapTargetEvaluation.shouldSkipNode] and
/// [MinimumTextContrastEvaluation.shouldSkipNode].
typedef SemanticsNodeSkipPredicate = bool Function(SemanticsNode node);

/// Signature for a predicate that determines whether `paintBounds` is
/// considered off-screen in `window`.
///
/// The `paintBounds` are the text's paint bounds inflated by 4 pixels in the
/// text's coordinate space, then mapped to the logical coordinates of
/// `window`.
///
/// Used by [MinimumTextContrastEvaluation.isNodeOffScreen].
typedef NodeOffScreenPredicate = bool Function(Rect paintBounds, ui.FlutterView window);

/// Signature for a callback that returns the required contrast ratio for text
/// with the given `fontSize` and `bold` setting.
///
/// Used by [MinimumTextContrastEvaluation.targetContrastRatio].
typedef TargetContrastRatioCallback = double Function(double? fontSize, {required bool bold});

/// A violation of a semantics node.
class AccessibilityViolation {
  /// Creates a violation.
  const AccessibilityViolation(this.node, this.reason);

  /// The semantics node that violates the policy.
  final SemanticsNode node;

  /// The reason for the violation.
  final String reason;

  @override
  String toString() => '${objectRuntimeType(this, 'AccessibilityViolation')}($reason)';
}

/// The result of evaluating a widget tree by an [AccessibilityEvaluation].
class AccessibilityEvaluationResult {
  /// Creates an evaluation result with the given [violations].
  const AccessibilityEvaluationResult(this.violations);

  /// A list of violations found. An empty list means the evaluation passed.
  final List<AccessibilityViolation> violations;
}

// Evaluations inspect the semantics tree, so there is nothing to evaluate
// while semantics is disabled or before a frame has built the tree.
void _checkSemanticsEnabled(WidgetsBinding binding) {
  if (!binding.semanticsEnabled) {
    throw FlutterError.fromParts(<DiagnosticsNode>[
      ErrorSummary('Accessibility evaluations require semantics to be enabled.'),
      ErrorHint(
        'Call SemanticsBinding.ensureSemantics, or WidgetTester.ensureSemantics in a '
        'test, before evaluating.',
      ),
    ]);
  }
  for (final RenderView view in binding.renderViews) {
    if (view.owner?.semanticsOwner?.rootSemanticsNode == null) {
      throw FlutterError.fromParts(<DiagnosticsNode>[
        ErrorSummary('Accessibility evaluations require a semantics tree.'),
        ErrorHint(
          'Semantics is enabled, but no frame has been rendered since. Render a frame, '
          'for example with WidgetTester.pump in a test, before evaluating.',
        ),
      ]);
    }
  }
}

/// A class that evaluates a single accessibility rule against the current
/// semantics tree.
///
/// Subclasses implement [evaluate] to inspect the [WidgetsBinding.renderViews]
/// and return an [AccessibilityEvaluationResult] containing any [AccessibilityViolation]s found.
///
/// See also:
///  * [MinimumTapTargetEvaluation], which checks that tappable nodes have a
///    minimum size.
///  * [LabeledTapTargetEvaluation], which enforces that all nodes with a tap or
///    long press action also have a label.
///  * [MinimumTextContrastEvaluation], which verifies that text meets WCAG
///    contrast requirements.
///  * [MinimumNonTextContrastEvaluation], which verifies that non-text controls
///    meet WCAG contrast requirements.
///  * [UnlabeledLeafNodeEvaluation], which enforces that leaf nodes have an
///    accessible label, value, hint, or tooltip.
///  * [TitleEvaluation], which enforces that the application has at least one
///    [Title] widget.
abstract class AccessibilityEvaluation {
  /// A const constructor allows subclasses to be const.
  const AccessibilityEvaluation();

  /// Evaluates whether the current state of [binding] conforms to the rule.
  ///
  /// Semantics must be enabled, for example with
  /// [SemanticsBinding.ensureSemantics], and a frame must have been rendered.
  /// Built-in evaluations throw a [FlutterError] if semantics is not enabled or
  /// if no frame has been rendered since enabling semantics.
  ///
  /// [MinimumTextContrastEvaluation] and [MinimumNonTextContrastEvaluation]
  /// read the pixels of [RenderObject.debugLayer], which is only available in
  /// debug mode, and throw a [FlutterError] outside debug mode. In a widget
  /// test, call them inside `WidgetTester.runAsync`.
  Future<AccessibilityEvaluationResult> evaluate(WidgetsBinding binding);
}

/// {@template flutter.widgets.accessibility_evaluations.minimumTapTarget}
/// Enforces that all tappable semantics nodes have a minimum size.
///
/// Each platform defines its own guidelines for minimum tap areas.
///
/// Scrolling may reveal more of a target that is partly clipped at a
/// scrollable boundary. The missing portion is not counted against the target
/// along an axis that scrolling can reveal.
/// {@endtemplate}
class MinimumTapTargetEvaluation extends AccessibilityEvaluation {
  /// Creates a new [MinimumTapTargetEvaluation].
  const MinimumTapTargetEvaluation({
    required this.size,
    this.shouldSkipNode = defaultShouldSkipNode,
  });

  /// {@template flutter.widgets.accessibility_evaluations.minimumTapTarget.size}
  /// The minimum allowed size of a tappable node.
  /// {@endtemplate}
  final Size size;

  /// A callback that determines whether a [SemanticsNode] should be skipped
  /// during minimum tap target evaluation.
  ///
  /// Defaults to [defaultShouldSkipNode].
  final SemanticsNodeSkipPredicate shouldSkipNode;

  /// The gap between targets to their parent scrollables to be considered valid
  /// tap targets.
  ///
  /// This avoids cases where a tap target is partially scrolled off-screen that
  /// result in a smaller tap area.
  static const double _kMinimumGapToBoundary = 0.001;

  @override
  Future<AccessibilityEvaluationResult> evaluate(WidgetsBinding binding) async {
    _checkSemanticsEnabled(binding);
    final violations = <AccessibilityViolation>[];
    for (final RenderView view in binding.renderViews) {
      final SemanticsNode root = view.owner!.semanticsOwner!.rootSemanticsNode!;
      violations.addAll(_traverse(view.flutterView, root));
    }

    return AccessibilityEvaluationResult(violations);
  }

  List<AccessibilityViolation> _traverse(ui.FlutterView view, SemanticsNode node) {
    final violations = <AccessibilityViolation>[];
    node.visitChildren((SemanticsNode child) {
      violations.addAll(_traverse(view, child));
      return true;
    });
    if (node.isMergedIntoParent) {
      return violations;
    }
    if (shouldSkipNode(node)) {
      return violations;
    }
    Rect paintBounds = node.rect;
    SemanticsNode? current = node;

    // Whether scrolling can reveal more of the target's width and height, in
    // the coordinate space of paintBounds.
    var canRevealWidth = false;
    var canRevealHeight = false;

    while (current != null) {
      final Matrix4? transform = current.transform;
      if (transform != null) {
        if (canRevealWidth || canRevealHeight) {
          (canRevealWidth, canRevealHeight) = _transformAxes(
            transform,
            canRevealWidth,
            canRevealHeight,
          );
        }
        paintBounds = MatrixUtils.transformRect(transform, paintBounds);
      }
      // Only an ancestor can scroll the target out of view. At this point
      // paintBounds is in the parent's coordinate space.
      final SemanticsNode? parent = current.parent;
      if (parent != null && parent.flagsCollection.hasImplicitScrolling) {
        final (bool width, bool height) = _revealableAxes(paintBounds, parent, current);
        canRevealWidth = canRevealWidth || width;
        canRevealHeight = canRevealHeight || height;
        if (canRevealWidth && canRevealHeight) {
          return violations;
        }
      }
      current = parent;
    }

    final Rect viewRect = Offset.zero & view.physicalSize;
    if (_isAtBoundary(paintBounds, viewRect)) {
      return violations;
    }

    // Shrink by device pixel ratio.
    final Size candidateSize = paintBounds.size / view.devicePixelRatio;
    if ((!canRevealWidth && candidateSize.width < size.width - precisionErrorTolerance) ||
        (!canRevealHeight && candidateSize.height < size.height - precisionErrorTolerance)) {
      violations.add(
        AccessibilityViolation(
          node,
          '$node: expected tap target size of at least $size, '
          'but found $candidateSize',
        ),
      );
    }
    return violations;
  }

  /// Returns whether scrolling `scrollable` can reveal more of the width and
  /// the height of `child`, whose bounds are in the scrollable's coordinate
  /// space.
  static (bool, bool) _revealableAxes(
    Rect child,
    SemanticsNode scrollable,
    SemanticsNode viewportChild,
  ) {
    final Rect bounds = _scrollableClipBounds(scrollable.rect, viewportChild);
    final bool atLeft = child.left - bounds.left <= _kMinimumGapToBoundary;
    final bool atRight = bounds.right - child.right <= _kMinimumGapToBoundary;
    final bool atTop = child.top - bounds.top <= _kMinimumGapToBoundary;
    final bool atBottom = bounds.bottom - child.bottom <= _kMinimumGapToBoundary;
    if (!atLeft && !atRight && !atTop && !atBottom) {
      return (false, false);
    }
    final SemanticsData data = scrollable.getSemanticsData();
    final bool scrollLeft = data.hasAction(ui.SemanticsAction.scrollLeft);
    final bool scrollRight = data.hasAction(ui.SemanticsAction.scrollRight);
    final bool scrollUp = data.hasAction(ui.SemanticsAction.scrollUp);
    final bool scrollDown = data.hasAction(ui.SemanticsAction.scrollDown);
    if (!scrollLeft && !scrollRight && !scrollUp && !scrollDown) {
      // A scrollable that is not dragged directly, such as the body of a
      // NestedScrollView, has no directional scroll actions. Its scroll
      // direction is unknown, so any edge may hide part of the target when
      // there is content to scroll to.
      final bool canScroll = (data.scrollExtentMax ?? 0.0) > (data.scrollExtentMin ?? 0.0);
      return (canScroll && (atLeft || atRight), canScroll && (atTop || atBottom));
    }
    // Scroll actions describe finger movement, not viewport movement. For
    // example, scrollRight reveals content clipped at the left edge.
    return (
      (atLeft && scrollRight) || (atRight && scrollLeft),
      (atTop && scrollDown) || (atBottom && scrollUp),
    );
  }

  // Pinned slivers can obscure part of a viewport even though its scrolling
  // semantics pane spans the entire viewport. The clip belongs to the direct
  // child of that pane, which can be an ancestor of the tap target.
  //
  // The viewport insets its paint clip for that overlap, but not its semantics
  // clip. A clip between the viewport and the child, such as a ClipRRect,
  // narrows both. Only edges where the paint clip is strictly inside the
  // semantics clip are therefore obscured by the viewport.
  static Rect _scrollableClipBounds(Rect bounds, SemanticsNode child) {
    final Rect? parentPaintClip = child.parentPaintClipRect;
    final Rect? parentSemanticsClip = child.parentSemanticsClipRect;
    if (parentPaintClip == null ||
        parentSemanticsClip == null ||
        !child.isTagged(RenderViewport.useTwoPaneSemantics)) {
      return bounds;
    }
    final Matrix4? transform = child.transform;
    final Rect paintClip = transform == null
        ? parentPaintClip
        : MatrixUtils.transformRect(transform, parentPaintClip);
    if (paintClip.isEmpty) {
      return bounds;
    }
    final Rect semanticsClip = transform == null
        ? parentSemanticsClip
        : MatrixUtils.transformRect(transform, parentSemanticsClip);
    final double left = paintClip.left - semanticsClip.left > _kMinimumGapToBoundary
        ? math.max(bounds.left, paintClip.left)
        : bounds.left;
    final double top = paintClip.top - semanticsClip.top > _kMinimumGapToBoundary
        ? math.max(bounds.top, paintClip.top)
        : bounds.top;
    final double right = semanticsClip.right - paintClip.right > _kMinimumGapToBoundary
        ? math.min(bounds.right, paintClip.right)
        : bounds.right;
    final double bottom = semanticsClip.bottom - paintClip.bottom > _kMinimumGapToBoundary
        ? math.min(bounds.bottom, paintClip.bottom)
        : bounds.bottom;
    return left < right && top < bottom ? Rect.fromLTRB(left, top, right, bottom) : bounds;
  }

  /// Maps the axes along which scrolling can reveal more of a target through
  /// `transform`.
  ///
  /// For example, a quarter turn swaps the two axes.
  static (bool, bool) _transformAxes(Matrix4 transform, bool width, bool height) {
    bool affects(int row, int column) {
      return transform.entry(row, column).abs() > precisionErrorTolerance ||
          transform.entry(3, column).abs() > precisionErrorTolerance;
    }

    return (
      (width && affects(0, 0)) || (height && affects(0, 1)),
      (width && affects(1, 0)) || (height && affects(1, 1)),
    );
  }

  static bool _isAtBoundary(Rect child, Rect parent) {
    if (child.left - parent.left > _kMinimumGapToBoundary &&
        parent.right - child.right > _kMinimumGapToBoundary &&
        child.top - parent.top > _kMinimumGapToBoundary &&
        parent.bottom - child.bottom > _kMinimumGapToBoundary) {
      return false;
    }
    return true;
  }

  /// {@template flutter.widgets.accessibility_evaluations.minimumTapTarget.shouldSkipNode}
  /// Returns whether [node] should be skipped for minimum tap target
  /// evaluation.
  ///
  /// Skips nodes that are links, hidden, or do not have tap or long-press
  /// actions.
  /// {@endtemplate}
  static bool defaultShouldSkipNode(SemanticsNode node) {
    final SemanticsData data = node.getSemanticsData();
    // Skip node if it has no actions, or is marked as hidden.
    if ((!data.hasAction(ui.SemanticsAction.longPress) &&
            !data.hasAction(ui.SemanticsAction.tap)) ||
        data.flagsCollection.isHidden) {
      return true;
    }
    // Skip links https://www.w3.org/WAI/WCAG21/Understanding/target-size.html
    if (data.flagsCollection.isLink) {
      return true;
    }
    return false;
  }
}

/// {@template flutter.widgets.accessibility_evaluations.labeledTapTarget}
/// Enforces that all nodes with a tap or long press action also have a label.
/// {@endtemplate}
class LabeledTapTargetEvaluation extends AccessibilityEvaluation {
  /// Creates a new [LabeledTapTargetEvaluation].
  const LabeledTapTargetEvaluation();

  @override
  Future<AccessibilityEvaluationResult> evaluate(WidgetsBinding binding) async {
    _checkSemanticsEnabled(binding);
    final violations = <AccessibilityViolation>[];

    for (final RenderView view in binding.renderViews) {
      final SemanticsNode root = view.owner!.semanticsOwner!.rootSemanticsNode!;
      violations.addAll(_traverse(root));
    }

    return AccessibilityEvaluationResult(violations);
  }

  List<AccessibilityViolation> _traverse(SemanticsNode node) {
    final violations = <AccessibilityViolation>[];
    node.visitChildren((SemanticsNode child) {
      violations.addAll(_traverse(child));
      return true;
    });
    if (node.isMergedIntoParent ||
        node.isInvisible ||
        node.flagsCollection.isHidden ||
        node.flagsCollection.isTextField) {
      return violations;
    }
    final SemanticsData data = node.getSemanticsData();
    // Skip node if it has no actions, or is marked as hidden.
    if (!data.hasAction(ui.SemanticsAction.longPress) && !data.hasAction(ui.SemanticsAction.tap)) {
      return violations;
    }
    if ((data.label.isEmpty) && (data.tooltip.isEmpty)) {
      violations.add(
        AccessibilityViolation(
          node,
          '$node: expected tappable node to have semantic label, '
          'but none was found.',
        ),
      );
    }
    return violations;
  }
}

/// Base class for evaluations that verify nodes meet minimum contrast levels.
abstract class _ContrastEvaluation extends AccessibilityEvaluation {
  const _ContrastEvaluation();

  static const double _kContrastTolerance = -0.01;

  SemanticsNodeSkipPredicate get _shouldSkipNode;

  @override
  Future<AccessibilityEvaluationResult> evaluate(WidgetsBinding binding) async {
    if (!kDebugMode) {
      throw FlutterError.fromParts(<DiagnosticsNode>[
        ErrorSummary('Contrast accessibility evaluations are only supported in debug mode.'),
        ErrorDescription(
          'These evaluations inspect RenderObject.debugLayer, which is only '
          'available when assertions are enabled.',
        ),
      ]);
    }
    _checkSemanticsEnabled(binding);
    final violations = <AccessibilityViolation>[];
    for (final RenderView renderView in binding.renderViews) {
      final ContainerLayer? layer = renderView.debugLayer;
      if (layer is! OffsetLayer) {
        continue;
      }
      final SemanticsNode root = renderView.owner!.semanticsOwner!.rootSemanticsNode!;

      final double ratio = 1 / renderView.flutterView.devicePixelRatio;
      final ui.Image image = await layer.toImage(renderView.paintBounds, pixelRatio: ratio);
      try {
        final ByteData byteData = (await image.toByteData())!;
        violations.addAll(_evaluateNode(binding, root, image, byteData, renderView));
      } finally {
        image.dispose();
      }
    }

    return AccessibilityEvaluationResult(violations);
  }

  List<AccessibilityViolation> _evaluateNode(
    WidgetsBinding binding,
    SemanticsNode node,
    ui.Image image,
    ByteData byteData,
    RenderView renderView,
  ) {
    final violations = <AccessibilityViolation>[];

    if (_shouldSkipNodeTraversal(node)) {
      return violations;
    }

    final children = <SemanticsNode>[];
    node.visitChildren((SemanticsNode child) {
      children.add(child);
      return true;
    });
    for (final child in children) {
      violations.addAll(_evaluateNode(binding, child, image, byteData, renderView));
    }

    if (_shouldSkipNode(node)) {
      return violations;
    }

    // Preserve child violations when evaluating an ancestor node.
    violations.addAll(_evaluateNodeContent(binding, node, image, byteData, renderView));
    return violations;
  }

  bool _shouldSkipNodeTraversal(SemanticsNode node) {
    final isDisabled = node.flagsCollection.isEnabled == ui.Tristate.isFalse;
    return node.isInvisible ||
        node.isMergedIntoParent ||
        node.flagsCollection.isHidden ||
        isDisabled;
  }

  List<AccessibilityViolation> _evaluateNodeContent(
    WidgetsBinding binding,
    SemanticsNode node,
    ui.Image image,
    ByteData byteData,
    RenderView renderView,
  );
}

/// {@template flutter.widgets.accessibility_evaluations.minimumTextContrast}
/// Verifies that all nodes that contribute semantics via text meet minimum
/// contrast levels.
///
/// This traverses the semantics tree looking for nodes with values or labels
/// that correspond to a [Text] or [EditableText] widget. Given the background
/// pixels for the area around each widget, it partitions the colors into
/// "light" and "dark" and chooses the most frequently occurring color in each
/// partition as a representative of the foreground and background colors. The
/// contrast ratio is calculated from these colors according to the
/// [WCAG](https://www.w3.org/TR/UNDERSTANDING-WCAG20/visual-audio-contrast-contrast.html#contrast-ratiodef).
/// {@endtemplate}
class MinimumTextContrastEvaluation extends _ContrastEvaluation {
  /// Creates a new [MinimumTextContrastEvaluation].
  ///
  /// [targetContrastRatio] defaults to [defaultTargetContrastRatio],
  /// [shouldSkipNode] defaults to [defaultShouldSkipNode],
  /// and [isNodeOffScreen] defaults to [defaultIsNodeOffScreen].
  const MinimumTextContrastEvaluation({
    this.targetContrastRatio = defaultTargetContrastRatio,
    this.shouldSkipNode = defaultShouldSkipNode,
    this.isNodeOffScreen = defaultIsNodeOffScreen,
  });

  /// A callback that returns the required contrast ratio for the given
  /// `fontSize` and `bold` setting.
  ///
  /// Defaults to [defaultTargetContrastRatio].
  final TargetContrastRatioCallback targetContrastRatio;

  /// A callback that determines whether contrast evaluation should be skipped
  /// for a [SemanticsNode] while still traversing its children.
  ///
  /// Defaults to [defaultShouldSkipNode].
  final SemanticsNodeSkipPredicate shouldSkipNode;

  /// A callback that determines whether a node's `paintBounds` is considered
  /// off-screen in `window`.
  ///
  /// Defaults to [defaultIsNodeOffScreen].
  final NodeOffScreenPredicate isNodeOffScreen;

  @override
  SemanticsNodeSkipPredicate get _shouldSkipNode => shouldSkipNode;

  /// {@template flutter.widgets.accessibility_evaluations.minimumTextContrast.kLargeTextMinimumSize}
  /// The minimum text size considered large for contrast checking.
  ///
  /// Defined by http://www.w3.org/TR/UNDERSTANDING-WCAG20/visual-audio-contrast-contrast.html
  /// {@endtemplate}
  static const int kLargeTextMinimumSize = 18;

  /// {@template flutter.widgets.accessibility_evaluations.minimumTextContrast.kBoldTextMinimumSize}
  /// The minimum text size for bold text to be considered large for contrast
  /// checking.
  ///
  /// Defined by http://www.w3.org/TR/UNDERSTANDING-WCAG20/visual-audio-contrast-contrast.html
  /// {@endtemplate}
  static const int kBoldTextMinimumSize = 14;

  /// {@template flutter.widgets.accessibility_evaluations.minimumTextContrast.kMinimumRatioNormalText}
  /// The minimum contrast ratio for normal text.
  ///
  /// Defined by http://www.w3.org/TR/UNDERSTANDING-WCAG20/visual-audio-contrast-contrast.html
  /// {@endtemplate}
  static const double kMinimumRatioNormalText = 4.5;

  /// {@template flutter.widgets.accessibility_evaluations.minimumTextContrast.kMinimumRatioLargeText}
  /// The minimum contrast ratio for large text.
  ///
  /// Defined by http://www.w3.org/TR/UNDERSTANDING-WCAG20/visual-audio-contrast-contrast.html
  /// {@endtemplate}
  static const double kMinimumRatioLargeText = 3.0;

  static const double _kDefaultFontSize = 12.0;

  /// Returns whether text contrast evaluation should be skipped for [node].
  ///
  /// Skips routes which might have labels, and nodes without any text.
  static bool defaultShouldSkipNode(SemanticsNode node) {
    final SemanticsData data = node.getSemanticsData();
    return data.flagsCollection.scopesRoute ||
        (data.label.trim().isEmpty && data.value.trim().isEmpty);
  }

  /// {@template flutter.widgets.accessibility_evaluations.contrast.isNodeOffScreen}
  /// Returns whether [paintBounds] is off the screen in [window].
  ///
  /// A node is off-screen, and its contrast is not checked, when [paintBounds]
  /// extends more than 50 logical pixels past any edge of [window], even when
  /// the rest of the node is visible. Nodes whose [paintBounds] is more than
  /// 100 logical pixels taller or wider than [window] are therefore never
  /// checked.
  /// {@endtemplate}
  static bool defaultIsNodeOffScreen(Rect paintBounds, ui.FlutterView window) {
    final Size windowLogicalSize = window.physicalSize / window.devicePixelRatio;
    return paintBounds.top < -50.0 ||
        paintBounds.left < -50.0 ||
        paintBounds.bottom > windowLogicalSize.height + 50.0 ||
        paintBounds.right > windowLogicalSize.width + 50.0;
  }

  /// Whether text with the given [fontSize] and [bold] setting counts as large
  /// text for contrast checking.
  ///
  /// Text is large when [fontSize] (defaulting to 12.0 when null) is at least
  /// [kLargeTextMinimumSize], or when [bold] is true and [fontSize] is at least
  /// [kBoldTextMinimumSize].
  static bool isLargeText(double? fontSize, {required bool bold}) {
    final double fontSizeOrDefault = fontSize ?? _kDefaultFontSize;
    return (bold && fontSizeOrDefault >= kBoldTextMinimumSize) ||
        fontSizeOrDefault >= kLargeTextMinimumSize;
  }

  /// {@template flutter.widgets.accessibility_evaluations.minimumTextContrast.targetContrastRatio}
  /// Returns the required contrast ratio for the [fontSize] and [bold] setting.
  ///
  /// Defined by http://www.w3.org/TR/UNDERSTANDING-WCAG20/visual-audio-contrast-contrast.html
  /// {@endtemplate}
  static double defaultTargetContrastRatio(double? fontSize, {required bool bold}) {
    return isLargeText(fontSize, bold: bold) ? kMinimumRatioLargeText : kMinimumRatioNormalText;
  }

  @override
  List<AccessibilityViolation> _evaluateNodeContent(
    WidgetsBinding binding,
    SemanticsNode node,
    ui.Image image,
    ByteData byteData,
    RenderView renderView,
  ) {
    final Element? rootElement = binding.rootElement;
    if (rootElement == null) {
      return <AccessibilityViolation>[];
    }
    final violations = <AccessibilityViolation>[];
    final SemanticsData data = node.getSemanticsData();
    final String text = data.label.isEmpty ? data.value : data.label;
    final Iterable<Element> elements = _collectElementsByText(
      rootElement,
      text,
    ).where((Element element) => _isHitTestable(binding, element, renderView));
    for (final element in elements) {
      violations.addAll(_evaluateElement(node, element, image, byteData, renderView));
    }
    return violations;
  }

  List<AccessibilityViolation> _evaluateElement(
    SemanticsNode node,
    Element element,
    ui.Image image,
    ByteData byteData,
    RenderView renderView,
  ) {
    // Look up inherited text properties to determine text size and weight.
    late bool isBold;
    double? fontSize;

    late final Rect screenBounds;
    late final Rect paintBoundsWithOffset;

    final RenderObject? renderBox = element.renderObject;
    if (renderBox is! RenderBox) {
      throw StateError('Unexpected renderObject type: $renderBox');
    }

    final Matrix4 globalTransform = renderBox.getTransformTo(null);
    paintBoundsWithOffset = MatrixUtils.transformRect(
      globalTransform,
      renderBox.paintBounds.inflate(4.0),
    );

    // The semantics node transform will include root view transform, which is
    // not included in renderBox.getTransformTo(null). Manually multiply the
    // root transform to the global transform.
    final rootTransform = Matrix4.identity();
    renderView.applyPaintTransform(renderView.child!, rootTransform);
    rootTransform.multiply(globalTransform);
    screenBounds = MatrixUtils.transformRect(rootTransform, renderBox.paintBounds);
    Rect nodeBounds = node.rect;
    SemanticsNode? current = node;
    while (current != null) {
      final Matrix4? transform = current.transform;
      if (transform != null) {
        nodeBounds = MatrixUtils.transformRect(transform, nodeBounds);
      }
      current = current.parent;
    }
    final Rect intersection = nodeBounds.intersect(screenBounds);
    if (intersection.width <= 0 || intersection.height <= 0) {
      // Skip this element since it doesn't correspond to the given semantic
      // node.
      return <AccessibilityViolation>[];
    }

    final Widget widget = element.widget;
    final DefaultTextStyle defaultTextStyle = DefaultTextStyle.of(element);
    if (widget is Text) {
      final TextStyle? style = widget.style;
      final TextStyle effectiveTextStyle = style == null || style.inherit
          ? defaultTextStyle.style.merge(widget.style)
          : style;
      isBold = effectiveTextStyle.fontWeight == FontWeight.bold;
      fontSize = effectiveTextStyle.fontSize;
    } else if (widget is EditableText) {
      isBold = widget.style.fontWeight == FontWeight.bold;
      fontSize = widget.style.fontSize;
    } else {
      throw StateError('Unexpected widget type: ${widget.runtimeType}');
    }

    if (isNodeOffScreen(paintBoundsWithOffset, renderView.flutterView)) {
      return <AccessibilityViolation>[];
    }

    final Map<Color, int> colorHistogram = _colorsWithinRect(
      byteData,
      paintBoundsWithOffset,
      image.width,
      image.height,
    );

    // Node was too far off screen.
    if (colorHistogram.isEmpty) {
      return <AccessibilityViolation>[];
    }

    final report = _ContrastReport(colorHistogram);

    final double contrastRatio = report.contrastRatio();
    final double requiredContrastRatio = targetContrastRatio(fontSize, bold: isBold);

    if (contrastRatio - requiredContrastRatio >= _ContrastEvaluation._kContrastTolerance) {
      return <AccessibilityViolation>[];
    }
    return <AccessibilityViolation>[
      AccessibilityViolation(
        node,
        '$node:\n'
        'Expected contrast ratio of at least $requiredContrastRatio '
        'but found ${contrastRatio.toStringAsFixed(2)} '
        'for a font size of $fontSize.\n'
        'The computed colors were:\n'
        'light - ${report.lightColor}, dark - ${report.darkColor}\n'
        'See also: '
        'https://www.w3.org/TR/UNDERSTANDING-WCAG20/visual-audio-contrast-contrast.html',
      ),
    ];
  }
}

/// Verifies that all nodes representing non-text controls meet minimum
/// contrast levels of 3.0.
///
/// The evaluations are defined by the Web Content Accessibility Guidelines,
/// https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html
class MinimumNonTextContrastEvaluation extends _ContrastEvaluation {
  /// Creates a new [MinimumNonTextContrastEvaluation].
  const MinimumNonTextContrastEvaluation();

  /// The minimum contrast ratio for non-text controls.
  ///
  /// Defined by http://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html
  static const double _kMinimumRatioNonText = 3.0;

  @override
  SemanticsNodeSkipPredicate get _shouldSkipNode => _defaultShouldSkipNode;

  static bool _defaultShouldSkipNode(SemanticsNode node) {
    final SemanticsData data = node.getSemanticsData();
    if (data.flagsCollection.scopesRoute) {
      return true;
    }

    final bool isControl =
        data.flagsCollection.isButton ||
        data.flagsCollection.isSlider ||
        data.flagsCollection.isTextField ||
        data.flagsCollection.isChecked != ui.CheckedState.none ||
        data.flagsCollection.isToggled != ui.Tristate.none ||
        data.hasAction(ui.SemanticsAction.tap) ||
        data.hasAction(ui.SemanticsAction.longPress);

    return !isControl;
  }

  @override
  List<AccessibilityViolation> _evaluateNodeContent(
    WidgetsBinding binding,
    SemanticsNode node,
    ui.Image image,
    ByteData byteData,
    RenderView renderView,
  ) {
    final violations = <AccessibilityViolation>[];
    Rect nodeBounds = node.rect;
    SemanticsNode? current = node;
    while (current != null) {
      final Matrix4? transform = current.transform;
      if (transform != null && current.parent != null) {
        nodeBounds = MatrixUtils.transformRect(transform, nodeBounds);
      }
      current = current.parent;
    }

    final double devicePixelRatio = renderView.flutterView.devicePixelRatio;
    final logicalBounds = Rect.fromLTRB(
      nodeBounds.left / devicePixelRatio,
      nodeBounds.top / devicePixelRatio,
      nodeBounds.right / devicePixelRatio,
      nodeBounds.bottom / devicePixelRatio,
    );

    final Rect inflatedBounds = logicalBounds.inflate(4.0);

    if (MinimumTextContrastEvaluation.defaultIsNodeOffScreen(
      inflatedBounds,
      renderView.flutterView,
    )) {
      return violations;
    }

    final Map<Color, int> colorHistogram = _colorsWithinRect(
      byteData,
      inflatedBounds,
      image.width,
      image.height,
    );

    if (colorHistogram.length <= 1) {
      return violations;
    }

    final report = _ContrastReport(colorHistogram);
    final double contrastRatio = report.contrastRatio();

    if (contrastRatio - _kMinimumRatioNonText >= _ContrastEvaluation._kContrastTolerance) {
      return violations;
    }

    violations.add(
      AccessibilityViolation(
        node,
        '$node:\n'
        'Expected non-text control contrast ratio of at least ${_kMinimumRatioNonText.toStringAsFixed(1)} '
        'but found ${contrastRatio.toStringAsFixed(2)}.\n'
        'The computed colors were:\n'
        'light - ${report.lightColor}, dark - ${report.darkColor}\n'
        'See also: '
        'https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html',
      ),
    );
    return violations;
  }
}

class _ContrastReport {
  /// Generates a contrast report given a color histogram.
  ///
  /// The contrast ratio of the most frequent light color and the most
  /// frequent dark color is calculated. Colors are divided into light and
  /// dark colors based on their lightness as an [HSLColor].
  factory _ContrastReport(Map<Color, int> colorHistogram) {
    // To determine the lighter and darker colors, partition the colors
    // by HSL lightness and then choose the mode from each group.
    var totalLightness = 0.0;
    var count = 0;
    for (final MapEntry<Color, int> entry in colorHistogram.entries) {
      totalLightness += HSLColor.fromColor(entry.key).lightness * entry.value;
      count += entry.value;
    }
    final double averageLightness = totalLightness / count;
    assert(!averageLightness.isNaN);

    MapEntry<Color, int>? lightColor;
    MapEntry<Color, int>? darkColor;

    // Find the most frequently occurring light and dark colors.
    for (final MapEntry<Color, int> entry in colorHistogram.entries) {
      final double lightness = HSLColor.fromColor(entry.key).lightness;
      final int count = entry.value;
      if (lightness <= averageLightness) {
        if (count > (darkColor?.value ?? 0)) {
          darkColor = entry;
        }
      } else if (count > (lightColor?.value ?? 0)) {
        lightColor = entry;
      }
    }

    // If there is only a single color, it is reported as both dark and light.
    return _ContrastReport._(lightColor?.key ?? darkColor!.key, darkColor?.key ?? lightColor!.key);
  }

  const _ContrastReport._(this.lightColor, this.darkColor);

  /// The most frequently occurring light color. Uses [Colors.transparent] if
  /// the rectangle is empty.
  final Color lightColor;

  /// The most frequently occurring dark color. Uses [Colors.transparent] if
  /// the rectangle is empty.
  final Color darkColor;

  /// Computes the contrast ratio as defined by the WCAG.
  ///
  /// Source: https://www.w3.org/TR/UNDERSTANDING-WCAG20/visual-audio-contrast-contrast.html
  double contrastRatio() =>
      (lightColor.computeLuminance() + 0.05) / (darkColor.computeLuminance() + 0.05);
}

/// Gives the color histogram of all pixels inside a given rectangle on the
/// screen.
///
/// Given a [ByteData] object [data], which stores the color of each pixel
/// in row-first order, where each pixel is given in 4 bytes in RGBA order,
/// and [paintBounds], the rectangle, and [width] and [height].
/// The dimensions of the [ByteData] are [width] and [height].
/// Returns color histogram.
Map<Color, int> _colorsWithinRect(ByteData data, Rect paintBounds, int width, int height) {
  final Rect truePaintBounds = paintBounds.intersect(
    Rect.fromLTWH(0.0, 0.0, width.toDouble(), height.toDouble()),
  );

  final int leftX = truePaintBounds.left.floor();
  final int rightX = truePaintBounds.right.ceil();
  final int topY = truePaintBounds.top.floor();
  final int bottomY = truePaintBounds.bottom.ceil();

  final rgbaToCount = <int, int>{};

  int getPixel(ByteData data, int x, int y) {
    final int offset = (y * width + x) * 4;
    return data.getUint32(offset);
  }

  for (var x = leftX; x < rightX; x++) {
    for (var y = topY; y < bottomY; y++) {
      rgbaToCount.update(getPixel(data, x, y), (int count) => count + 1, ifAbsent: () => 1);
    }
  }

  return rgbaToCount.map<Color, int>((int rgba, int count) {
    final int argb = (rgba << 24) | (rgba >> 8) & 0xFFFFFFFF;
    return MapEntry<Color, int>(Color(argb), count);
  });
}

Iterable<Element> _collectElementsByText(Element root, String text) {
  final result = <Element>[];
  void visit(Element child) {
    final Widget widget = child.widget;
    if ((widget is Text && (widget.data ?? widget.textSpan?.toPlainText()) == text) ||
        (widget is EditableText && widget.controller.text == text)) {
      result.add(child);
    }
    child.visitChildren(visit);
  }

  root.visitChildren(visit);
  return result;
}

bool _isRenderObjectAncestorOfTarget(RenderObject renderObject, HitTestTarget target) {
  if (target == renderObject) {
    return true;
  }
  if (target is RenderObject) {
    for (RenderObject? current = target.parent; current != null; current = current.parent) {
      if (current == renderObject) {
        return true;
      }
    }
  }
  return false;
}

// Checks whether the center of [element] can be hit-tested in [renderView], so
// obscured text (such as text behind a modal or backdrop) and elements in other
// views are skipped.
bool _isHitTestable(WidgetsBinding binding, Element element, RenderView renderView) {
  final RenderObject? object = element.renderObject;
  final RenderObject? root = object?.owner?.rootNode;
  if (root != renderView || object is! RenderBox || !object.hasSize) {
    return false;
  }
  final Offset absoluteOffset = object.localToGlobal(object.size.center(Offset.zero));
  final hitResult = HitTestResult();
  binding.hitTestInView(hitResult, absoluteOffset, renderView.flutterView.viewId);
  return hitResult.path.any(
    (HitTestEntry entry) => _isRenderObjectAncestorOfTarget(object, entry.target),
  );
}

final int _scrollingActions =
    SemanticsAction.scrollUp.index |
    SemanticsAction.scrollDown.index |
    SemanticsAction.scrollLeft.index |
    SemanticsAction.scrollRight.index |
    SemanticsAction.scrollToOffset.index;

/// Whether or not the node is important for accessibility. Should match most cases
/// on the platforms, but certain edge cases will be inconsistent.
///
/// Based on:
///
/// * [flutter/engine/AccessibilityBridge.java#SemanticsNode.isFocusable()](https://github.com/flutter/flutter/blob/main/engine/src/flutter/shell/platform/android/io/flutter/view/AccessibilityBridge.java#L2641)
/// * [flutter/engine/SemanticsObject.mm#SemanticsObject.isAccessibilityElement](https://github.com/flutter/flutter/blob/main/engine/src/flutter/shell/platform/darwin/ios/framework/Source/SemanticsObject.mm#L449)
bool _isImportantForAccessibility(SemanticsNode node) {
  if (node.isMergedIntoParent) {
    // If this node is merged, all its information are present on an ancestor
    // node.
    return false;
  }
  final SemanticsData data = node.getSemanticsData();
  // If the node scopes a route, it doesn't matter what other flags/actions it
  // has, it is _not_ important for accessibility, so we short circuit.
  if (data.flagsCollection.scopesRoute) {
    return false;
  }

  final hasNonScrollingAction = data.actions & ~_scrollingActions != 0;
  if (hasNonScrollingAction) {
    return true;
  }

  /// Based on Android's FOCUSABLE_FLAGS. See [flutter/engine/AccessibilityBridge.java](https://github.com/flutter/flutter/blob/main/engine/src/flutter/shell/platform/android/io/flutter/view/AccessibilityBridge.java).
  final bool hasImportantFlag =
      data.flagsCollection.isChecked != ui.CheckedState.none ||
      data.flagsCollection.isToggled != ui.Tristate.none ||
      data.flagsCollection.isEnabled != ui.Tristate.none ||
      data.flagsCollection.isButton ||
      data.flagsCollection.isTextField ||
      data.flagsCollection.isFocused != ui.Tristate.none ||
      data.flagsCollection.isSlider ||
      data.flagsCollection.isInMutuallyExclusiveGroup;

  if (hasImportantFlag) {
    return true;
  }

  final bool hasContent =
      data.label.isNotEmpty ||
      data.value.isNotEmpty ||
      data.hint.isNotEmpty ||
      data.tooltip.isNotEmpty;
  if (hasContent) {
    return true;
  }

  return false;
}

/// An evaluation which enforces that all leaf semantics nodes have a label,
/// value, hint, or tooltip.
class UnlabeledLeafNodeEvaluation extends AccessibilityEvaluation {
  /// Creates a new [UnlabeledLeafNodeEvaluation].
  const UnlabeledLeafNodeEvaluation();

  @override
  Future<AccessibilityEvaluationResult> evaluate(WidgetsBinding binding) async {
    _checkSemanticsEnabled(binding);
    final violations = <AccessibilityViolation>[];
    for (final RenderView view in binding.renderViews) {
      final SemanticsNode root = view.owner!.semanticsOwner!.rootSemanticsNode!;
      violations.addAll(_traverse(root));
    }
    return AccessibilityEvaluationResult(violations);
  }

  List<AccessibilityViolation> _traverse(SemanticsNode node) {
    final violations = <AccessibilityViolation>[];
    var hasChildren = false;
    node.visitChildren((SemanticsNode child) {
      hasChildren = true;
      violations.addAll(_traverse(child));
      return true;
    });

    if (node.isInvisible || node.flagsCollection.isHidden) {
      return violations;
    }

    // If not merging descendants and has children, it's not a leaf.
    if (hasChildren && !node.mergeAllDescendantsIntoThisNode) {
      return violations;
    }

    if (!_isImportantForAccessibility(node)) {
      return violations;
    }

    final SemanticsData data = node.getSemanticsData();
    if (data.label.trim().isEmpty &&
        data.value.trim().isEmpty &&
        data.hint.trim().isEmpty &&
        data.tooltip.trim().isEmpty) {
      violations.add(
        AccessibilityViolation(
          node,
          '$node: expected leaf semantics node to have a label, value, hint, or tooltip, '
          'but none was found.',
        ),
      );
    }

    return violations;
  }
}

/// An evaluation which enforces that the application has at least one [Title]
/// widget to set the web page title.
class TitleEvaluation extends AccessibilityEvaluation {
  /// Creates a new [TitleEvaluation].
  const TitleEvaluation();

  @override
  Future<AccessibilityEvaluationResult> evaluate(WidgetsBinding binding) async {
    _checkSemanticsEnabled(binding);
    final violations = <AccessibilityViolation>[];

    if (binding.rootElement != null && !_hasTitleWidget(binding.rootElement!)) {
      final RenderView? view = binding.renderViews.firstOrNull;
      if (view != null) {
        violations.add(
          AccessibilityViolation(
            view.owner!.semanticsOwner!.rootSemanticsNode!,
            'Expected to find at least one Title widget, but none was found.',
          ),
        );
      }
    }

    return AccessibilityEvaluationResult(violations);
  }

  bool _hasTitleWidget(Element element) {
    if (element.widget is Title) {
      return true;
    }
    var found = false;
    element.visitChildren((Element child) {
      if (!found) {
        found = _hasTitleWidget(child);
      }
    });
    return found;
  }
}
