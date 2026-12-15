// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'package:flutter/material.dart';
///
/// @docImport 'page_storage.dart';
/// @docImport 'safe_area.dart';
/// @docImport 'scrollable.dart';
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'basic.dart';
import 'framework.dart';
import 'primary_scroll_controller.dart';
import 'scroll_activity.dart';
import 'scroll_configuration.dart';
import 'scroll_context.dart';
import 'scroll_controller.dart';
import 'scroll_metrics.dart';
import 'scroll_physics.dart';
import 'scroll_position.dart';
import 'scroll_view.dart';
import 'sliver_fill.dart';
import 'ticker_provider.dart';
import 'viewport.dart';

/// Signature used by [NestedScrollView] for building its header.
///
/// The `innerBoxIsScrolled` argument is typically used to control the
/// [SliverAppBar.forceElevated] property to ensure that the app bar shows a
/// shadow, since it would otherwise not necessarily be aware that it had
/// content ostensibly below it.
typedef NestedScrollViewHeaderSliversBuilder = List<Widget> Function(
  BuildContext context,
  bool innerBoxIsScrolled,
);

/// A scrolling view inside of which can be nested other scrolling views, with
/// their scroll positions being intrinsically linked.
///
/// {@youtube 560 315 https://www.youtube.com/watch?v=DeB2kyLfvfo}
///
/// The most common use case for this widget is a scrollable view with a
/// flexible [SliverAppBar] containing a [TabBar] in the header (built by
/// [headerSliverBuilder]), and with a [TabBarView] in the [body], such that the
/// scrollable view's contents vary based on which tab is visible.
///
/// ## Motivation
///
/// In a normal [ScrollView], there is one set of slivers (the components of the
/// scrolling view). If one of those slivers hosted a [TabBarView] which scrolls
/// in the opposite direction (e.g. allowing the user to swipe horizontally
/// between the pages represented by the tabs, while the list scrolls
/// vertically), then any list inside that [TabBarView] would not interact with
/// the outer [ScrollView]. For example, flinging the inner list to scroll to
/// the top would not cause a collapsed [SliverAppBar] in the outer [ScrollView]
/// to expand.
///
/// [NestedScrollView] solves this problem by providing custom
/// [ScrollController]s for the outer [ScrollView] and the inner [ScrollView]s
/// (those inside the [TabBarView], hooking them together so that they appear,
/// to the user, as one coherent scroll view.
///
/// {@tool dartpad}
/// This example shows a [NestedScrollView] whose header is the combination of a
/// [TabBar] in a [SliverAppBar] and whose body is a [TabBarView]. It uses a
/// [SliverOverlapAbsorber]/[SliverOverlapInjector] pair to make the inner lists
/// align correctly, and it uses [SafeArea] to avoid any horizontal disturbances
/// (e.g. the "notch" on iOS when the phone is horizontal). In addition,
/// [PageStorageKey]s are used to remember the scroll position of each tab's
/// list.
///
/// ** See code in examples/api/lib/widgets/nested_scroll_view/nested_scroll_view.0.dart **
/// {@end-tool}
///
/// ## [SliverAppBar]s with [NestedScrollView]s
///
/// Using a [SliverAppBar] in the outer scroll view, or [headerSliverBuilder],
/// of a [NestedScrollView] may require special configurations in order to work
/// as it would if the outer and inner were one single scroll view, like a
/// [CustomScrollView].
///
/// ### Pinned [SliverAppBar]s
///
/// A pinned [SliverAppBar] works in a [NestedScrollView] exactly as it would in
/// another scroll view, like [CustomScrollView]. When using
/// [SliverAppBar.pinned], the app bar remains visible at the top of the scroll
/// view. The app bar can still expand and contract as the user scrolls, but it
/// will remain visible rather than being scrolled out of view.
///
/// This works naturally in a [NestedScrollView], as the pinned [SliverAppBar]
/// is not expected to move in or out of the visible portion of the viewport.
/// As the inner or outer [Scrollable]s are moved, the app bar persists as
/// expected.
///
/// If the app bar is floating, pinned, and using an expanded height, follow the
/// floating convention laid out below.
///
/// ### Floating [SliverAppBar]s
///
/// When placed in the outer scrollable, or the [headerSliverBuilder],
/// a [SliverAppBar] that floats, using [SliverAppBar.floating] will not be
/// triggered to float over the inner scroll view, or [body], automatically.
///
/// This is because a floating app bar uses the scroll offset of its own
/// [Scrollable] to dictate the floating action. Being two separate inner and
/// outer [Scrollable]s, a [SliverAppBar] in the outer header is not aware of
/// changes in the scroll offset of the inner body.
///
/// In order to float the outer, use [NestedScrollView.floatHeaderSlivers]. When
/// set to true, the nested scrolling coordinator will prioritize floating in
/// the header slivers before applying the remaining drag to the body.
///
/// Furthermore, the `floatHeaderSlivers` flag should also be used when using an
/// app bar that is floating, pinned, and has an expanded height. In this
/// configuration, the flexible space of the app bar will open and collapse,
/// while the primary portion of the app bar remains pinned.
///
/// {@tool dartpad}
/// This simple example shows a [NestedScrollView] whose header contains a
/// floating [SliverAppBar]. By using the [floatHeaderSlivers] property, the
/// floating behavior during a drag is coordinated between the outer and inner
/// [Scrollable]s. This does not change the order of ballistic scrolling: a
/// reverse fling scrolls the body to its start before expanding the header.
///
/// ** See code in examples/api/lib/widgets/nested_scroll_view/nested_scroll_view.1.dart **
/// {@end-tool}
///
/// ### Snapping [SliverAppBar]s
///
/// Floating [SliverAppBar]s also have the option to perform a snapping animation.
/// If [SliverAppBar.snap] is true, then a scroll that exposes the floating app
/// bar will trigger an animation that slides the entire app bar into view.
/// Similarly if a scroll dismisses the app bar, the animation will slide the
/// app bar completely out of view.
///
/// It is possible with a [NestedScrollView] to perform just the snapping
/// animation without floating the app bar in and out. By not using the
/// [NestedScrollView.floatHeaderSlivers], the app bar will snap in and out
/// without floating.
///
/// The [SliverAppBar.snap] animation should be used in conjunction with the
/// [SliverOverlapAbsorber] and  [SliverOverlapInjector] widgets when
/// implemented in a [NestedScrollView]. These widgets take any overlapping
/// behavior of the [SliverAppBar] in the header and redirect it to the
/// [SliverOverlapInjector] in the body. If it is missing, then it is possible
/// for the nested "inner" scroll view below to end up under the [SliverAppBar]
/// even when the inner scroll view thinks it has not been scrolled.
///
/// {@tool dartpad}
/// This simple example shows a [NestedScrollView] whose header contains a
/// snapping, floating [SliverAppBar]. _Without_ setting any additional flags,
/// e.g [NestedScrollView.floatHeaderSlivers], the [SliverAppBar] will animate
/// in and out without floating. The [SliverOverlapAbsorber] and
/// [SliverOverlapInjector] maintain the proper alignment between the two
/// separate scroll views.
///
/// ** See code in examples/api/lib/widgets/nested_scroll_view/nested_scroll_view.2.dart **
/// {@end-tool}
///
/// ### Snapping and Floating [SliverAppBar]s
///
// See https://github.com/flutter/flutter/issues/59189
/// Currently, [NestedScrollView] does not support simultaneously floating and
/// snapping the outer scrollable, e.g. when using [SliverAppBar.floating] &
/// [SliverAppBar.snap] at the same time.
///
/// ### Stretching [SliverAppBar]s
///
// See https://github.com/flutter/flutter/issues/54059
/// Currently, [NestedScrollView] does not support stretching the outer
/// scrollable, e.g. when using [SliverAppBar.stretch].
///
/// See also:
///
///  * [SliverAppBar], for examples on different configurations like floating,
///    pinned and snap behaviors.
///  * [SliverOverlapAbsorber], a sliver that wraps another, forcing its layout
///    extent to be treated as overlap.
///  * [SliverOverlapInjector], a sliver that has a sliver geometry based on
///    the values stored in a [SliverOverlapAbsorberHandle].
class NestedScrollView extends StatefulWidget {
  /// Creates a nested scroll view.
  ///
  /// The [reverse], [headerSliverBuilder], and [body] arguments must not be
  /// null.
  const NestedScrollView({
    super.key,
    this.controller,
    this.scrollDirection = Axis.vertical,
    this.reverse = false,
    this.physics,
    required this.headerSliverBuilder,
    required this.body,
    this.dragStartBehavior = DragStartBehavior.start,
    this.floatHeaderSlivers = false,
    this.clipBehavior = Clip.hardEdge,
    this.hitTestBehavior = HitTestBehavior.opaque,
    this.restorationId,
    this.scrollBehavior,
  });

  /// An object that can be used to control the position to which the outer
  /// scroll view is scrolled.
  final ScrollController? controller;

  /// {@macro flutter.widgets.scroll_view.scrollDirection}
  ///
  /// This property only applies to the [Axis] of the outer scroll view,
  /// composed of the slivers returned from [headerSliverBuilder]. Since the
  /// inner scroll view is not directly configured by the [NestedScrollView],
  /// for the axes to match, configure the scroll view of the [body] the same
  /// way if they are expected to scroll in the same orientation. This allows
  /// for flexible configurations of the NestedScrollView.
  final Axis scrollDirection;

  /// Whether the scroll view scrolls in the reading direction.
  ///
  /// For example, if the reading direction is left-to-right and
  /// [scrollDirection] is [Axis.horizontal], then the scroll view scrolls from
  /// left to right when [reverse] is false and from right to left when
  /// [reverse] is true.
  ///
  /// Similarly, if [scrollDirection] is [Axis.vertical], then the scroll view
  /// scrolls from top to bottom when [reverse] is false and from bottom to top
  /// when [reverse] is true.
  ///
  /// This property only applies to the outer scroll view, composed of the
  /// slivers returned from [headerSliverBuilder]. Since the inner scroll view
  /// is not directly configured by the [NestedScrollView]. For both to scroll
  /// in reverse, configure the scroll view of the [body] the same way if they
  /// are expected to match. This allows for flexible configurations of the
  /// NestedScrollView.
  ///
  /// Defaults to false.
  final bool reverse;

  /// How the scroll view should respond to user input.
  ///
  /// For example, determines how the scroll view continues to animate after the
  /// user stops dragging the scroll view (providing a custom implementation of
  /// [ScrollPhysics.createBallisticSimulation] allows this particular aspect of
  /// the physics to be overridden).
  ///
  /// The outer view takes its default physics from [scrollBehavior], or from
  /// the inherited [ScrollConfiguration] when no such behavior is provided.
  /// If there is no ancestor [ScrollConfiguration], [ScrollConfiguration.of]
  /// supplies a default [ScrollBehavior]. The default behavior uses
  /// [BouncingScrollPhysics] on iOS and macOS and [ClampingScrollPhysics] on
  /// other platforms. A non-null value overrides parts of these defaults and
  /// delegates the rest. For example, [AlwaysScrollableScrollPhysics] uses
  /// the scroll behavior's ballistic simulation. To use clamping ballistic
  /// motion on every platform, explicitly provide [ClampingScrollPhysics].
  ///
  /// The outer scroll position applies the provided
  /// [ScrollPhysics.applyBoundaryConditions] before clamping the accepted
  /// movement to its scroll extents. The provided physics also governs the
  /// outer ballistic simulation and scrolling permissions.
  ///
  /// This property only applies to the outer scroll view, composed of the
  /// slivers returned from [headerSliverBuilder]. The inner scroll view is
  /// configured separately by the [body]. To use the same physics for both,
  /// configure this property and the body's scroll view accordingly. A
  /// shared ancestor [ScrollConfiguration] can configure the default physics
  /// of both scroll views. Explicit settings on either scroll view, or a closer
  /// [ScrollConfiguration] inside the body, can make their physics differ.
  /// During a fling, each phase uses the physics of the position it moves.
  ///
  /// The [ScrollPhysics] also determine whether or not the [NestedScrollView]
  /// can accept input from the user to change the scroll offset. For example,
  /// [NeverScrollableScrollPhysics] typically will not allow the user to drag a
  /// scroll view, but in this case, if one of the two scroll views can be
  /// dragged, then dragging will be allowed. Configuring both scroll views with
  /// [NeverScrollableScrollPhysics] will disallow dragging in this case.
  final ScrollPhysics? physics;

  /// A builder for any widgets that are to precede the inner scroll views (as
  /// given by [body]).
  ///
  /// Typically this is used to create a [SliverAppBar] with a [TabBar].
  final NestedScrollViewHeaderSliversBuilder headerSliverBuilder;

  /// The widget to show inside the [NestedScrollView].
  ///
  /// Typically this will be [TabBarView].
  ///
  /// The [body] is built in a context that provides a [PrimaryScrollController]
  /// that interacts with the [NestedScrollView]'s scroll controller. Any
  /// [ListView] or other [Scrollable]-based widget inside the [body] that is
  /// intended to scroll with the [NestedScrollView] should therefore not be
  /// given an explicit [ScrollController], instead allowing it to default to
  /// the [PrimaryScrollController] provided by the [NestedScrollView].
  final Widget body;

  /// {@macro flutter.widgets.scrollable.dragStartBehavior}
  final DragStartBehavior dragStartBehavior;

  /// Whether or not the [NestedScrollView]'s coordinator should prioritize the
  /// outer scrollable over the inner when scrolling back during a drag or
  /// pointer-signal scroll.
  ///
  /// This is useful for an outer scrollable containing a [SliverAppBar] that
  /// is expected to float. It does not change the ballistic phase order:
  /// a reverse fling scrolls the participating bodies to their starts before
  /// expanding the header.
  final bool floatHeaderSlivers;

  /// {@macro flutter.material.Material.clipBehavior}
  ///
  /// Defaults to [Clip.hardEdge].
  final Clip clipBehavior;

  /// {@macro flutter.widgets.scrollable.hitTestBehavior}
  ///
  /// Defaults to [HitTestBehavior.opaque].
  final HitTestBehavior hitTestBehavior;

  /// {@macro flutter.widgets.scrollable.restorationId}
  final String? restorationId;

  /// {@macro flutter.widgets.scrollable.scrollBehavior}
  ///
  /// This property applies only to the outer scroll view. Its
  /// [ScrollBehavior.getScrollPhysics] supplies the outer physics when
  /// [physics] is null. If both properties are null, the outer physics comes
  /// from [ScrollConfiguration.of]. The outer position remains clamped to its
  /// scroll extents regardless of which behavior supplies its physics.
  ///
  /// This behavior is not installed as a [ScrollConfiguration] for the [body].
  /// To configure both scroll views, provide a shared ancestor
  /// [ScrollConfiguration], or configure each scroll view separately.
  ///
  /// The [ScrollBehavior] of the inherited [ScrollConfiguration] will be
  /// modified by default to not apply a [Scrollbar]. This is because the
  /// NestedScrollView cannot assume the configuration of the outer and inner
  /// [Scrollable] widgets, particularly whether to treat them as one scrollable,
  /// or separate and desirous of unique behaviors.
  final ScrollBehavior? scrollBehavior;

  /// Returns the [SliverOverlapAbsorberHandle] of the nearest ancestor
  /// [NestedScrollView].
  ///
  /// This is necessary to configure the [SliverOverlapAbsorber] and
  /// [SliverOverlapInjector] widgets.
  ///
  /// For sample code showing how to use this method, see the [NestedScrollView]
  /// documentation.
  static SliverOverlapAbsorberHandle sliverOverlapAbsorberHandleFor(BuildContext context) {
    final _InheritedNestedScrollView? target = context
        .dependOnInheritedWidgetOfExactType<_InheritedNestedScrollView>();
    assert(
      target != null,
      'NestedScrollView.sliverOverlapAbsorberHandleFor must be called with a context that contains a NestedScrollView.',
    );
    return target!.state._absorberHandle;
  }

  List<Widget> _buildSlivers(
    BuildContext context,
    ScrollController innerController,
    bool bodyIsScrolled,
  ) {
    return <Widget>[
      ...headerSliverBuilder(context, bodyIsScrolled),
      SliverFillRemaining(
        // The inner (body) scroll view must use this scroll controller so that
        // the independent scroll positions can be kept in sync.
        child: PrimaryScrollController(
          // The inner scroll view should always inherit this
          // PrimaryScrollController, on every platform.
          automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
          // `PrimaryScrollController.scrollDirection` is not set, and so it is
          // restricted to the default Axis.vertical.
          // Ideally the inner and outer views would have the same
          // scroll direction, and so we could assume
          // `NestedScrollView.scrollDirection` for the PrimaryScrollController,
          // but use cases already exist where the axes are mismatched.
          // https://github.com/flutter/flutter/issues/102001
          controller: innerController,
          child: body,
        ),
      ),
    ];
  }

  @override
  NestedScrollViewState createState() => NestedScrollViewState();
}

/// The [State] for a [NestedScrollView].
///
/// The [ScrollController]s, [innerController] and [outerController], of the
/// [NestedScrollView]'s children may be accessed through its state. This is
/// useful for obtaining respective scroll positions in the [NestedScrollView].
///
/// If you want to access the inner or outer scroll controller of a
/// [NestedScrollView], you can get its [NestedScrollViewState] by supplying a
/// `GlobalKey<NestedScrollViewState>` to the [NestedScrollView.key] parameter).
///
/// {@tool dartpad}
/// [NestedScrollViewState] can be obtained using a [GlobalKey].
/// Using the following setup, you can access the inner scroll controller
/// using `globalKey.currentState.innerController`.
///
/// ** See code in examples/api/lib/widgets/nested_scroll_view/nested_scroll_view_state.0.dart **
/// {@end-tool}
class NestedScrollViewState extends State<NestedScrollView> {
  final SliverOverlapAbsorberHandle _absorberHandle = SliverOverlapAbsorberHandle();

  /// The [ScrollController] provided to the [ScrollView] in
  /// [NestedScrollView.body].
  ///
  /// Manipulating the [ScrollPosition] of this controller pushes the outer
  /// header sliver(s) up and out of view. The position of the [outerController]
  /// will be set to [ScrollPosition.maxScrollExtent], unless you use
  /// [ScrollPosition.setPixels].
  ///
  /// See also:
  ///
  ///  * [outerController], which exposes the [ScrollController] used by the
  ///    sliver(s) contained in [NestedScrollView.headerSliverBuilder].
  ScrollController get innerController => _coordinator!._innerController;

  /// The [ScrollController] provided to the [ScrollView] in
  /// [NestedScrollView.headerSliverBuilder].
  ///
  /// This is equivalent to [NestedScrollView.controller], if provided.
  ///
  /// Manipulating the [ScrollPosition] of this controller pushes the inner body
  /// sliver(s) down. The position of the [innerController] will be set to
  /// [ScrollPosition.minScrollExtent], unless you use
  /// [ScrollPosition.setPixels]. Visually, the inner body will be scrolled to
  /// its beginning.
  ///
  /// See also:
  ///
  ///  * [innerController], which exposes the [ScrollController] used by the
  ///    [ScrollView] contained in [NestedScrollView.body].
  ScrollController get outerController => _coordinator!._outerController;

  _NestedScrollCoordinator? _coordinator;

  @protected
  @override
  void initState() {
    super.initState();
    _coordinator = _NestedScrollCoordinator(
      this,
      widget.controller,
      _handleHasScrolledBodyChanged,
      widget.floatHeaderSlivers,
    );
  }

  @protected
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _coordinator!.setParent(widget.controller);
  }

  @protected
  @override
  void didUpdateWidget(NestedScrollView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _coordinator!.setParent(widget.controller);
    }
  }

  @protected
  @override
  void dispose() {
    _coordinator!.dispose();
    _coordinator = null;
    _absorberHandle.dispose();
    super.dispose();
  }

  bool? _lastHasScrolledBody;

  void _handleHasScrolledBodyChanged() {
    if (!mounted) {
      return;
    }
    final bool newHasScrolledBody = _coordinator!.hasScrolledBody;
    if (_lastHasScrolledBody != newHasScrolledBody) {
      setState(() {
        // _coordinator.hasScrolledBody changed (we use it in the build method)
        // (We record _lastHasScrolledBody in the build() method, rather than in
        // this setState call, because the build() method may be called more
        // often than just from here, and we want to only call setState when the
        // new value is different than the last built value.)
      });
    }
  }

  @protected
  @override
  Widget build(BuildContext context) {
    return _InheritedNestedScrollView(
      state: this,
      child: Builder(
        builder: (BuildContext context) {
          _lastHasScrolledBody = _coordinator!.hasScrolledBody;
          return _NestedScrollViewCustomScrollView(
            dragStartBehavior: widget.dragStartBehavior,
            scrollDirection: widget.scrollDirection,
            reverse: widget.reverse,
            physics: _NestedScrollViewPhysics(parent: widget.physics),
            scrollBehavior:
                widget.scrollBehavior ??
                ScrollConfiguration.of(context).copyWith(scrollbars: false),
            controller: _coordinator!._outerController,
            slivers: widget._buildSlivers(
              context,
              _coordinator!._innerController,
              _lastHasScrolledBody!,
            ),
            handle: _absorberHandle,
            clipBehavior: widget.clipBehavior,
            restorationId: widget.restorationId,
            hitTestBehavior: widget.hitTestBehavior,
          );
        },
      ),
    );
  }
}

/// Clamps the header while delegating its motion and permissions to its parent.
///
/// [Scrollable] appends the scroll behavior's physics after any explicit
/// [NestedScrollView.physics]. Clamping the boundary does not require
/// clamping ballistic motion.
/// The null-parent fallbacks below are defensive; they do not select the
/// default physics of a normally built [NestedScrollView].
class _NestedScrollViewPhysics extends ScrollPhysics {
  const _NestedScrollViewPhysics({super.parent});

  @override
  _NestedScrollViewPhysics applyTo(ScrollPhysics? ancestor) =>
      _NestedScrollViewPhysics(parent: buildParent(ancestor));

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    assert(() {
      if (value == position.pixels) {
        throw FlutterError.fromParts(<DiagnosticsNode>[
          ErrorSummary('$runtimeType.applyBoundaryConditions() was called redundantly.'),
          ErrorDescription(
            'The proposed new position, $value, is exactly equal to the current position of the '
            'given ${position.runtimeType}, ${position.pixels}.\n'
            'The applyBoundaryConditions method should only be called when the value is '
            'going to actually change the pixels, otherwise it is redundant.',
          ),
          DiagnosticsProperty<ScrollPhysics>(
            'The physics object in question was',
            this,
            style: DiagnosticsTreeStyle.errorProperty,
          ),
          DiagnosticsProperty<ScrollMetrics>(
            'The position object in question was',
            position,
            style: DiagnosticsTreeStyle.errorProperty,
          ),
        ]);
      }
      return true;
    }());
    final double parentOverscroll = super.applyBoundaryConditions(position, value);
    final double afterParent = value - parentOverscroll;
    // An already out-of-range position may move back toward its extents.
    final double clamped = clampDouble(
      afterParent,
      math.min(position.minScrollExtent, position.pixels),
      math.max(position.maxScrollExtent, position.pixels),
    );
    return clamped == afterParent ? parentOverscroll : value - clamped;
  }

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) =>
      (parent ?? const ClampingScrollPhysics()).createBallisticSimulation(position, velocity);

  @override
  bool get allowUserScrolling => (parent ?? const ClampingScrollPhysics()).allowUserScrolling;

  @override
  bool get allowImplicitScrolling =>
      (parent ?? const ClampingScrollPhysics()).allowImplicitScrolling;
}

class _NestedScrollViewCustomScrollView extends CustomScrollView {
  const _NestedScrollViewCustomScrollView({
    required super.scrollDirection,
    required super.reverse,
    required ScrollPhysics super.physics,
    required ScrollBehavior super.scrollBehavior,
    required ScrollController super.controller,
    required super.slivers,
    required this.handle,
    required super.clipBehavior,
    super.hitTestBehavior,
    super.dragStartBehavior,
    super.restorationId,
  });

  final SliverOverlapAbsorberHandle handle;

  @override
  Widget buildViewport(
    BuildContext context,
    ViewportOffset offset,
    AxisDirection axisDirection,
    List<Widget> slivers,
  ) {
    assert(!shrinkWrap);
    return NestedScrollViewViewport(
      axisDirection: axisDirection,
      offset: offset,
      slivers: slivers,
      handle: handle,
      clipBehavior: clipBehavior,
    );
  }
}

class _InheritedNestedScrollView extends InheritedWidget {
  const _InheritedNestedScrollView({required this.state, required super.child});

  final NestedScrollViewState state;

  @override
  bool updateShouldNotify(_InheritedNestedScrollView old) => state != old.state;
}

typedef _NestedScrollActivityGetter = ScrollActivity Function(_NestedScrollPosition position);

class _NestedScrollCoordinator implements ScrollActivityDelegate, ScrollHoldController {
  _NestedScrollCoordinator(
    this._state,
    this._parent,
    this._onHasScrolledBodyChanged,
    this._floatHeaderSlivers,
  ) {
    assert(debugMaybeDispatchCreated('widgets', '_NestedScrollCoordinator', this));
    final double initialScrollOffset = _parent?.initialScrollOffset ?? 0.0;
    _outerController = _NestedScrollController(
      this,
      initialScrollOffset: initialScrollOffset,
      debugLabel: 'outer',
    );
    _innerController = _NestedScrollController(this, debugLabel: 'inner');
  }

  final NestedScrollViewState _state;
  ScrollController? _parent;
  final VoidCallback _onHasScrolledBodyChanged;
  final bool _floatHeaderSlivers;

  late _NestedScrollController _outerController;
  late _NestedScrollController _innerController;

  _NestedScrollPosition? get _outerPosition {
    if (!_outerController.hasClients) {
      return null;
    }
    return _outerController.nestedPositions.single;
  }

  Iterable<_NestedScrollPosition> get _innerPositions {
    return _innerController.nestedPositions;
  }

  bool get canScrollBody {
    final _NestedScrollPosition? outer = _outerPosition;
    if (outer == null) {
      return true;
    }
    return outer.haveDimensions && outer.extentAfter == 0.0;
  }

  bool get hasScrolledBody {
    for (final _NestedScrollPosition position in _innerPositions) {
      if (!position.hasContentDimensions || !position.hasPixels) {
        // It's possible that NestedScrollView built twice before layout phase
        // in the same frame. This can happen when the FocusManager schedules a microTask
        // that marks NestedScrollView dirty during the warm up frame.
        // https://github.com/flutter/flutter/pull/75308
        continue;
      } else if (position.pixels > position.minScrollExtent) {
        return true;
      }
    }
    return false;
  }

  void updateShadow() {
    _onHasScrolledBodyChanged();
  }

  ScrollDirection get userScrollDirection => _userScrollDirection;
  ScrollDirection _userScrollDirection = ScrollDirection.idle;

  void updateUserScrollDirection(ScrollDirection value) {
    if (userScrollDirection == value) {
      return;
    }
    _userScrollDirection = value;
    _outerPosition!.didUpdateScrollDirection(value);
    for (final _NestedScrollPosition position in _innerPositions) {
      position.didUpdateScrollDirection(value);
    }
  }

  // Activities finish independently; an idle header must not mark a moving
  // body idle. The outer position can still be unattached during construction.
  void updateUserScrollDirectionIfIdle() {
    if (_outerPosition?.isScrollingNotifier.value == false &&
        _innerPositions.every((position) => !position.isScrollingNotifier.value)) {
      updateUserScrollDirection(ScrollDirection.idle);
    }
  }

  ScrollDragController? _currentDrag;

  void beginActivity(
    ScrollActivity newOuterActivity,
    _NestedScrollActivityGetter innerActivityGetter,
  ) {
    _outerPosition!.beginActivity(newOuterActivity);
    bool scrolling = newOuterActivity.isScrolling;
    for (final _NestedScrollPosition position in _innerPositions) {
      final ScrollActivity newInnerActivity = innerActivityGetter(position);
      position.beginActivity(newInnerActivity);
      scrolling = scrolling || newInnerActivity.isScrolling;
    }
    _currentDrag?.dispose();
    _currentDrag = null;
    if (!scrolling) {
      updateUserScrollDirection(ScrollDirection.idle);
    }
  }

  @override
  AxisDirection get axisDirection => _outerPosition!.axisDirection;

  static IdleScrollActivity _createIdleScrollActivity(_NestedScrollPosition position) {
    return IdleScrollActivity(position);
  }

  @override
  void goIdle() {
    beginActivity(_createIdleScrollActivity(_outerPosition!), _createIdleScrollActivity);
  }

  @override
  void goBallistic(double velocity, {_NestedBallisticGroup? previousGroup}) {
    _outerPosition!.correctPixelsIfOutOfRange();
    // A muted body cannot apply a ballistic trajectory to its offset. Take a
    // new snapshot of eligible bodies whenever a fling starts or restarts.
    final bodies = <_NestedScrollPosition>[
      for (final _NestedScrollPosition position in _innerPositions)
        if (position._tickersEnabled) position,
    ];
    _beginBallisticActivities(velocity, bodies, previousGroup);
    // A muted body cannot spring back. End its drag activity before jumping,
    // and leave its offset alone if layout is restarting the fling.
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      for (final _NestedScrollPosition position in _innerPositions) {
        if (position.hasContentDimensions && position.outOfRange && !bodies.contains(position)) {
          position.localJumpTo(
            clampDouble(position.pixels, position.minScrollExtent, position.maxScrollExtent),
          );
        }
      }
    }
  }

  void _beginBallisticActivities(
    double velocity,
    List<_NestedScrollPosition> bodies,
    _NestedBallisticGroup? previousGroup,
  ) {
    if (bodies.isEmpty) {
      beginActivity(
        _outerPosition!.createBallisticScrollActivity(
          _outerPosition!.physics.createBallisticSimulation(_outerPosition!, velocity),
        ),
        _createIdleScrollActivity,
      );
      return;
    }
    // On release without a fling, the header's own physics may still snap it
    // into place. An overscrolled body first needs the coordinated recovery.
    final Simulation? headerSettlement =
        velocity == 0.0 && bodies.every((position) => !position.outOfRange)
        ? _outerPosition!.physics.createBallisticSimulation(_outerPosition!, 0.0)
        : null;
    if (bodies.length > 1) {
      final group = _NestedBallisticGroup(
        this,
        _outerPosition!,
        bodies,
        velocity,
        previousGroup: previousGroup,
      );
      beginActivity(
        group.done(_outerPosition!)
            ? _outerPosition!.createBallisticScrollActivity(headerSettlement)
            : _NestedGroupedBallisticActivity(group, _outerPosition!),
        (_NestedScrollPosition position) {
          final _NestedCoordinatedSimulation? simulation = group._simulations[position];
          return simulation == null ||
                  (group.done(position) && !simulation._needsInitialRecoveryUpdate)
              ? _createIdleScrollActivity(position)
              : _NestedGroupedBallisticActivity(group, position);
        },
      );
      return;
    }
    final simulation = _NestedCoordinatedSimulation(this, _outerPosition!, bodies.single, velocity);
    beginActivity(
      simulation._done || simulation.outerFinished
          ? _outerPosition!.createBallisticScrollActivity(headerSettlement)
          : _NestedCoordinatedBallisticActivity(this, _outerPosition!, simulation, true),
      (_NestedScrollPosition position) =>
          !identical(position, simulation.inner) ||
              (simulation._done && !simulation._needsInitialRecoveryUpdate)
          ? _createIdleScrollActivity(position)
          : _NestedCoordinatedBallisticActivity(this, position, simulation, false),
    );
  }

  // Controller targets for jumpTo and animateTo use this conversion
  // independently of the coordinated ballistic trajectories.
  double unnestOffset(double value, _NestedScrollPosition source) {
    if (source == _outerPosition) {
      return clampDouble(value, _outerPosition!.minScrollExtent, _outerPosition!.maxScrollExtent);
    }
    if (value < source.minScrollExtent) {
      return value - source.minScrollExtent + _outerPosition!.minScrollExtent;
    }
    return value - source.minScrollExtent + _outerPosition!.maxScrollExtent;
  }

  double nestOffset(double value, _NestedScrollPosition target) {
    if (target == _outerPosition) {
      return clampDouble(value, _outerPosition!.minScrollExtent, _outerPosition!.maxScrollExtent);
    }
    if (value < _outerPosition!.minScrollExtent) {
      return value - _outerPosition!.minScrollExtent + target.minScrollExtent;
    }
    if (value > _outerPosition!.maxScrollExtent) {
      return value - _outerPosition!.maxScrollExtent + target.minScrollExtent;
    }
    return target.minScrollExtent;
  }

  void updateCanDrag() {
    if (!_outerPosition!.haveDimensions) {
      return;
    }
    var innerCanDrag = false;
    for (final _NestedScrollPosition position in _innerPositions) {
      if (!position.haveDimensions) {
        return;
      }
      innerCanDrag =
          innerCanDrag
          // This refers to the physics of the actual inner scroll position, not
          // the whole NestedScrollView, since it is possible to have different
          // ScrollPhysics for the inner and outer positions.
          ||
          position.physics.shouldAcceptUserOffset(position);
    }
    _outerPosition!.updateCanDrag(innerCanDrag);
  }

  Future<void> animateTo(double to, {required Duration duration, required Curve curve}) async {
    final DrivenScrollActivity outerActivity = _outerPosition!.createDrivenScrollActivity(
      nestOffset(to, _outerPosition!),
      duration,
      curve,
    );
    final resultFutures = <Future<void>>[outerActivity.done];
    beginActivity(outerActivity, (_NestedScrollPosition position) {
      final DrivenScrollActivity innerActivity = position.createDrivenScrollActivity(
        nestOffset(to, position),
        duration,
        curve,
      );
      resultFutures.add(innerActivity.done);
      return innerActivity;
    });
    await Future.wait<void>(resultFutures);
  }

  void jumpTo(double to) {
    goIdle();
    _outerPosition!.localJumpTo(nestOffset(to, _outerPosition!));
    for (final _NestedScrollPosition position in _innerPositions) {
      position.localJumpTo(nestOffset(to, position));
    }
    goBallistic(0.0);
  }

  void pointerScroll(double delta) {
    // If an update is made to pointer scrolling here, consider if the same
    // (or similar) change should be made in
    // ScrollPositionWithSingleContext.pointerScroll.
    if (delta == 0.0) {
      goBallistic(0.0);
      return;
    }

    goIdle();
    updateUserScrollDirection(delta < 0.0 ? ScrollDirection.forward : ScrollDirection.reverse);

    // Handle notifications. Even if only one position actually receives
    // the delta, the NestedScrollView's intention is to treat multiple
    // ScrollPositions as one.
    _outerPosition!.isScrollingNotifier.value = true;
    _outerPosition!.didStartScroll();
    for (final _NestedScrollPosition position in _innerPositions) {
      position.isScrollingNotifier.value = true;
      position.didStartScroll();
    }

    if (_innerPositions.isEmpty) {
      // Does not enter overscroll.
      _outerPosition!.applyClampedPointerSignalUpdate(delta);
    } else if (delta > 0.0) {
      // Dragging "up" - delta is positive
      // Prioritize getting rid of any inner overscroll, and then the outer
      // view, so that the app bar will scroll out of the way asap.
      var outerDelta = delta;
      for (final _NestedScrollPosition position in _innerPositions) {
        if (position.pixels < 0.0) {
          // This inner position is in overscroll.
          final double potentialOuterDelta = position.applyClampedPointerSignalUpdate(delta);
          // In case there are multiple positions in varying states of
          // overscroll, the first to 'reach' the outer view above takes
          // precedence.
          outerDelta = math.max(outerDelta, potentialOuterDelta);
        }
      }
      if (outerDelta != 0.0) {
        final double innerDelta = _outerPosition!.applyClampedPointerSignalUpdate(outerDelta);
        if (innerDelta != 0.0) {
          for (final _NestedScrollPosition position in _innerPositions) {
            position.applyClampedPointerSignalUpdate(innerDelta);
          }
        }
      }
    } else {
      // Dragging "down" - delta is negative
      var innerDelta = delta;
      // Apply delta to the outer header first if it is configured to float.
      if (_floatHeaderSlivers) {
        innerDelta = _outerPosition!.applyClampedPointerSignalUpdate(delta);
      }

      if (innerDelta != 0.0) {
        // Apply the innerDelta, if we have not floated in the outer scrollable,
        // any leftover delta after this will be passed on to the outer
        // scrollable by the outerDelta.
        var outerDelta = 0.0; // it will go negative if it changes
        for (final _NestedScrollPosition position in _innerPositions) {
          final double overscroll = position.applyClampedPointerSignalUpdate(innerDelta);
          outerDelta = math.min(outerDelta, overscroll);
        }
        if (outerDelta != 0.0) {
          _outerPosition!.applyClampedPointerSignalUpdate(outerDelta);
        }
      }
    }

    _outerPosition!.didEndScroll();
    for (final _NestedScrollPosition position in _innerPositions) {
      position.didEndScroll();
    }
    goBallistic(0.0);
  }

  @override
  double setPixels(double newPixels) {
    assert(false);
    return 0.0;
  }

  ScrollHoldController hold(VoidCallback holdCancelCallback) {
    beginActivity(
      HoldScrollActivity(delegate: _outerPosition!, onHoldCanceled: holdCancelCallback),
      (_NestedScrollPosition position) => HoldScrollActivity(delegate: position),
    );
    return this;
  }

  @override
  void cancel() {
    goBallistic(0.0);
  }

  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) {
    final drag = ScrollDragController(
      delegate: this,
      details: details,
      onDragCanceled: dragCancelCallback,
    );
    beginActivity(
      DragScrollActivity(_outerPosition!, drag),
      (_NestedScrollPosition position) => DragScrollActivity(position, drag),
    );
    assert(_currentDrag == null);
    _currentDrag = drag;
    return drag;
  }

  @override
  void applyUserOffset(double delta) {
    updateUserScrollDirection(delta > 0.0 ? ScrollDirection.forward : ScrollDirection.reverse);
    assert(delta != 0.0);
    if (_innerPositions.isEmpty) {
      _outerPosition!.applyFullDragUpdate(delta);
    } else if (delta < 0.0) {
      // Dragging "up"
      // Prioritize getting rid of any inner overscroll, and then the outer
      // view, so that the app bar will scroll out of the way asap.
      var outerDelta = delta;
      for (final _NestedScrollPosition position in _innerPositions) {
        if (position.pixels < 0.0) {
          // This inner position is in overscroll.
          final double potentialOuterDelta = position.applyClampedDragUpdate(delta);
          // In case there are multiple positions in varying states of
          // overscroll, the first to 'reach' the outer view above takes
          // precedence.
          outerDelta = math.max(outerDelta, potentialOuterDelta);
        }
      }
      if (outerDelta.abs() > precisionErrorTolerance) {
        final double innerDelta = _outerPosition!.applyClampedDragUpdate(outerDelta);
        if (innerDelta != 0.0) {
          for (final _NestedScrollPosition position in _innerPositions) {
            position.applyFullDragUpdate(innerDelta);
          }
        }
      }
    } else {
      // Dragging "down" - delta is positive
      var innerDelta = delta;
      // Apply delta to the outer header first if it is configured to float.
      if (_floatHeaderSlivers) {
        innerDelta = _outerPosition!.applyClampedDragUpdate(delta);
      }

      if (innerDelta != 0.0) {
        // Apply the innerDelta, if we have not floated in the outer scrollable,
        // any leftover delta after this will be passed on to the outer
        // scrollable by the outerDelta.
        var outerDelta = 0.0; // it will go positive if it changes
        final overscrolls = <double>[];
        final List<_NestedScrollPosition> innerPositions = _innerPositions.toList();
        for (final position in innerPositions) {
          final double overscroll = position.applyClampedDragUpdate(innerDelta);
          outerDelta = math.max(outerDelta, overscroll);
          overscrolls.add(overscroll);
        }
        if (outerDelta != 0.0) {
          outerDelta -= _outerPosition!.applyClampedDragUpdate(outerDelta);
        }

        // Now deal with any overscroll
        for (var i = 0; i < innerPositions.length; ++i) {
          final double remainingDelta = overscrolls[i] - outerDelta;
          if (remainingDelta > 0.0) {
            innerPositions[i].applyFullDragUpdate(remainingDelta);
          }
        }
      }
    }
  }

  void setParent(ScrollController? value) {
    _parent = value;
    updateParent();
  }

  void updateParent() {
    _outerPosition?.setParent(_parent ?? PrimaryScrollController.maybeOf(_state.context));
  }

  @mustCallSuper
  void dispose() {
    assert(debugMaybeDispatchDisposed(this));
    _currentDrag?.dispose();
    _currentDrag = null;
    _outerController.dispose();
    _innerController.dispose();
  }

  @override
  String toString() =>
      '${objectRuntimeType(this, '_NestedScrollCoordinator')}(outer=$_outerController; inner=$_innerController)';
}

class _NestedScrollController extends ScrollController {
  _NestedScrollController(this.coordinator, {super.initialScrollOffset, super.debugLabel});

  final _NestedScrollCoordinator coordinator;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _NestedScrollPosition(
      coordinator: coordinator,
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }

  @override
  void attach(ScrollPosition position) {
    assert(position is _NestedScrollPosition);
    super.attach(position);
    coordinator.updateParent();
    coordinator.updateCanDrag();
    position.addListener(_scheduleUpdateShadow);
    _scheduleUpdateShadow();
  }

  @override
  void detach(ScrollPosition position) {
    assert(position is _NestedScrollPosition);
    (position as _NestedScrollPosition).setParent(null);
    position.removeListener(_scheduleUpdateShadow);
    super.detach(position);
    _scheduleUpdateShadow(checkScrollDirection: position.isScrollingNotifier.value);
  }

  void _scheduleUpdateShadow({bool checkScrollDirection = false}) {
    // We do this asynchronously for attach() so that the new position has had
    // time to be initialized, and we do it asynchronously for detach() and from
    // the position change notifications because those happen synchronously
    // during a frame, at a time where it's too late to call setState. Since the
    // result is usually animated, the lag incurred is no big deal.
    SchedulerBinding.instance.addPostFrameCallback((Duration timeStamp) {
      coordinator.updateShadow();
      // A detached position may have been the last one scrolling, or it may
      // have transferred its activity to a replacement in the same frame.
      if (checkScrollDirection && coordinator._state.mounted) {
        coordinator.updateUserScrollDirectionIfIdle();
      }
    }, debugLabel: 'NestedScrollController.updateShadow');
  }

  Iterable<_NestedScrollPosition> get nestedPositions {
    return positions.cast<_NestedScrollPosition>();
  }
}

// The _NestedScrollPosition is used by both the inner and outer viewports of a
// NestedScrollView. It tracks the offset to use for those viewports, and knows
// about the _NestedScrollCoordinator, so that when activities are triggered on
// this class, they can defer, or be influenced by, the coordinator.
class _NestedScrollPosition extends ScrollPosition implements ScrollActivityDelegate {
  _NestedScrollPosition({
    required super.physics,
    required super.context,
    double initialPixels = 0.0,
    super.oldPosition,
    super.debugLabel,
    required this.coordinator,
  }) : _tickerMode = TickerMode.getValuesNotifier(context.storageContext) {
    if (!hasPixels) {
      correctPixels(initialPixels);
    }
    if (activity == null) {
      goIdle();
    }
    assert(activity != null);
    saveScrollOffset(); // in case we didn't restore but could, so that we don't restore it later
  }

  final _NestedScrollCoordinator coordinator;

  TickerProvider get vsync => context.vsync;

  ScrollController? _parent;

  void setParent(ScrollController? value) {
    _parent?.detach(this);
    _parent = value;
    _parent?.attach(this);
  }

  @override
  AxisDirection get axisDirection => context.axisDirection;

  bool _isCurrentActivity(ScrollActivity candidate) => identical(activity, candidate);

  @override
  void absorb(ScrollPosition other) {
    super.absorb(other);
    if (other is _NestedScrollPosition) {
      // A position may already be idle while its partner still reads the shared
      // simulation. Rebind through absorption, not only an active delegate.
      final simulations = <_NestedCoordinatedSimulation>{};
      final groups = <_NestedBallisticGroup>{};
      final _NestedScrollPosition? outer = coordinator._outerPosition;
      for (final position in <_NestedScrollPosition>[
        this,
        if (outer != null) outer,
        ...coordinator._innerPositions,
      ]) {
        final ScrollActivity? current = position.activity;
        if (current is _NestedCoordinatedBallisticActivity) {
          simulations.add(current.simulation);
        } else if (current is _NestedGroupedBallisticActivity) {
          groups.add(current.group);
        }
      }
      for (final simulation in simulations) {
        simulation.replacePosition(other, this);
      }
      for (final group in groups) {
        group.replacePosition(other, this);
      }
    }
    activity!.updateDelegate(this);
  }

  @override
  void restoreScrollOffset() {
    if (coordinator.canScrollBody) {
      super.restoreScrollOffset();
    }
  }

  // Returns the amount of delta that was not used.
  //
  // Positive delta means going down (exposing stuff above), negative delta
  // going up (exposing stuff below).
  double applyClampedDragUpdate(double delta) {
    assert(delta != 0.0);
    // If we are going towards the maxScrollExtent (negative scroll offset),
    // then the furthest we can be in the minScrollExtent direction is negative
    // infinity. For example, if we are already overscrolled, then scrolling to
    // reduce the overscroll should not disallow the overscroll.
    //
    // If we are going towards the minScrollExtent (positive scroll offset),
    // then the furthest we can be in the minScrollExtent direction is wherever
    // we are now, if we are already overscrolled (in which case pixels is less
    // than the minScrollExtent), or the minScrollExtent if we are not.
    //
    // In other words, we cannot, via applyClampedDragUpdate, _enter_ an
    // overscroll situation.
    //
    // An overscroll situation might be nonetheless entered via several means.
    // One is if the physics allow it, via applyFullDragUpdate (see below). An
    // overscroll situation can also be forced, e.g. if the scroll position is
    // artificially set using the scroll controller.
    final double min = delta < 0.0 ? -double.infinity : math.min(minScrollExtent, pixels);
    // The logic for max is equivalent but on the other side.
    final double max = delta > 0.0
        ? double.infinity
        // If pixels < 0.0, then we are currently in overscroll. The max should be
        // 0.0, representing the end of the overscrolled portion.
        : pixels < 0.0
        ? 0.0
        : math.max(maxScrollExtent, pixels);
    final double oldPixels = pixels;
    final double newPixels = clampDouble(pixels - delta, min, max);
    final double clampedDelta = newPixels - pixels;
    if (clampedDelta == 0.0) {
      return delta;
    }
    final double overscroll = physics.applyBoundaryConditions(this, newPixels);
    final double actualNewPixels = newPixels - overscroll;
    final double offset = actualNewPixels - oldPixels;
    if (offset != 0.0) {
      forcePixels(actualNewPixels);
      didUpdateScrollPositionBy(offset);
    }

    final double result = delta + offset;
    if (result.abs() < precisionErrorTolerance) {
      return 0.0;
    }
    return result;
  }

  // Returns the overscroll.
  double applyFullDragUpdate(double delta) {
    assert(delta != 0.0);
    final double oldPixels = pixels;
    // Apply friction:
    final double newPixels = pixels - physics.applyPhysicsToUserOffset(this, delta);
    if ((oldPixels - newPixels).abs() < precisionErrorTolerance) {
      // Delta is so small we can drop it.
      return 0.0;
    }
    // Check for overscroll:
    final double overscroll = physics.applyBoundaryConditions(this, newPixels);
    final double actualNewPixels = newPixels - overscroll;
    if (actualNewPixels != oldPixels) {
      forcePixels(actualNewPixels);
      didUpdateScrollPositionBy(actualNewPixels - oldPixels);
    }
    if (overscroll != 0.0) {
      didOverscrollBy(overscroll);
      return overscroll;
    }
    return 0.0;
  }

  // Returns the amount of delta that was not used.
  //
  // Negative delta represents a forward ScrollDirection, while the positive
  // would be a reverse ScrollDirection.
  //
  // The method doesn't take into account the effects of [ScrollPhysics].
  double applyClampedPointerSignalUpdate(double delta) {
    assert(delta != 0.0);

    final double min = delta > 0.0 ? -double.infinity : math.min(minScrollExtent, pixels);
    // The logic for max is equivalent but on the other side.
    final double max = delta < 0.0 ? double.infinity : math.max(maxScrollExtent, pixels);
    final double newPixels = clampDouble(pixels + delta, min, max);
    final double clampedDelta = newPixels - pixels;
    if (clampedDelta == 0.0) {
      return delta;
    }
    forcePixels(newPixels);
    didUpdateScrollPositionBy(clampedDelta);
    return delta - clampedDelta;
  }

  @override
  ScrollDirection get userScrollDirection => coordinator.userScrollDirection;

  // A removed scrollable can stay attached until the end of the frame. Read
  // its current ticker mode without looking up an ancestor after deactivation.
  final ValueListenable<TickerModeData> _tickerMode;
  bool get _tickersEnabled => _tickerMode.value.enabled;

  DrivenScrollActivity createDrivenScrollActivity(double to, Duration duration, Curve curve) {
    return DrivenScrollActivity(
      this,
      from: pixels,
      to: to,
      duration: duration,
      curve: curve,
      vsync: vsync,
    );
  }

  @override
  double applyUserOffset(double delta) {
    assert(false);
    return 0.0;
  }

  // This is called by activities when they finish their work.
  @override
  void goIdle() {
    beginActivity(IdleScrollActivity(this));
    coordinator.updateUserScrollDirectionIfIdle();
  }

  // This is called by activities when they finish their work and want to go
  // ballistic.
  @override
  void goBallistic(double velocity) {
    Simulation? simulation;
    if (velocity != 0.0 || outOfRange) {
      simulation = physics.createBallisticSimulation(this, velocity);
    }
    beginActivity(createBallisticScrollActivity(simulation));
    coordinator.updateUserScrollDirectionIfIdle();
  }

  ScrollActivity createBallisticScrollActivity(Simulation? simulation) {
    return simulation == null
        ? IdleScrollActivity(this)
        : BallisticScrollActivity(this, simulation, context.vsync, shouldIgnorePointer);
  }

  @override
  Future<void> animateTo(double to, {required Duration duration, required Curve curve}) {
    return coordinator.animateTo(
      coordinator.unnestOffset(to, this),
      duration: duration,
      curve: curve,
    );
  }

  @override
  void jumpTo(double value) {
    return coordinator.jumpTo(coordinator.unnestOffset(value, this));
  }

  @override
  void pointerScroll(double delta) {
    return coordinator.pointerScroll(delta);
  }

  @override
  void jumpToWithoutSettling(double value) {
    assert(false);
  }

  void localJumpTo(double value) {
    if (pixels != value) {
      final double oldPixels = pixels;
      forcePixels(value);
      didStartScroll();
      didUpdateScrollPositionBy(pixels - oldPixels);
      didEndScroll();
    }
  }

  /// Corrects [pixels] back within `[minScrollExtent, maxScrollExtent]` if
  /// it is currently outside that range.
  ///
  /// A header sliver's extent (e.g. a [SliverAppBar]'s `expandedHeight`) can
  /// change mid-fling, leaving this position transiently out of range for
  /// one frame until the next layout catches up.
  /// `RangeMaintainingScrollPhysics` intentionally skips its usual
  /// correction while a ballistic activity is in flight, so nothing else
  /// corrects it in that window. The coordinator calls this before starting
  /// ballistic motion, even when the header is the only attached position.
  void correctPixelsIfOutOfRange() {
    // Not haveDimensions: this can run before that bookkeeping flag is set,
    // e.g. via ScrollPosition.restoreOffset -> jumpTo -> goBallistic during
    // state restoration, even though pixels/minScrollExtent/maxScrollExtent
    // already hold valid values by then.
    assert(hasPixels && hasContentDimensions);
    if (pixels < minScrollExtent || pixels > maxScrollExtent) {
      correctPixels(clampDouble(pixels, minScrollExtent, maxScrollExtent));
    }
  }

  @override
  void applyNewDimensions() {
    super.applyNewDimensions();
    coordinator.updateCanDrag();
  }

  void updateCanDrag(bool innerCanDrag) {
    // This is only called for the outer position
    assert(coordinator._outerPosition == this);
    context.setCanDrag(
      // This refers to the physics of the actual outer scroll position, not
      // the whole NestedScrollView, since it is possible to have different
      // ScrollPhysics for the inner and outer positions.
      physics.shouldAcceptUserOffset(this) || innerCanDrag,
    );
  }

  @override
  ScrollHoldController hold(VoidCallback holdCancelCallback) {
    return coordinator.hold(holdCancelCallback);
  }

  @override
  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) {
    return coordinator.drag(details, dragCancelCallback);
  }
}

/// Coordinates the shared header without letting an early body pull it open.
///
/// Bodies recover their own overscroll before competing for the header. While
/// waiting, each body advances on its own clock until it reaches an outer phase.
/// The last arrival supplies the shared header's velocity. The other bodies
/// that need the header retain their offsets while it moves. A body that no
/// longer needs a header phase continues with its own physics and velocity.
/// A group with no outer phases is independent from the start.
///
/// All position activities read the same cached frame state. Replacing a
/// position transfers its simulation to the new delegate; detaching one removes
/// it from the group without restarting the remaining activities' clocks.
/// Each activity supplies its animation time through [_NestedGroupSimulation].
/// Only a time newer than [_time] advances the group, so x, dx, and isDone reads
/// by different positions at the same time observe the same handoff.
///
/// A dependent group either waits for the participating bodies or starts with a
/// header leader. Only the leader advances the header. When it reaches the
/// boundary, the waiting bodies resume from their retained offsets with the
/// leader's arrival velocity. Bodies whose recovery has settled stay idle. A
/// reverse fling keeps the header closed while a body that no longer needs
/// the header remains scrolled. Such a body can finish recovering independently.
/// Detaching all bodies switches to an outer-only simulation. Newly attached
/// bodies do not join the group.
class _NestedBallisticGroup {
  _NestedBallisticGroup(
    this.coordinator,
    this.outer,
    List<_NestedScrollPosition> bodies,
    double velocity, {
    _NestedBallisticGroup? previousGroup,
  }) : _reverse = velocity < 0.0 {
    final bool holdBeforeOuter = _reverse || bodies.any((body) => body.outOfRange);
    for (final body in bodies) {
      // A group restart shares the header velocity only with bodies that
      // still need its handoff. The others retain their motion or rest.
      final _NestedCoordinatedSimulation? previous = previousGroup?._simulations[body];
      final bool bodyOnly = previous?.outerFinished ?? false;
      _simulations[body] = _NestedCoordinatedSimulation(
        coordinator,
        outer,
        body,
        bodyOnly ? previous!._velocity : velocity,
        holdBeforeOuter: holdBeforeOuter,
        bodyOnly: bodyOnly,
        settled: bodyOnly && previous!._done && !body.outOfRange,
      );
    }
    _independent = _simulations.values.every((simulation) => simulation.outerFinished);
    _waiting = !_independent && holdBeforeOuter;
    if (_waiting && _stoppedShort) {
      _finishWithoutHeader();
    } else if (!_waiting && !_independent) {
      _leader = _participants.reduce((a, b) => a.innerStart <= b.innerStart ? a : b);
      for (final _NestedCoordinatedSimulation simulation in _participants) {
        if (simulation != _leader) {
          // Only the leader may restart the header if its physics changes.
          simulation._waitingForOuter = true;
        }
      }
    }
  }

  final _NestedScrollCoordinator coordinator;
  _NestedScrollPosition outer;
  final bool _reverse;
  final _simulations = <_NestedScrollPosition, _NestedCoordinatedSimulation>{};
  _NestedCoordinatedSimulation? _leader;
  // Waiting ends when every participant has arrived and a leader is selected,
  // or when the header can no longer move.
  late bool _waiting;
  // True when no trajectory needs a header phase, either at construction or
  // after the shared fling ends. Bodies then advance independently.
  late bool _independent;
  // True once the leader releases the waiting bodies at the header boundary,
  // or when the group finishes without a header phase.
  bool _released = false;
  double _time = 0.0;
  Simulation? _outerOnly;
  double _outerEpoch = 0.0;

  void replacePosition(_NestedScrollPosition previous, _NestedScrollPosition replacement) {
    if (identical(outer, previous)) {
      outer = replacement;
    }
    final _NestedCoordinatedSimulation? simulation = _simulations.remove(previous);
    if (simulation != null) {
      _simulations[replacement] = simulation;
    }
    for (final _NestedCoordinatedSimulation simulation in _simulations.values) {
      simulation.replacePosition(previous, replacement);
    }
    if (_leader != null && !_simulations.containsValue(_leader)) {
      _leader!.replacePosition(previous, replacement);
    }
  }

  bool updateDimensions() {
    if (_leader != null &&
        !_simulations.containsValue(_leader) &&
        !_leader!.tryUpdateDimensions()) {
      // A detached leader can still own the header. Restart only its outer-only
      // segment so a resize does not transfer its velocity to settled bodies.
      outer.correctPixelsIfOutOfRange();
      _leader!.outerMetrics = outer.copyWith();
      _leader!._outerPixels = outer.pixels;
      _leader!._pixels = outer.pixels;
      _leader!._startSegment();
    }
    final failed = <_NestedScrollPosition>[
      for (final entry in _simulations.entries)
        if (!entry.value.tryUpdateDimensions()) entry.key,
    ];
    if (failed.isEmpty) {
      return true;
    }
    if (_independent ||
        _released ||
        (_leader?._independentOuter ?? false) ||
        failed.every((position) => _simulations[position]!.outerFinished)) {
      // These bodies no longer need a header handoff. Restart only the
      // affected trajectories, each at its own velocity.
      outer.correctPixelsIfOutOfRange();
      for (final position in failed) {
        final _NestedCoordinatedSimulation previous = _simulations[position]!;
        final replacement = _NestedCoordinatedSimulation(
          coordinator,
          outer,
          position,
          previous._velocity,
          bodyOnly: true,
          settled: previous._done && !position.outOfRange,
          startTime: _time,
        );
        _simulations[position] = replacement;
        if (identical(_leader, previous)) {
          _leader = replacement;
        }
      }
      return true;
    }
    if (!_waiting) {
      return false;
    }
    // The waiting header reports zero velocity, but its bodies may still be
    // moving. Restart each body from its own state instead of restarting the
    // whole coordinator with the header's velocity.
    outer.correctPixelsIfOutOfRange();
    _simulations.updateAll((position, previous) {
      final bool inRange = !position.outOfRange;
      final bool stoppedInRange = previous._done && inRange;
      // A recovery spring can turn before layout brings the body back into
      // range. Its return velocity must not drive the header the other way.
      final bool oppositeDirection =
          previous._velocity != 0.0 && (previous._velocity < 0.0) != _reverse;
      final replacement = _NestedCoordinatedSimulation(
        coordinator,
        outer,
        position,
        previous._velocity,
        holdBeforeOuter: true,
        bodyOnly: inRange && (oppositeDirection || previous.outerFinished),
        stoppedBeforeOuter: stoppedInRange && !previous.outerFinished,
        settled: stoppedInRange && previous.outerFinished,
        startTime: _time,
      );
      if (previous._waitingForOuter && replacement._waitingForOuter) {
        replacement._bodyArrival = previous._bodyArrival;
      }
      return replacement;
    });
    return true;
  }

  double restartVelocity(_NestedScrollPosition position) {
    if (_movingHeader) {
      return _leader!._velocity;
    }
    if (position == outer) {
      return velocity(position);
    }
    return _simulations[position]!._velocity;
  }

  void advance(double time) {
    if (time <= _time) {
      return;
    }
    final double previousVelocity =
        _leader?._velocity ??
        _simulations.values.fold<double>(
          0.0,
          (velocity, simulation) =>
              velocity.abs() > simulation._velocity.abs() ? velocity : simulation._velocity,
        );
    _simulations.removeWhere((position, _) => !coordinator._innerPositions.contains(position));
    if (_simulations.isEmpty) {
      if (_outerOnly == null) {
        _outerEpoch = _time;
        _outerOnly = outer.physics.createBallisticSimulation(outer, previousVelocity);
      }
      _time = time;
      return;
    }
    if (_leader != null && !_simulations.containsValue(_leader)) {
      // Rebuild from the remaining positions after the header's owning body
      // detaches. Newly attached positions do not join an existing fling.
      final double velocity = _leader!._velocity;
      final Iterable<_NestedCoordinatedSimulation> candidates = _participants;
      if (_released) {
        _leader = _simulations.values.first;
      } else if (candidates.isNotEmpty) {
        _leader = candidates.first;
        _leader!._outerPixels = outer.pixels;
        _leader!._innerPixels = _leader!.inner.pixels;
        _leader!._pixels = outer.pixels + _leader!.inner.pixels - _leader!.inner.minScrollExtent;
        _leader!._resumeOuter(_time, velocity);
      }
      // With only settled bodies remaining, the detached leader's trajectory
      // switches to outer-only motion in _advance. Do not revive a body to
      // provide the header's remaining motion.
    }
    if (_independent) {
      for (final _NestedCoordinatedSimulation simulation in _simulations.values) {
        simulation._advance(time);
      }
    } else {
      if (_waiting) {
        for (final _NestedCoordinatedSimulation simulation in _simulations.values) {
          simulation._advance(time);
        }
        final List<_NestedCoordinatedSimulation> participants = _participants.toList();
        if (participants.isEmpty || _stoppedShort) {
          _finishWithoutHeader();
        } else if (participants.every((simulation) => simulation._waitingForOuter)) {
          // Arrival time, rather than initial offset or frame callback order,
          // determines which body's velocity starts the header. For equal
          // times use the greater speed, independently of attachment order.
          _leader = participants.reduce((a, b) {
            final (time: double leftTime, velocity: double leftVelocity) = a._bodyArrival!;
            final (time: double rightTime, velocity: double rightVelocity) = b._bodyArrival!;
            return switch (leftTime.compareTo(rightTime)) {
              > 0 => a,
              < 0 => b,
              _ => leftVelocity.abs() >= rightVelocity.abs() ? a : b,
            };
          });
          final ({double time, double velocity}) arrival = _leader!._bodyArrival!;
          // Detaching an unfinished body can release bodies that arrived in
          // an earlier frame. Start now instead of replaying their wait time.
          final double startTime = _simulations.values.fold<double>(
            math.max(arrival.time, _time),
            (time, simulation) => math.max(time, simulation._settledRecoveryTime ?? 0.0),
          );
          _leader!._resumeOuter(startTime, arrival.velocity);
          _waiting = false;
        }
      }
      if (!_waiting && !_independent) {
        _leader!._advance(time);
        final ({double time, double velocity})? arrival = _leader!._outerArrival;
        if (arrival != null && !_released) {
          for (final _NestedCoordinatedSimulation simulation in _simulations.values) {
            if (simulation != _leader && !simulation.outerFinished) {
              simulation._resumeBody(arrival.time, arrival.velocity, _leader!._outerPixels);
            }
          }
          _released = true;
        }
        for (final _NestedCoordinatedSimulation simulation in _simulations.values) {
          if (simulation != _leader && (_released || simulation.outerFinished)) {
            simulation._advance(time);
          }
        }
      }
    }
    _time = time;
  }

  // Include bodies that stopped before their header phase: they must still
  // prevent the header from opening while their content remains scrolled.
  // A settled recovery has a terminal body phase and is not a participant.
  Iterable<_NestedCoordinatedSimulation> get _participants => _simulations.values.where(
    (simulation) => simulation._waitingForOuter || !simulation.outerFinished,
  );

  // A body past its start keeps the header closed even if its content shrank
  // and it is still springing back to its new end.
  bool get _blockedByScrolledBody =>
      _reverse &&
      _simulations.values.any(
        (simulation) =>
            simulation.outerFinished && simulation._innerPixels > simulation.inner.minScrollExtent,
      );

  bool get _stoppedShort =>
      (_blockedByScrolledBody ||
          _participants.any((simulation) => !simulation._waitingForOuter && simulation._done)) &&
      _participants.every((simulation) => simulation._waitingForOuter || simulation._done);

  void _finishWithoutHeader() {
    // Detaching a blocking body later must not restart the idle participants.
    for (final _NestedCoordinatedSimulation simulation in _participants) {
      simulation._stopBody();
    }
    _waiting = false;
    _independent = true;
    _released = true;
  }

  // The leader controls completion while the shared header is moving.
  bool get _movingHeader => !_independent && !_waiting && !_released;

  double offset(_NestedScrollPosition position) {
    if (position == outer) {
      if (_simulations.isEmpty) {
        return _outerOnly?.x(_time - _outerEpoch) ?? outer.pixels;
      }
      return _leader == null ? outer.pixels : _leader!.outerOffset;
    }
    return _simulations[position]!.innerOffset;
  }

  double velocity(_NestedScrollPosition position) {
    if (position == outer) {
      if (_simulations.isEmpty) {
        return _outerOnly?.dx(_time - _outerEpoch) ?? 0.0;
      }
      return _waiting || _independent || _leader!.outerFinished ? 0.0 : _leader!._velocity;
    }
    final _NestedCoordinatedSimulation simulation = _simulations[position]!;
    if ((_movingHeader && !simulation.outerFinished) ||
        simulation._waitingForOuter ||
        simulation._phases[simulation._phase].outer) {
      return 0.0;
    }
    return simulation._done ? 0.0 : simulation._velocity;
  }

  bool done(_NestedScrollPosition position) {
    if (position == outer) {
      if (_simulations.isEmpty) {
        return _outerOnly?.isDone(_time - _outerEpoch) ?? true;
      }
      return _independent || (!_waiting && (_leader!._done || _leader!.outerFinished));
    }
    final _NestedCoordinatedSimulation simulation = _simulations[position]!;
    if (_movingHeader && !simulation.outerFinished) {
      return _leader!._done;
    }
    return !_waiting && simulation._done;
  }
}

/// Exposes one position's view of a group's cached trajectory to its activity.
///
/// Reads advance the shared clock before selecting this position's offset,
/// velocity, or completion state. This wrapper does not own a separate physics
/// simulation, and its position reference follows activity delegate replacement.
class _NestedGroupSimulation extends Simulation {
  _NestedGroupSimulation(this.group, this.position);
  final _NestedBallisticGroup group;
  _NestedScrollPosition position;
  @override
  double x(double time) {
    group.advance(time);
    return group.offset(position);
  }

  @override
  double dx(double time) {
    group.advance(time);
    return group.velocity(position);
  }

  @override
  bool isDone(double time) {
    group.advance(time);
    return group.done(position);
  }
}

/// Drives one position while sharing motion and lifecycle with its group.
///
/// Position absorption updates the delegate and wrapper without resetting the
/// animation clock. Dimension changes first try to preserve each trajectory.
/// Independent or released bodies restart separately with their own velocities;
/// during a shared header phase the coordinator can rebuild the whole group.
class _NestedGroupedBallisticActivity extends BallisticScrollActivity {
  _NestedGroupedBallisticActivity(_NestedBallisticGroup group, _NestedScrollPosition position)
    : this._(group, position, _NestedGroupSimulation(group, position));

  _NestedGroupedBallisticActivity._(this.group, _NestedScrollPosition position, this.simulation)
    : super(position, simulation, position.vsync, position.shouldIgnorePointer);
  final _NestedBallisticGroup group;
  final _NestedGroupSimulation simulation;

  @override
  bool get shouldIgnorePointer =>
      !(identical(simulation.position, group.outer) &&
          group._simulations.values.any((simulation) => simulation._recovering)) &&
      super.shouldIgnorePointer;

  @override
  bool applyMoveTo(double value) {
    final _NestedScrollPosition position = simulation.position;
    // Once all bodies detach, a bouncing outer simulation can run past the
    // fixed header extent. Stop it on the first overshooting frame.
    final double target = identical(position, group.outer)
        ? clampDouble(value, position.minScrollExtent, position.maxScrollExtent)
        : value;
    final bool applied = super.applyMoveTo(target);
    if (!position._isCurrentActivity(this)) {
      // An offset listener took over the position while applying the move.
      return true;
    }
    position.context.setIgnorePointer(shouldIgnorePointer);
    return applied && (target - value).abs() <= precisionErrorTolerance;
  }

  @override
  void updateDelegate(ScrollActivityDelegate value) {
    super.updateDelegate(value);
    simulation.position = value as _NestedScrollPosition;
  }

  @override
  void resetActivity() {
    group.coordinator.goBallistic(group.restartVelocity(simulation.position), previousGroup: group);
  }

  @override
  void applyNewDimensions() {
    if (!group.updateDimensions()) {
      resetActivity();
    }
  }
}

/// One header or body stage in a coordinated ballistic trajectory.
///
/// A null [end] denotes a terminal phase. [bodyOuter] translates the body's
/// bounds by the stationary header's offset; combining it with an [end] denotes
/// recovery from an initial body overscroll.
class _NestedPhase {
  const _NestedPhase.header({required double this.end}) : outer = true, bodyOuter = null;

  const _NestedPhase.body({this.end, this.bodyOuter}) : outer = false;

  // After this trajectory's body detaches, the header uses its own coordinates.
  const _NestedPhase.outerOnly() : outer = true, end = null, bodyOuter = null;

  final bool outer;
  final double? end;
  final double? bodyOuter;

  bool get isTerminal => end == null;
  bool get isRecovery => !isTerminal && bodyOuter != null;
}

/// A trajectory whose active phase moves either the header or one body.
///
/// Physics sees a combined coordinate: outer + inner - inner.minScrollExtent.
/// The component offsets are retained separately, since their sum cannot reveal
/// an overscrolled body behind a partially collapsed header. Only the component
/// owned by the current phase receives its displacement. Each phase uses its
/// owner's configured physics; inheriting the same default does not merge the
/// header and body into a single physics policy.
///
/// An initially out-of-range body first recovers using its own bounds translated
/// into combined coordinates. At the recovery boundary, phases are selected
/// again using the arrival velocity and the unchanged header position. Unlike
/// a standalone list's spring, recovery intentionally transfers a velocity at
/// or above the body's tolerance into a new phase. A sub-tolerance arrival
/// settles at the body boundary without requesting a header phase. Forward
/// motion collapses the header before moving even an already scrolled body;
/// reverse motion drains the body before expanding the header. The final body
/// phase uses its translated bounds to handle terminal overscroll.
///
/// Each phase records its owner and a combined-coordinate end, or null for a
/// terminal phase. From an in-range start, positive velocity selects header then
/// body; negative velocity selects body-to-start, header, then body. Already
/// completed parts are omitted. At zero velocity this trajectory selects the
/// terminal body phase. If all bodies are in range, the coordinator separately
/// asks the outer physics to settle the header at zero velocity.
/// An out-of-range start first selects recovery to the nearest body boundary,
/// then rebuilds the list from that boundary's position and velocity. A
/// bodyOuter value translates the body's bounds by the stationary header position.
///
/// Future-phase candidates avoid restarting a trajectory that the next physics
/// would continue unchanged. They share the active segment's starting state and
/// epoch, and remain eligible only while every sampled x and dx differs by at
/// most precisionErrorTolerance and isDone agrees. At a boundary, the next
/// retained candidate is adopted with the same epoch; otherwise a new segment
/// starts from the boundary state. A rejected candidate cannot be revived by a
/// later bounds update, and matching physics types alone never permit adoption.
/// Each segment creates its active simulation and candidates for later phases.
/// A boundary search creates two more simulations from the segment's starting
/// state: one coarse forward scan and one fine forward scan of the bracket.
/// Both advance monotonically. The fine bracket's time and velocity are linearly
/// interpolated; the component offsets are placed exactly at the boundary.
///
/// Activities (or the group) call x, dx, and isDone with their animation time.
/// [_advance] caches the newest time, while each segment sees time relative to
/// its epoch. Position absorption retains that clock: replacing the active
/// owner restarts its segment at the current state; replacing an inactive owner
/// discards only that owner's candidates. Dimension updates retain a trajectory
/// only if it reproduces the current state. If the trajectory keeps driving the
/// header after its body detaches, it switches to outer-only coordinates. Groups
/// handle participant removal before advancing their trajectories.
class _NestedCoordinatedSimulation extends Simulation {
  _NestedCoordinatedSimulation(
    this.coordinator,
    this.outer,
    this.inner,
    double velocity, {
    bool holdBeforeOuter = false,
    bool bodyOnly = false,
    bool stoppedBeforeOuter = false,
    bool settled = false,
    double startTime = 0.0,
  }) : _time = startTime,
       innerStart = inner.pixels,
       combinedMax = math.max(
         outer.maxScrollExtent,
         outer.maxScrollExtent + (inner.maxScrollExtent - inner.minScrollExtent),
       ),
       outerMetrics = outer.copyWith(),
       innerMetrics = inner.copyWith() {
    _pixels = outer.pixels + inner.pixels - inner.minScrollExtent;
    _outerPixels = outer.pixels;
    _innerPixels = innerStart;
    _velocity = velocity;
    _holdBeforeOuter = holdBeforeOuter;
    if (settled) {
      _phases.add(_NestedPhase.body(bodyOuter: _outerPixels));
      _done = true;
      return;
    }
    if (stoppedBeforeOuter) {
      // A dimension update must retain a stopped body's veto even when its
      // zero velocity would otherwise select only a terminal body phase.
      _phases.add(_NestedPhase.body(end: _outerPixels));
      _phases.add(_NestedPhase.header(end: outer.minScrollExtent));
      _startSegment();
      _done = true;
      return;
    }
    if (bodyOnly) {
      _phases.add(_NestedPhase.body(bodyOuter: _outerPixels));
    } else {
      _buildPhases();
    }
    _startSegment();
    if (velocity == 0.0 && _done && _recovering && _pixels == _phases[_phase].end) {
      // A spring can start at its end within tolerance. The overscroll can
      // also round away when translated into combined coordinates. Let the
      // body's activity publish the exact edge even though motion is done.
      final double edge = clampDouble(innerStart, inner.minScrollExtent, inner.maxScrollExtent);
      if (_segment == null) {
        // The combined metrics lost the overscroll. Ask the body's physics
        // whether it would really settle at the edge in its own coordinates.
        final Simulation? local = inner.physics.createBallisticSimulation(inner, 0.0);
        if (local == null || !local.isDone(0.0) || local.x(0.0) != edge) {
          return;
        }
      }
      _innerPixels = edge;
      _stopBody();
    }
  }

  void _buildPhases() {
    _phase = 0;
    _phases.clear();
    if (_innerPixels < inner.minScrollExtent || _innerPixels > inner.maxScrollExtent) {
      _phases.add(
        _NestedPhase.body(
          end:
              _outerPixels +
              clampDouble(_innerPixels, inner.minScrollExtent, inner.maxScrollExtent) -
              inner.minScrollExtent,
          bodyOuter: _outerPixels,
        ),
      );
      return;
    }
    double terminalOuter = _outerPixels;
    if (_velocity > 0.0 && _outerPixels < outerMetrics.maxScrollExtent) {
      terminalOuter = outerMetrics.maxScrollExtent;
      // Build the boundary from the destination header and stationary body.
      // Adding then subtracting the current header offset can round below the
      // next body's minimum and turn a forward fling into overscroll recovery.
      _phases.add(
        _NestedPhase.header(end: terminalOuter + (_innerPixels - innerMetrics.minScrollExtent)),
      );
    } else if (_velocity < 0.0 && _outerPixels > outerMetrics.minScrollExtent) {
      if (_innerPixels > innerMetrics.minScrollExtent) {
        _phases.add(_NestedPhase.body(end: _outerPixels));
      }
      terminalOuter = outerMetrics.minScrollExtent;
      _phases.add(_NestedPhase.header(end: terminalOuter));
    }
    _phases.add(_NestedPhase.body(bodyOuter: terminalOuter));
    _waitForOuter();
  }

  bool get _recovering => _phases[_phase].isRecovery;

  bool get _needsInitialRecoveryUpdate =>
      _settledRecoveryTime == 0.0 && _innerPixels != inner.pixels;

  void _stopBody() {
    if (_recovering) {
      _settledRecoveryTime = _time;
    }
    _phases
      ..clear()
      ..add(_NestedPhase.body(bodyOuter: _outerPixels));
    _phase = 0;
    _velocity = 0.0;
    _waitingForOuter = false;
    _done = true;
  }

  void _waitForOuter() {
    if (_holdBeforeOuter && _phases[_phase].outer) {
      _waitingForOuter = true;
      _bodyArrival = (time: _time, velocity: _velocity);
    }
  }

  void _moveTo(double pixels) {
    if (pixels == _pixels) {
      return;
    }
    if (_independentOuter) {
      _outerPixels = pixels;
    } else if (_phases[_phase].outer) {
      _outerPixels = pixels - (_innerPixels - innerMetrics.minScrollExtent);
    } else {
      _innerPixels = pixels - _outerPixels + innerMetrics.minScrollExtent;
    }
    _pixels = pixels;
  }

  final _NestedScrollCoordinator coordinator;
  // Set when this trajectory's body detaches and it continues driving only the
  // outer position. Other attached bodies may already have settled.
  bool _independentOuter = false;
  _NestedScrollPosition outer;
  _NestedScrollPosition inner;
  ScrollMetrics outerMetrics;
  final ScrollMetrics innerMetrics;
  final double innerStart;
  late double _outerPixels;
  late double _innerPixels;
  double combinedMax;
  // Future physics candidates keep the active segment's epoch only while their
  // sampled x, dx, and isDone agree with it. Otherwise the boundary starts a new
  // simulation with the outgoing phase's position and velocity.
  final _coherentSegments = <int, Simulation>{};
  final _phases = <_NestedPhase>[];
  var _phase = 0;
  Simulation? _segment;
  var _segmentEpoch = 0.0;
  late double _segmentStartPixels;
  late double _segmentStartVelocity;
  double _time;
  late double _pixels;
  late double _velocity;
  // A null or completed segment stops time advancement. Releasing a waiting
  // body into its final phase clears this flag before starting that segment.
  bool _done = false;
  // Groups request a pause before the outer phase. Arrival freezes this
  // trajectory until the group either resumes the header or releases the body.
  bool _holdBeforeOuter = false;
  // Arrival sets this flag and freezes _time. Only _resumeOuter and
  // _resumeBody release a parked body.
  bool _waitingForOuter = false;
  ({double time, double velocity})? _bodyArrival;
  ({double time, double velocity})? _outerArrival;
  // Settled recoveries do not supply header velocity, but the header must not
  // start before their boundary arrival, even when a frame spans both phases.
  double? _settledRecoveryTime;

  void _resumeOuter(double time, double velocity) {
    _time = time;
    _velocity = velocity;
    _waitingForOuter = false;
    _holdBeforeOuter = false;
    _startSegment();
  }

  void _resumeBody(double time, double velocity, double outerPixels) {
    _time = time;
    _velocity = velocity;
    _outerPixels = outerPixels;
    _pixels = _outerPixels + _innerPixels - innerMetrics.minScrollExtent;
    _phases
      ..clear()
      ..add(_NestedPhase.body(bodyOuter: _outerPixels));
    _phase = 0;
    _waitingForOuter = false;
    _holdBeforeOuter = false;
    _done = false;
    _startSegment();
  }

  void replacePosition(_NestedScrollPosition previous, _NestedScrollPosition replacement) {
    final bool replacedOuter;
    if (identical(outer, previous)) {
      outer = replacement;
      replacedOuter = true;
    } else if (identical(inner, previous)) {
      inner = replacement;
      replacedOuter = false;
    } else {
      return;
    }
    if (_phases[_phase].outer == replacedOuter) {
      if (_done) {
        return;
      }
      // Absorption keeps the activities' clocks. Start the new physics at the
      // current shared time so replacement does not lose a frame of movement.
      _startSegment();
      return;
    }
    // A waiting position's new physics will be used at the next boundary.
    // Keep the active segment, but discard candidates created by its old physics.
    _coherentSegments.removeWhere((phase, _) => _phases[phase].outer == replacedOuter);
  }

  bool get outerFinished =>
      !_independentOuter && !_recovering && !_phases.skip(_phase).any((phase) => phase.outer);

  bool tryUpdateDimensions() {
    if (outer.minScrollExtent != outerMetrics.minScrollExtent ||
        outer.maxScrollExtent != outerMetrics.maxScrollExtent ||
        outer.viewportDimension != outerMetrics.viewportDimension ||
        (!_independentOuter && inner.minScrollExtent != innerMetrics.minScrollExtent)) {
      return false;
    }
    if (_independentOuter) {
      return true;
    }
    if ((inner.pixels - _innerPixels).abs() > precisionErrorTolerance) {
      // Layout may correct a stationary body when its content shrinks. A
      // matching combined trajectory would still restore the old body offset.
      // Restart from the corrected position instead.
      return false;
    }
    final double newMax = outer.maxScrollExtent + (inner.maxScrollExtent - inner.minScrollExtent);
    if (newMax == combinedMax || (newMax - combinedMax).abs() <= precisionErrorTolerance) {
      return true;
    }
    if (_recovering) {
      // Rebuild the recovery boundary, or resume a fling if the body is now in range.
      return false;
    }
    if (_done && outerFinished) {
      // Header movement can resize a settled body's viewport. There is no live
      // segment to reconstruct. Preserve its stop unless changed bounds require
      // a new recovery, including for bodies retained across a group restart.
      if (_innerPixels < inner.minScrollExtent || _innerPixels > inner.maxScrollExtent) {
        return false;
      }
      combinedMax = newMax;
      return true;
    }
    if (_waitingForOuter) {
      // A parked body has no active segment to reconstruct. Its next segment
      // can use the updated range unless the body now needs to recover.
      if (inner.outOfRange) {
        return false;
      }
      combinedMax = newMax;
      return true;
    }
    // Re-evaluate from the segment's original state so a bounds-only layout
    // update need not discard a simulation's elapsed-time-dependent behavior.
    // Adopt the revised trajectory only if it still reaches the current state.
    final double elapsed = _time - _segmentEpoch;
    Simulation? revised(int phase) => _createSegment(
      phase,
      pixels: _segmentStartPixels,
      velocity: _segmentStartVelocity,
      maxScrollExtent: newMax,
    );
    final Simulation? candidate = revised(_phase);
    if (candidate == null || !_matchesState(candidate, elapsed)) {
      return false;
    }
    combinedMax = newMax;
    _segment = candidate;
    // Only retained candidates have shared the active trajectory's history.
    // A bounds update must not make an already rejected candidate eligible.
    for (final int phase in _coherentSegments.keys.toList()) {
      final Simulation? replacement = revised(phase);
      if (replacement != null && _matchesState(replacement, elapsed)) {
        _coherentSegments[phase] = replacement;
      } else {
        _coherentSegments.remove(phase);
      }
    }
    return true;
  }

  bool _matchesState(Simulation candidate, double elapsed) =>
      (candidate.x(elapsed) - _pixels).abs() <= precisionErrorTolerance &&
      (candidate.dx(elapsed) - _velocity).abs() <= precisionErrorTolerance &&
      candidate.isDone(elapsed) == _done;

  Simulation? _createSegment(
    int phase, {
    double? pixels,
    double? velocity,
    double? maxScrollExtent,
  }) {
    if (_independentOuter) {
      return outer.physics.createBallisticSimulation(
        outer.copyWith(pixels: pixels ?? _pixels),
        velocity ?? _velocity,
      );
    }
    final ScrollPhysics physics = _phases[phase].outer ? outer.physics : inner.physics;
    final double? bodyOuter = _phases[phase].bodyOuter;
    final double extent = maxScrollExtent ?? combinedMax;
    return physics.createBallisticSimulation(
      FixedScrollMetrics(
        minScrollExtent: bodyOuter ?? outerMetrics.minScrollExtent,
        // Add the body's range to its minimum so a zero range stays exact
        // even when the header is at a fractional offset.
        maxScrollExtent: bodyOuter == null
            ? extent
            : bodyOuter + (extent - outerMetrics.maxScrollExtent),
        pixels: pixels ?? _pixels,
        viewportDimension: outerMetrics.viewportDimension,
        axisDirection: outerMetrics.axisDirection,
        devicePixelRatio: outerMetrics.devicePixelRatio,
      ),
      velocity ?? _velocity,
    );
  }

  void _startSegment() {
    // Only the group's leader may start a parked body's header phase. This
    // also applies during construction and position replacement.
    if (_waitingForOuter) {
      return;
    }
    _segmentEpoch = _time;
    _segmentStartPixels = _pixels;
    _segmentStartVelocity = _velocity;
    _coherentSegments.clear();
    _segment = _createSegment(_phase);
    if (_segment == null && _phases[_phase].outer) {
      // A stationary header need not prevent the body from moving or settling.
      // Release this body's wait, and let a group's leader release its peers
      // just as it would after completing a moving header phase.
      _waitingForOuter = false;
      _holdBeforeOuter = false;
      _outerArrival = (time: _time, velocity: _velocity);
      _phases
        ..clear()
        ..add(_NestedPhase.body(bodyOuter: _outerPixels));
      _phase = 0;
      _segment = _createSegment(_phase);
    }
    if (_segment == null) {
      _done = true;
      _velocity = 0.0;
      return;
    }
    _moveTo(_segment!.x(0.0));
    _velocity = _segment!.dx(0.0);
    _done = _segment!.isDone(0.0);
    for (int phase = _phase + 1; phase < _phases.length; phase += 1) {
      final Simulation? candidate = _createSegment(phase);
      if (candidate != null && _matchesState(candidate, 0.0)) {
        _coherentSegments[phase] = candidate;
      }
    }
  }

  void _advance(double time) {
    // Ballistic activities can read x, dx and isDone repeatedly for a frame.
    // Never query the underlying (possibly stateful) simulation backwards.
    if (time <= _time || _done || _waitingForOuter) {
      return;
    }
    if (!_independentOuter && !coordinator._innerPositions.contains(inner)) {
      // Stop waiting for the detached participant without replacing the outer
      // clock. Newly attached bodies retain their existing idle activities.
      final bool wasOuter = _phases[_phase].outer;
      final double shift = outer.pixels - _pixels;
      _independentOuter = true;
      _pixels = outer.pixels;
      _outerPixels = outer.pixels;
      _phases
        ..clear()
        ..add(const _NestedPhase.outerOnly());
      _phase = 0;
      _coherentSegments.clear();
      final Simulation? continuation = wasOuter
          ? _createSegment(
              _phase,
              pixels: _segmentStartPixels + shift,
              velocity: _segmentStartVelocity,
            )
          : null;
      final double elapsed = _time - _segmentEpoch;
      if (continuation != null && _matchesState(continuation, elapsed)) {
        _segment = continuation;
        _segmentStartPixels += shift;
      } else {
        _startSegment();
      }
    }
    while (_time < time && !_done) {
      final nextTime = time;
      final double elapsed = nextTime - _segmentEpoch;
      final double nextPixels = _segment!.x(elapsed);
      final double nextVelocity = _segment!.dx(elapsed);
      final bool nextDone = _segment!.isDone(elapsed);
      _coherentSegments.removeWhere((int phase, Simulation candidate) {
        final double candidatePixels = candidate.x(elapsed);
        final double candidateVelocity = candidate.dx(elapsed);
        return (candidatePixels - nextPixels).abs() > precisionErrorTolerance ||
            (candidateVelocity - nextVelocity).abs() > precisionErrorTolerance ||
            candidate.isDone(elapsed) != nextDone;
      });
      var restarted = false;
      double? boundary = _phases[_phase].end;
      while (boundary != null &&
          (nextPixels - boundary) * (boundary - _segmentStartPixels).sign >= 0.0) {
        final ({double time, double velocity}) state = _boundaryState(boundary, nextTime);
        _moveTo(boundary);
        if (_recovering) {
          _innerPixels = clampDouble(_innerPixels, inner.minScrollExtent, inner.maxScrollExtent);
          _pixels = _outerPixels + _innerPixels - inner.minScrollExtent;
          _time = state.time;
          _velocity = state.velocity;
          if (_velocity.abs() < inner.physics.toleranceFor(inner).velocity) {
            // ScrollSpringSimulation can snap to its end with a tiny residual
            // velocity. It has settled, not arrived at a new fling phase.
            _stopBody();
            return;
          }
          _buildPhases();
          if (_waitingForOuter) {
            return;
          }
          _startSegment();
          restarted = true;
          break;
        }
        if (_phases[_phase].outer) {
          _outerPixels = _phases[_phase + 1].bodyOuter!;
          _outerArrival = state;
        } else {
          // A reverse body-to-header handoff reaches the exact minimum even
          // when the last fraction of a pixel rounded away in combined space.
          _innerPixels = innerMetrics.minScrollExtent;
          _bodyArrival = state;
          if (_holdBeforeOuter) {
            _time = state.time;
            _velocity = state.velocity;
            _pixels = boundary;
            _phase += 1;
            _waitingForOuter = true;
            return;
          }
        }
        final Simulation? continuing = _coherentSegments.remove(_phase + 1);
        if (continuing != null) {
          // Continue the incoming trajectory only while its sampled position,
          // velocity and completion agree. Its future behavior is authoritative;
          // equivalence is not inferred from the physics type or configuration.
          _phase += 1;
          _segment = continuing;
          boundary = _phases[_phase].end;
        } else {
          _time = state.time;
          _velocity = state.velocity;
          _pixels = boundary;
          _phase += 1;
          _startSegment();
          restarted = true;
          break;
        }
      }
      if (!restarted) {
        _time = nextTime;
        _moveTo(nextPixels);
        // Snapping physics can reverse direction and cross the header bound
        // opposite the handoff. Stop there without flinging the body.
        if (_phases[_phase].outer &&
            !_independentOuter &&
            (_outerPixels - outerOffset).abs() > precisionErrorTolerance) {
          _outerPixels = outerOffset;
          _pixels = _outerPixels + (_innerPixels - innerMetrics.minScrollExtent);
          _velocity = 0.0;
          _done = true;
          return;
        }
        _velocity = nextVelocity;
        _done = _segment!.isDone(elapsed);
      }
    }
  }

  ({double time, double velocity}) _boundaryState(double boundary, double endTime) {
    double low = _time - _segmentEpoch;
    double high = endTime - _segmentEpoch;
    final double direction = (boundary - _segmentStartPixels).sign;
    Simulation probe() =>
        _createSegment(_phase, pixels: _segmentStartPixels, velocity: _segmentStartVelocity)!;

    // Bound both work and allocations even after a long frame. Reusing the live
    // segment here would query times earlier than its latest frame sample.
    const divisions = 128;
    final Simulation coarse = probe();
    final start = low;
    final double width = high - low;
    for (var step = 1; step <= divisions; step += 1) {
      final double time = step == divisions ? high : start + width * step / divisions;
      if ((coarse.x(time) - boundary) * direction >= 0.0) {
        high = time;
        break;
      }
      low = time;
    }

    final Simulation fine = probe();
    var lowerTime = low;
    double lowerPixels = fine.x(low);
    double lowerVelocity = fine.dx(low);
    if (high == low || (lowerPixels - boundary) * direction >= 0.0) {
      return (time: _segmentEpoch + low, velocity: lowerVelocity);
    }
    for (var step = 1; step <= divisions; step += 1) {
      final double time = step == divisions ? high : low + (high - low) * step / divisions;
      final double pixels = fine.x(time);
      final double velocity = fine.dx(time);
      if ((pixels - boundary) * direction >= 0.0 || step == divisions) {
        final double fraction = pixels == lowerPixels
            ? 1.0
            : clampDouble((boundary - lowerPixels) / (pixels - lowerPixels), 0.0, 1.0);
        // The fine probe has reached the upper endpoint. Interpolate its saved
        // samples instead of asking it for dx at an earlier, interpolated time.
        return (
          time: _segmentEpoch + lowerTime + (time - lowerTime) * fraction,
          velocity: lowerVelocity + (velocity - lowerVelocity) * fraction,
        );
      }
      lowerTime = time;
      lowerPixels = pixels;
      lowerVelocity = velocity;
    }
    throw StateError('The final boundary sample must return a result.');
  }

  double get outerOffset {
    return clampDouble(_outerPixels, outerMetrics.minScrollExtent, outerMetrics.maxScrollExtent);
  }

  double get innerOffset => _innerPixels;

  @override
  double x(double time) {
    _advance(time);
    return _pixels;
  }

  @override
  double dx(double time) {
    _advance(time);
    return _velocity;
  }

  @override
  bool isDone(double time) {
    _advance(time);
    return _done;
  }
}

/// Applies the header or body component of a shared single-body trajectory.
///
/// Both activities retain their animation clocks when their positions absorb
/// replacements. The header may become idle before the body; ending it locally
/// must not cancel the body's activity. A stationary header during recovery
/// also must not block pointer input intended to interrupt the body.
class _NestedCoordinatedBallisticActivity extends BallisticScrollActivity {
  _NestedCoordinatedBallisticActivity(
    this.coordinator,
    _NestedScrollPosition position,
    this.simulation,
    this.isOuter,
  ) : super(position, simulation, position.vsync, position.shouldIgnorePointer);

  final _NestedScrollCoordinator coordinator;
  final _NestedCoordinatedSimulation simulation;
  final bool isOuter;

  @override
  double get velocity =>
      simulation._phases[simulation._phase].outer == isOuter ? super.velocity : 0.0;

  @override
  bool get shouldIgnorePointer => !(isOuter && simulation._recovering) && super.shouldIgnorePointer;

  @override
  bool applyMoveTo(double value) {
    final double target = isOuter ? simulation.outerOffset : simulation.innerOffset;
    final bool applied = super.applyMoveTo(target);
    final position = delegate as _NestedScrollPosition;
    // Offset listeners may synchronously replace this activity.
    if (!position._isCurrentActivity(this)) {
      return true;
    }
    position.context.setIgnorePointer(shouldIgnorePointer);
    if (applied && isOuter && simulation.outerFinished) {
      // End this position's activity without cancelling the body's fling.
      position.beginActivity(IdleScrollActivity(position));
      return true;
    }
    return applied &&
        !(isOuter &&
            simulation._independentOuter &&
            (target - value).abs() > precisionErrorTolerance);
  }

  @override
  void resetActivity() {
    coordinator.goBallistic(simulation._velocity);
  }

  @override
  void applyNewDimensions() {
    if (!simulation.tryUpdateDimensions()) {
      coordinator.goBallistic(simulation._velocity);
    }
  }
}

/// Handle to provide to a [SliverOverlapAbsorber], a [SliverOverlapInjector],
/// and an [NestedScrollViewViewport], to shift overlap in a [NestedScrollView].
///
/// A particular [SliverOverlapAbsorberHandle] can only be assigned to a single
/// [SliverOverlapAbsorber] at a time. It can also be (and normally is) assigned
/// to one or more [SliverOverlapInjector]s, which must be later descendants of
/// the same [NestedScrollViewViewport] as the [SliverOverlapAbsorber]. The
/// [SliverOverlapAbsorber] must be a direct descendant of the
/// [NestedScrollViewViewport], taking part in the same sliver layout. (The
/// [SliverOverlapInjector] can be a descendant that takes part in a nested
/// scroll view's sliver layout.)
///
/// Whenever the [NestedScrollViewViewport] is marked dirty for layout, it will
/// cause its assigned [SliverOverlapAbsorberHandle] to fire notifications. It
/// is the responsibility of the [SliverOverlapInjector]s (and any other
/// clients) to mark themselves dirty when this happens, in case the geometry
/// subsequently changes during layout.
///
/// See also:
///
///  * [NestedScrollView], which uses a [NestedScrollViewViewport] and a
///    [SliverOverlapAbsorber] to align its children, and which shows sample
///    usage for this class.
class SliverOverlapAbsorberHandle extends ChangeNotifier {
  /// Creates a [SliverOverlapAbsorberHandle].
  SliverOverlapAbsorberHandle() {
    if (kFlutterMemoryAllocationsEnabled) {
      ChangeNotifier.maybeDispatchObjectCreation(this);
    }
  }

  // Incremented when a RenderSliverOverlapAbsorber takes ownership of this
  // object, decremented when it releases it. This allows us to find cases where
  // the same handle is being passed to two render objects.
  int _writers = 0;

  /// The current amount of overlap being absorbed by the
  /// [SliverOverlapAbsorber].
  ///
  /// This corresponds to the [SliverGeometry.layoutExtent] of the child of the
  /// [SliverOverlapAbsorber].
  ///
  /// This is updated during the layout of the [SliverOverlapAbsorber]. It
  /// should not change at any other time. No notifications are sent when it
  /// changes; clients (e.g. [SliverOverlapInjector]s) are responsible for
  /// marking themselves dirty whenever this object sends notifications, which
  /// happens any time the [SliverOverlapAbsorber] might subsequently change the
  /// value during that layout.
  double? get layoutExtent => _layoutExtent;
  double? _layoutExtent;

  /// The total scroll extent of the gap being absorbed by the
  /// [SliverOverlapAbsorber].
  ///
  /// This corresponds to the [SliverGeometry.scrollExtent] of the child of the
  /// [SliverOverlapAbsorber].
  ///
  /// This is updated during the layout of the [SliverOverlapAbsorber]. It
  /// should not change at any other time. No notifications are sent when it
  /// changes; clients (e.g. [SliverOverlapInjector]s) are responsible for
  /// marking themselves dirty whenever this object sends notifications, which
  /// happens any time the [SliverOverlapAbsorber] might subsequently change the
  /// value during that layout.
  double? get scrollExtent => _scrollExtent;
  double? _scrollExtent;

  void _setExtents(double? layoutValue, double? scrollValue) {
    assert(
      _writers == 1,
      'Multiple RenderSliverOverlapAbsorbers have been provided the same SliverOverlapAbsorberHandle.',
    );
    _layoutExtent = layoutValue;
    _scrollExtent = scrollValue;
  }

  void _markNeedsLayout() => notifyListeners();

  @override
  String toString() {
    final String? extra = switch (_writers) {
      0 => ', orphan',
      1 => null, // normal case
      _ => ', $_writers WRITERS ASSIGNED',
    };
    return '${objectRuntimeType(this, 'SliverOverlapAbsorberHandle')}($layoutExtent$extra)';
  }
}

/// A sliver that wraps another, forcing its layout extent to be treated as
/// overlap.
///
/// The difference between the overlap requested by the child `sliver` and the
/// overlap reported by this widget, called the _absorbed overlap_, is reported
/// to the [SliverOverlapAbsorberHandle], which is typically passed to a
/// [SliverOverlapInjector].
///
/// See also:
///
///  * [NestedScrollView], whose documentation has sample code showing how to
///    use this widget.
class SliverOverlapAbsorber extends SingleChildRenderObjectWidget {
  /// Creates a sliver that absorbs overlap and reports it to a
  /// [SliverOverlapAbsorberHandle].
  const SliverOverlapAbsorber({super.key, required this.handle, Widget? sliver})
    : super(child: sliver);

  /// The object in which the absorbed overlap is recorded.
  ///
  /// A particular [SliverOverlapAbsorberHandle] can only be assigned to a
  /// single [SliverOverlapAbsorber] at a time.
  final SliverOverlapAbsorberHandle handle;

  @override
  RenderSliverOverlapAbsorber createRenderObject(BuildContext context) {
    return RenderSliverOverlapAbsorber(handle: handle);
  }

  @override
  void updateRenderObject(BuildContext context, RenderSliverOverlapAbsorber renderObject) {
    renderObject.handle = handle;
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<SliverOverlapAbsorberHandle>('handle', handle));
  }
}

/// A sliver that wraps another, forcing its layout extent to be treated as
/// overlap.
///
/// The difference between the overlap requested by the child `sliver` and the
/// overlap reported by this widget, called the _absorbed overlap_, is reported
/// to the [SliverOverlapAbsorberHandle], which is typically passed to a
/// [RenderSliverOverlapInjector].
class RenderSliverOverlapAbsorber extends RenderSliver
    with RenderObjectWithChildMixin<RenderSliver> {
  /// Create a sliver that absorbs overlap and reports it to a
  /// [SliverOverlapAbsorberHandle].
  ///
  /// The [sliver] must be a [RenderSliver].
  RenderSliverOverlapAbsorber({required this._handle, RenderSliver? sliver}) {
    child = sliver;
  }

  /// The object in which the absorbed overlap is recorded.
  ///
  /// A particular [SliverOverlapAbsorberHandle] can only be assigned to a
  /// single [RenderSliverOverlapAbsorber] at a time.
  SliverOverlapAbsorberHandle get handle => _handle;
  SliverOverlapAbsorberHandle _handle;
  set handle(SliverOverlapAbsorberHandle value) {
    if (handle == value) {
      return;
    }
    if (attached) {
      handle._writers -= 1;
      value._writers += 1;
      value._setExtents(handle.layoutExtent, handle.scrollExtent);
    }
    _handle = value;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    handle._writers += 1;
  }

  @override
  void detach() {
    handle._writers -= 1;
    super.detach();
  }

  @override
  void performLayout() {
    assert(
      handle._writers == 1,
      'A SliverOverlapAbsorberHandle cannot be passed to multiple RenderSliverOverlapAbsorber objects at the same time.',
    );
    if (child == null) {
      geometry = SliverGeometry.zero;
      return;
    }
    child!.layout(constraints, parentUsesSize: true);
    final SliverGeometry childLayoutGeometry = child!.geometry!;
    geometry = childLayoutGeometry.copyWith(
      scrollExtent:
          childLayoutGeometry.scrollExtent - childLayoutGeometry.maxScrollObstructionExtent,
      layoutExtent: math.max(
        0,
        childLayoutGeometry.paintExtent - childLayoutGeometry.maxScrollObstructionExtent,
      ),
    );
    handle._setExtents(
      childLayoutGeometry.maxScrollObstructionExtent,
      childLayoutGeometry.maxScrollObstructionExtent,
    );
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    // child is always at our origin
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    if (child != null) {
      return child!.hitTest(
        result,
        mainAxisPosition: mainAxisPosition,
        crossAxisPosition: crossAxisPosition,
      );
    }
    return false;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) {
      context.paintChild(child!, offset);
    }
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<SliverOverlapAbsorberHandle>('handle', handle));
  }
}

/// A sliver that has a sliver geometry based on the values stored in a
/// [SliverOverlapAbsorberHandle].
///
/// The [SliverOverlapAbsorber] must be an earlier descendant of a common
/// ancestor [Viewport], so that it will always be laid out before the
/// [SliverOverlapInjector] during a particular frame.
///
/// See also:
///
///  * [NestedScrollView], which uses a [SliverOverlapAbsorber] to align its
///    children, and which shows sample usage for this class.
class SliverOverlapInjector extends SingleChildRenderObjectWidget {
  /// Creates a sliver that is as tall as the value of the given [handle]'s
  /// layout extent.
  const SliverOverlapInjector({super.key, required this.handle, Widget? sliver})
    : super(child: sliver);

  /// The handle to the [SliverOverlapAbsorber] that is feeding this injector.
  ///
  /// This should be a handle owned by a [SliverOverlapAbsorber] and a
  /// [NestedScrollViewViewport].
  final SliverOverlapAbsorberHandle handle;

  @override
  RenderSliverOverlapInjector createRenderObject(BuildContext context) {
    return RenderSliverOverlapInjector(handle: handle);
  }

  @override
  void updateRenderObject(BuildContext context, RenderSliverOverlapInjector renderObject) {
    renderObject.handle = handle;
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<SliverOverlapAbsorberHandle>('handle', handle));
  }
}

/// A sliver that has a sliver geometry based on the values stored in a
/// [SliverOverlapAbsorberHandle].
///
/// The [RenderSliverOverlapAbsorber] must be an earlier descendant of a common
/// ancestor [RenderViewport] (probably a [RenderNestedScrollViewViewport]), so
/// that it will always be laid out before the [RenderSliverOverlapInjector]
/// during a particular frame.
class RenderSliverOverlapInjector extends RenderSliver {
  /// Creates a sliver that is as tall as the value of the given [_handle]'s extent.
  RenderSliverOverlapInjector({required this._handle});

  double? _currentLayoutExtent;
  double? _currentMaxExtent;

  /// The object that specifies how wide to make the gap injected by this render
  /// object.
  ///
  /// This should be a handle owned by a [RenderSliverOverlapAbsorber] and a
  /// [RenderNestedScrollViewViewport].
  SliverOverlapAbsorberHandle get handle => _handle;
  SliverOverlapAbsorberHandle _handle;
  set handle(SliverOverlapAbsorberHandle value) {
    if (handle == value) {
      return;
    }
    if (attached) {
      handle.removeListener(markNeedsLayout);
    }
    _handle = value;
    if (attached) {
      handle.addListener(markNeedsLayout);
      if (handle.layoutExtent != _currentLayoutExtent || handle.scrollExtent != _currentMaxExtent) {
        markNeedsLayout();
      }
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    handle.addListener(markNeedsLayout);
    if (handle.layoutExtent != _currentLayoutExtent || handle.scrollExtent != _currentMaxExtent) {
      markNeedsLayout();
    }
  }

  @override
  void detach() {
    handle.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void performLayout() {
    _currentLayoutExtent = handle.layoutExtent;
    _currentMaxExtent = handle.layoutExtent;
    assert(
      _currentLayoutExtent != null && _currentMaxExtent != null,
      'SliverOverlapInjector has found no absorbed extent to inject.\n '
      'The SliverOverlapAbsorber must be an earlier descendant of a common '
      'ancestor Viewport, so that it will always be laid out before the '
      'SliverOverlapInjector during a particular frame.\n '
      'The SliverOverlapAbsorber is typically contained in the list of slivers '
      'provided by NestedScrollView.headerSliverBuilder.\n',
    );
    final double clampedPaintExtent = math.min(
      _currentLayoutExtent!,
      constraints.remainingPaintExtent,
    );
    final double clampedLayoutExtent = math.min(
      _currentLayoutExtent! - constraints.scrollOffset,
      constraints.remainingPaintExtent,
    );
    geometry = SliverGeometry(
      scrollExtent: _currentLayoutExtent!,
      paintExtent: math.max(0.0, clampedPaintExtent),
      layoutExtent: math.max(0.0, clampedLayoutExtent),
      maxPaintExtent: _currentMaxExtent!,
    );
  }

  @override
  void debugPaint(PaintingContext context, Offset offset) {
    assert(() {
      if (debugPaintSizeEnabled) {
        final paint = Paint()
          ..color = const Color(0xFFCC9933)
          ..strokeWidth = 3.0
          ..style = PaintingStyle.stroke;
        Offset start, end, delta;
        switch (constraints.axis) {
          case Axis.vertical:
            final double x = offset.dx + constraints.crossAxisExtent / 2.0;
            start = Offset(x, offset.dy);
            end = Offset(x, offset.dy + geometry!.paintExtent);
            delta = Offset(constraints.crossAxisExtent / 5.0, 0.0);
          case Axis.horizontal:
            final double y = offset.dy + constraints.crossAxisExtent / 2.0;
            start = Offset(offset.dx, y);
            end = Offset(offset.dy + geometry!.paintExtent, y);
            delta = Offset(0.0, constraints.crossAxisExtent / 5.0);
        }
        for (var index = -2; index <= 2; index += 1) {
          paintZigZag(
            context.canvas,
            paint,
            start - delta * index.toDouble(),
            end - delta * index.toDouble(),
            10,
            10.0,
          );
        }
      }
      return true;
    }());
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<SliverOverlapAbsorberHandle>('handle', handle));
  }
}

/// The [Viewport] variant used by [NestedScrollView].
///
/// This viewport takes a [SliverOverlapAbsorberHandle] and notifies it any time
/// the viewport needs to recompute its layout (e.g. when it is scrolled).
class NestedScrollViewViewport extends Viewport {
  /// Creates a variant of [Viewport] that has a [SliverOverlapAbsorberHandle].
  NestedScrollViewViewport({
    super.key,
    super.axisDirection,
    super.crossAxisDirection,
    super.anchor,
    required super.offset,
    super.center,
    super.slivers,
    required this.handle,
    super.clipBehavior,
  });

  /// The handle to the [SliverOverlapAbsorber] that is feeding this injector.
  final SliverOverlapAbsorberHandle handle;

  @override
  RenderNestedScrollViewViewport createRenderObject(BuildContext context) {
    return RenderNestedScrollViewViewport(
      axisDirection: axisDirection,
      crossAxisDirection:
          crossAxisDirection ?? Viewport.getDefaultCrossAxisDirection(context, axisDirection),
      anchor: anchor,
      offset: offset,
      handle: handle,
      clipBehavior: clipBehavior,
    );
  }

  @override
  void updateRenderObject(BuildContext context, RenderNestedScrollViewViewport renderObject) {
    renderObject
      ..axisDirection = axisDirection
      ..crossAxisDirection =
          crossAxisDirection ?? Viewport.getDefaultCrossAxisDirection(context, axisDirection)
      ..anchor = anchor
      ..offset = offset
      ..handle = handle
      ..clipBehavior = clipBehavior;
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<SliverOverlapAbsorberHandle>('handle', handle));
  }
}

/// The [RenderViewport] variant used by [NestedScrollView].
///
/// This viewport takes a [SliverOverlapAbsorberHandle] and notifies it any time
/// the viewport needs to recompute its layout (e.g. when it is scrolled).
class RenderNestedScrollViewViewport extends RenderViewport {
  /// Create a variant of [RenderViewport] that has a
  /// [SliverOverlapAbsorberHandle].
  RenderNestedScrollViewViewport({
    super.axisDirection,
    required super.crossAxisDirection,
    required super.offset,
    super.anchor,
    super.children,
    super.center,
    required this._handle,
    super.clipBehavior,
  });

  /// The object to notify when [markNeedsLayout] is called.
  SliverOverlapAbsorberHandle get handle => _handle;
  SliverOverlapAbsorberHandle _handle;

  /// Setting this will trigger notifications on the new object.
  set handle(SliverOverlapAbsorberHandle value) {
    if (handle == value) {
      return;
    }
    _handle = value;
    handle._markNeedsLayout();
  }

  @override
  void markNeedsLayout() {
    handle._markNeedsLayout();
    super.markNeedsLayout();
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<SliverOverlapAbsorberHandle>('handle', handle));
  }
}
