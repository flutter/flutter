// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';

import 'multi_view_testing.dart';

// The test binding reuses the root [View] [State] across tests, so view-focus
// and app-lifecycle flags can leak from earlier tests in the same shard.
void _resetViewFocusAndLifecycle(WidgetTester tester) {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.platformDispatcher.notifyViewFocusChanged(
    ViewFocusEvent(
      viewId: tester.view.viewId,
      state: ViewFocusState.focused,
      direction: ViewFocusDirection.undefined,
    ),
  );
}

void _sendViewFocusEvent(WidgetTester tester, ViewFocusState state) {
  tester.platformDispatcher.notifyViewFocusChanged(
    ViewFocusEvent(
      viewId: tester.view.viewId,
      state: state,
      direction: ViewFocusDirection.undefined,
    ),
  );
}

void main() {
  const green = Color(0xff00ff00);

  testWidgets('Widgets running with runApp can find View', (WidgetTester tester) async {
    FlutterView? viewOf;
    FlutterView? viewMaybeOf;

    runApp(
      Builder(
        builder: (BuildContext context) {
          viewOf = View.of(context);
          viewMaybeOf = View.maybeOf(context);
          return Container();
        },
      ),
    );

    expect(viewOf, isNotNull);
    expect(viewOf, isA<FlutterView>());
    expect(viewMaybeOf, isNotNull);
    expect(viewMaybeOf, isA<FlutterView>());
  });

  testWidgets('Widgets running with pumpWidget can find View', (WidgetTester tester) async {
    FlutterView? view;
    FlutterView? viewMaybeOf;

    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          view = View.of(context);
          viewMaybeOf = View.maybeOf(context);
          return Container();
        },
      ),
    );

    expect(view, isNotNull);
    expect(view, isA<FlutterView>());
    expect(viewMaybeOf, isNotNull);
    expect(viewMaybeOf, isA<FlutterView>());
  });

  testWidgets('cannot find View behind a LookupBoundary', (WidgetTester tester) async {
    await tester.pumpWidget(LookupBoundary(child: Container()));

    final BuildContext context = tester.element(find.byType(Container));

    expect(View.maybeOf(context), isNull);
    expect(
      () => View.of(context),
      throwsA(
        isA<FlutterError>().having(
          (FlutterError error) => error.message,
          'message',
          contains(
            'The context provided to View.of() does have a View widget ancestor, but it is hidden by a LookupBoundary.',
          ),
        ),
      ),
    );
  });

  testWidgets('child of view finds view, parentPipelineOwner, mediaQuery', (
    WidgetTester tester,
  ) async {
    FlutterView? outsideView;
    FlutterView? insideView;
    PipelineOwner? outsideParent;
    PipelineOwner? insideParent;

    await tester.pumpWidget(
      wrapWithView: false,
      Builder(
        builder: (BuildContext context) {
          outsideView = View.maybeOf(context);
          outsideParent = View.pipelineOwnerOf(context);
          return View(
            view: tester.view,
            child: Builder(
              builder: (BuildContext context) {
                insideView = View.maybeOf(context);
                insideParent = View.pipelineOwnerOf(context);
                return const SizedBox();
              },
            ),
          );
        },
      ),
    );
    expect(outsideView, isNull);
    expect(insideView, equals(tester.view));

    expect(outsideParent, isNotNull);
    expect(insideParent, isNotNull);
    expect(outsideParent, isNot(equals(insideParent)));

    expect(outsideParent, tester.binding.rootPipelineOwner);
    expect(insideParent, equals(tester.renderObject(find.byType(SizedBox)).owner));

    final pipelineOwners = <PipelineOwner>[];
    tester.binding.rootPipelineOwner.visitChildren((PipelineOwner child) {
      pipelineOwners.add(child);
    });
    expect(pipelineOwners.single, equals(insideParent));
  });

  testWidgets('cannot have multiple views with same FlutterView', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrapWithView: false,
      ViewCollection(
        views: <Widget>[
          View(view: tester.view, child: const SizedBox()),
          View(view: tester.view, child: const SizedBox()),
        ],
      ),
    );

    expect(
      tester.takeException(),
      isFlutterError.having(
        (FlutterError e) => e.message,
        'message',
        contains('Multiple widgets used the same GlobalKey'),
      ),
    );
  });

  testWidgets('ViewCollection may start with zero views', (WidgetTester tester) async {
    expect(() => const ViewCollection(views: <Widget>[]), returnsNormally);
  });

  testWidgets('ViewAnchor.child does not see surrounding view', (WidgetTester tester) async {
    FlutterView? inside;
    FlutterView? outside;
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          outside = View.maybeOf(context);
          return ViewAnchor(
            view: Builder(
              builder: (BuildContext context) {
                inside = View.maybeOf(context);
                return View(view: FakeView(tester.view), child: const SizedBox());
              },
            ),
            child: const SizedBox(),
          );
        },
      ),
    );
    expect(inside, isNull);
    expect(outside, isNotNull);
  });

  testWidgets('ViewAnchor layout order', (WidgetTester tester) async {
    Finder findSpyWidget(int label) {
      return find.byWidgetPredicate((Widget w) => w is SpyRenderWidget && w.label == label);
    }

    final log = <String>[];
    await tester.pumpWidget(
      SpyRenderWidget(
        label: 1,
        log: log,
        child: ViewAnchor(
          view: View(
            view: FakeView(tester.view),
            child: SpyRenderWidget(label: 2, log: log),
          ),
          child: SpyRenderWidget(label: 3, log: log),
        ),
      ),
    );
    log.clear();
    tester.renderObject(findSpyWidget(3)).markNeedsLayout();
    tester.renderObject(findSpyWidget(2)).markNeedsLayout();
    tester.renderObject(findSpyWidget(1)).markNeedsLayout();
    await tester.pump();
    expect(log, <String>['layout 1', 'layout 3', 'layout 2']);
  });

  testWidgets('visitChildren of ViewAnchor visits both children', (WidgetTester tester) async {
    await tester.pumpWidget(
      ViewAnchor(
        view: View(
          view: FakeView(tester.view),
          child: const ColoredBox(color: green),
        ),
        child: const SizedBox(),
      ),
    );
    final Element viewAnchorElement = tester.element(
      find.byElementPredicate(
        (Element e) => e.runtimeType.toString() == '_MultiChildComponentElement',
      ),
    );
    final children = <Element>[];
    viewAnchorElement.visitChildren((Element element) {
      children.add(element);
    });
    expect(children, hasLength(2));

    await tester.pumpWidget(const ViewAnchor(child: SizedBox()));
    children.clear();
    viewAnchorElement.visitChildren((Element element) {
      children.add(element);
    });
    expect(children, hasLength(1));
  });

  testWidgets('visitChildren of ViewCollection visits all children', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrapWithView: false,
      ViewCollection(
        views: <Widget>[
          View(view: tester.view, child: const SizedBox()),
          View(view: FakeView(tester.view), child: const SizedBox()),
          View(view: FakeView(tester.view, viewId: 423), child: const SizedBox()),
        ],
      ),
    );
    final Element viewAnchorElement = tester.element(
      find.byElementPredicate(
        (Element e) => e.runtimeType.toString() == '_MultiChildComponentElement',
      ),
    );
    final children = <Element>[];
    viewAnchorElement.visitChildren((Element element) {
      children.add(element);
    });
    expect(children, hasLength(3));

    await tester.pumpWidget(
      wrapWithView: false,
      ViewCollection(
        views: <Widget>[View(view: tester.view, child: const SizedBox())],
      ),
    );
    children.clear();
    viewAnchorElement.visitChildren((Element element) {
      children.add(element);
    });
    expect(children, hasLength(1));
  });

  group('renderObject getter', () {
    testWidgets('ancestors of view see RenderView as renderObject', (WidgetTester tester) async {
      late BuildContext builderContext;
      await tester.pumpWidget(
        wrapWithView: false,
        Builder(
          builder: (BuildContext context) {
            builderContext = context;
            return View(view: tester.view, child: const SizedBox());
          },
        ),
      );

      final RenderObject? renderObject = builderContext.findRenderObject();
      expect(renderObject, isNotNull);
      expect(renderObject, isA<RenderView>());
      expect(renderObject, tester.renderObject(find.byType(View)));
      expect(tester.element(find.byType(Builder)).renderObject, renderObject);
    });

    testWidgets('ancestors of ViewCollection get null for renderObject', (
      WidgetTester tester,
    ) async {
      late BuildContext builderContext;
      await tester.pumpWidget(
        wrapWithView: false,
        Builder(
          builder: (BuildContext context) {
            builderContext = context;
            return ViewCollection(
              views: <Widget>[
                View(view: tester.view, child: const SizedBox()),
                View(view: FakeView(tester.view), child: const SizedBox()),
              ],
            );
          },
        ),
      );

      final RenderObject? renderObject = builderContext.findRenderObject();
      expect(renderObject, isNull);
      expect(tester.element(find.byType(Builder)).renderObject, isNull);
    });

    testWidgets('ancestors of a ViewAnchor see the right RenderObject', (
      WidgetTester tester,
    ) async {
      late BuildContext builderContext;
      await tester.pumpWidget(
        Builder(
          builder: (BuildContext context) {
            builderContext = context;
            return ViewAnchor(
              view: View(
                view: FakeView(tester.view),
                child: const ColoredBox(color: green),
              ),
              child: const SizedBox(),
            );
          },
        ),
      );

      final RenderObject? renderObject = builderContext.findRenderObject();
      expect(renderObject, isNotNull);
      expect(renderObject, isA<RenderConstrainedBox>());
      expect(renderObject, tester.renderObject(find.byType(SizedBox)));
      expect(tester.element(find.byType(Builder)).renderObject, renderObject);
    });
  });

  testWidgets(
    'correctly switches between view configurations',
    experimentalLeakTesting: LeakTesting.settings
        .withIgnoredAll(), // Leaking by design as contains deprecated items.
    (WidgetTester tester) async {
      await tester.pumpWidget(
        wrapWithView: false,
        View(
          view: tester.view,
          deprecatedDoNotUseWillBeRemovedWithoutNoticePipelineOwner: tester.binding.pipelineOwner,
          deprecatedDoNotUseWillBeRemovedWithoutNoticeRenderView: tester.binding.renderView,
          child: const SizedBox(),
        ),
      );
      RenderObject renderView = tester.renderObject(find.byType(View));
      expect(renderView, same(tester.binding.renderView));
      expect(renderView.owner, same(tester.binding.pipelineOwner));
      expect(tester.renderObject(find.byType(SizedBox)).owner, same(tester.binding.pipelineOwner));

      await tester.pumpWidget(
        wrapWithView: false,
        View(view: tester.view, child: const SizedBox()),
      );
      renderView = tester.renderObject(find.byType(View));
      expect(renderView, isNot(same(tester.binding.renderView)));
      expect(renderView.owner, isNot(same(tester.binding.pipelineOwner)));
      expect(
        tester.renderObject(find.byType(SizedBox)).owner,
        isNot(same(tester.binding.pipelineOwner)),
      );

      await tester.pumpWidget(
        wrapWithView: false,
        View(
          view: tester.view,
          deprecatedDoNotUseWillBeRemovedWithoutNoticePipelineOwner: tester.binding.pipelineOwner,
          deprecatedDoNotUseWillBeRemovedWithoutNoticeRenderView: tester.binding.renderView,
          child: const SizedBox(),
        ),
      );
      renderView = tester.renderObject(find.byType(View));
      expect(renderView, same(tester.binding.renderView));
      expect(renderView.owner, same(tester.binding.pipelineOwner));
      expect(tester.renderObject(find.byType(SizedBox)).owner, same(tester.binding.pipelineOwner));

      expect(
        () => View(
          view: tester.view,
          deprecatedDoNotUseWillBeRemovedWithoutNoticePipelineOwner: tester.binding.pipelineOwner,
          child: const SizedBox(),
        ),
        throwsAssertionError,
      );
      expect(
        () => View(
          view: tester.view,
          deprecatedDoNotUseWillBeRemovedWithoutNoticeRenderView: tester.binding.renderView,
          child: const SizedBox(),
        ),
        throwsAssertionError,
      );
      expect(
        () => View(
          view: FakeView(tester.view),
          deprecatedDoNotUseWillBeRemovedWithoutNoticeRenderView: tester.binding.renderView,
          deprecatedDoNotUseWillBeRemovedWithoutNoticePipelineOwner: tester.binding.pipelineOwner,
          child: const SizedBox(),
        ),
        throwsAssertionError,
      );
    },
  );

  testWidgets('attaches itself correctly', (WidgetTester tester) async {
    final Key viewKey = UniqueKey();
    late final PipelineOwner parentPipelineOwner;
    await tester.pumpWidget(
      ViewAnchor(
        view: Builder(
          builder: (BuildContext context) {
            parentPipelineOwner = View.pipelineOwnerOf(context);
            return View(key: viewKey, view: FakeView(tester.view), child: const SizedBox());
          },
        ),
        child: const ColoredBox(color: green),
      ),
    );

    expect(parentPipelineOwner, isNot(RendererBinding.instance.rootPipelineOwner));

    final RenderView rawView = tester.renderObject<RenderView>(find.byKey(viewKey));
    expect(RendererBinding.instance.renderViews, contains(rawView));

    final children = <PipelineOwner>[];
    parentPipelineOwner.visitChildren((PipelineOwner child) {
      children.add(child);
    });
    final PipelineOwner rawViewOwner = rawView.owner!;
    expect(children, contains(rawViewOwner));

    // Remove that View from the tree.
    await tester.pumpWidget(const ViewAnchor(child: ColoredBox(color: green)));

    expect(rawView.owner, isNull);
    expect(RendererBinding.instance.renderViews, isNot(contains(rawView)));
    children.clear();
    parentPipelineOwner.visitChildren((PipelineOwner child) {
      children.add(child);
    });
    expect(children, isNot(contains(rawViewOwner)));
  });

  testWidgets('RenderView does not use size of child if constraints are tight', (
    WidgetTester tester,
  ) async {
    const physicalSize = Size(300, 600);
    final Size logicalSize = physicalSize / tester.view.devicePixelRatio;
    tester.view.physicalConstraints = ViewConstraints.tight(physicalSize);
    await tester.pumpWidget(const Placeholder());

    final RenderView renderView = tester.renderObject<RenderView>(find.byType(View));
    expect(renderView.constraints, BoxConstraints.tight(logicalSize));
    expect(renderView.size, logicalSize);

    final RenderBox child = renderView.child!;
    expect(child.constraints, BoxConstraints.tight(logicalSize));
    expect(child.debugCanParentUseSize, isFalse);
    expect(child.size, logicalSize);
  });

  testWidgets('RenderView sizes itself to child if constraints allow it (unconstrained)', (
    WidgetTester tester,
  ) async {
    const size = Size(300, 600);
    tester.view.physicalConstraints = const ViewConstraints(); // unconstrained
    await tester.pumpWidget(SizedBox.fromSize(size: size));

    final RenderView renderView = tester.renderObject<RenderView>(find.byType(View));
    expect(renderView.constraints, const BoxConstraints());
    expect(renderView.size, size);

    final RenderBox child = renderView.child!;
    expect(child.constraints, const BoxConstraints());
    expect(child.debugCanParentUseSize, isTrue);
    expect(child.size, size);
  });

  testWidgets('RenderView sizes itself to child if constraints allow it (constrained)', (
    WidgetTester tester,
  ) async {
    const size = Size(30, 60);
    const viewConstraints = ViewConstraints(maxWidth: 333, maxHeight: 666);
    final boxConstraints = BoxConstraints.fromViewConstraints(
      viewConstraints / tester.view.devicePixelRatio,
    );
    tester.view.physicalConstraints = viewConstraints;
    await tester.pumpWidget(SizedBox.fromSize(size: size));

    final RenderView renderView = tester.renderObject<RenderView>(find.byType(View));
    expect(renderView.constraints, boxConstraints);
    expect(renderView.size, size);

    final RenderBox child = renderView.child!;
    expect(child.constraints, boxConstraints);
    expect(child.debugCanParentUseSize, isTrue);
    expect(child.size, size);
  });

  testWidgets('RenderView respects constraints when child wants to be bigger than allowed', (
    WidgetTester tester,
  ) async {
    const size = Size(3000, 6000);
    const viewConstraints = ViewConstraints(maxWidth: 300, maxHeight: 600);
    tester.view.physicalConstraints = viewConstraints;
    await tester.pumpWidget(SizedBox.fromSize(size: size));

    final RenderView renderView = tester.renderObject<RenderView>(find.byType(View));
    expect(renderView.size, const Size(100, 200)); // viewConstraints.biggest / devicePixelRatio

    final RenderBox child = renderView.child!;
    expect(child.debugCanParentUseSize, isTrue);
    expect(child.size, const Size(100, 200));
  });

  testWidgets('ViewFocusEvents cause unfocusing and refocusing', (WidgetTester tester) async {
    late FlutterView view;
    late FocusNode focusNode;
    await tester.pumpWidget(
      Focus(
        child: Builder(
          builder: (BuildContext context) {
            view = View.of(context);
            focusNode = Focus.of(context);
            return Container();
          },
        ),
      ),
    );

    final unfocusEvent = ViewFocusEvent(
      viewId: view.viewId,
      state: ViewFocusState.unfocused,
      direction: ViewFocusDirection.forward,
    );

    final focusEvent = ViewFocusEvent(
      viewId: view.viewId,
      state: ViewFocusState.focused,
      direction: ViewFocusDirection.backward,
    );

    focusNode.requestFocus();
    await tester.pump();

    expect(focusNode.hasPrimaryFocus, isTrue);
    expect(FocusManager.instance.rootScope.hasPrimaryFocus, isFalse);

    tester.platformDispatcher.notifyViewFocusChanged(unfocusEvent);
    await tester.pump();

    expect(focusNode.hasPrimaryFocus, isFalse);
    expect(FocusManager.instance.rootScope.hasPrimaryFocus, isTrue);

    tester.platformDispatcher.notifyViewFocusChanged(focusEvent);
    await tester.pump();

    expect(focusNode.hasPrimaryFocus, isTrue);
    expect(FocusManager.instance.rootScope.hasPrimaryFocus, isFalse);
  });

  testWidgets('View.hasFocusOf tracks ViewFocusEvents', (WidgetTester tester) async {
    late BuildContext viewContext;
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          viewContext = context;
          return const SizedBox.shrink();
        },
      ),
    );
    _resetViewFocusAndLifecycle(tester);
    await tester.pump();
    addTearDown(() => _resetViewFocusAndLifecycle(tester));

    expect(View.hasFocusOf(viewContext), isTrue);
    expect(View.maybeHasFocusOf(viewContext), isTrue);

    tester.platformDispatcher.notifyViewFocusChanged(
      ViewFocusEvent(
        viewId: tester.view.viewId,
        state: ViewFocusState.unfocused,
        direction: ViewFocusDirection.undefined,
      ),
    );
    await tester.pump();
    expect(View.hasFocusOf(viewContext), isFalse);
    expect(View.maybeHasFocusOf(viewContext), isFalse);

    tester.platformDispatcher.notifyViewFocusChanged(
      ViewFocusEvent(
        viewId: tester.view.viewId,
        state: ViewFocusState.focused,
        direction: ViewFocusDirection.undefined,
      ),
    );
    await tester.pump();
    expect(View.hasFocusOf(viewContext), isTrue);
    expect(View.maybeHasFocusOf(viewContext), isTrue);
  });

  testWidgets('View.hasFocusOf becomes false when the app is inactive on desktop', (
    WidgetTester tester,
  ) async {
    late BuildContext viewContext;
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          viewContext = context;
          return const SizedBox.shrink();
        },
      ),
    );
    _resetViewFocusAndLifecycle(tester);
    await tester.pump();
    addTearDown(() => _resetViewFocusAndLifecycle(tester));

    expect(View.hasFocusOf(viewContext), isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(View.hasFocusOf(viewContext), isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(View.hasFocusOf(viewContext), isTrue);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets(
    'View.hasFocusOf ignores app lifecycle on iOS and Android',
    (WidgetTester tester) async {
      late BuildContext viewContext;
      await tester.pumpWidget(
        Builder(
          builder: (BuildContext context) {
            viewContext = context;
            return const SizedBox.shrink();
          },
        ),
      );
      _resetViewFocusAndLifecycle(tester);
      await tester.pump();
      addTearDown(() => _resetViewFocusAndLifecycle(tester));

      expect(View.hasFocusOf(viewContext), isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(View.hasFocusOf(viewContext), isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(View.hasFocusOf(viewContext), isTrue);
    },
    // Web always mirrors lifecycle (same policy as [FocusManager]); this test
    // is about native mobile embedders only.
    skip: kIsWeb, // [intended]
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  // On web, applying a semantics update can move DOM focus, and the engine
  // delivers the resulting ViewFocusEvent synchronously while the frame is
  // still being produced. A paint callback simulates that here.
  testWidgets('View.hasFocusOf tolerates ViewFocusEvents delivered during a frame', (
    WidgetTester tester,
  ) async {
    late BuildContext viewContext;
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          viewContext = context;
          return const SizedBox.shrink();
        },
      ),
    );
    _resetViewFocusAndLifecycle(tester);
    await tester.pump();
    addTearDown(() => _resetViewFocusAndLifecycle(tester));
    expect(View.hasFocusOf(viewContext), isTrue);

    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          viewContext = context;
          return CustomPaint(
            painter: _CallbackPainter(
              onPaint: () => _sendViewFocusEvent(tester, ViewFocusState.unfocused),
            ),
          );
        },
      ),
    );
    expect(tester.takeException(), isNull);
    // The rebuild is deferred until after the frame that delivered the event.
    expect(tester.binding.hasScheduledFrame, isTrue);

    await tester.pump();
    expect(View.hasFocusOf(viewContext), isFalse);
  });

  // On web, disposing a platform view that holds DOM focus moves focus while
  // the framework unmounts elements, when the widget tree is locked.
  testWidgets('View.hasFocusOf tolerates ViewFocusEvents delivered while the tree is locked', (
    WidgetTester tester,
  ) async {
    late BuildContext viewContext;
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          viewContext = context;
          return _DisposeCallback(
            onDispose: () => _sendViewFocusEvent(tester, ViewFocusState.unfocused),
          );
        },
      ),
    );
    _resetViewFocusAndLifecycle(tester);
    await tester.pump();
    addTearDown(() => _resetViewFocusAndLifecycle(tester));
    expect(View.hasFocusOf(viewContext), isTrue);

    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          viewContext = context;
          return const SizedBox.shrink();
        },
      ),
    );
    expect(tester.takeException(), isNull);

    await tester.pump();
    expect(View.hasFocusOf(viewContext), isFalse);
  });

  // A screen reader can move focus straight to a control instead of tabbing
  // into the view. On web that arrives as a SemanticsAction.focus for the
  // control, followed by a focus event for the view with an undefined
  // direction, and the already focused control must survive it.
  // See https://github.com/flutter/flutter/issues/168458
  testWidgets('ViewFocusEvent with an undefined direction keeps the focused child', (
    WidgetTester tester,
  ) async {
    final nodeA = FocusNode(debugLabel: 'a');
    addTearDown(nodeA.dispose);
    final nodeB = FocusNode(debugLabel: 'b');
    addTearDown(nodeB.dispose);

    late FlutterView view;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: <Widget>[
            Focus(focusNode: nodeA, child: const Text('a')),
            Focus(focusNode: nodeB, child: const Text('b')),
            Builder(
              builder: (BuildContext context) {
                view = View.of(context);
                return const SizedBox.shrink();
              },
            ),
          ],
        ),
      ),
    );

    // Focus leaves the view entirely, which parks the focus on the root scope.
    tester.platformDispatcher.notifyViewFocusChanged(
      ViewFocusEvent(
        viewId: view.viewId,
        state: ViewFocusState.unfocused,
        direction: ViewFocusDirection.undefined,
      ),
    );
    await tester.pump();

    expect(FocusManager.instance.rootScope.hasPrimaryFocus, isTrue);

    // The screen reader picks the second control. Both the semantics driven
    // focus request and the view focus event land in the same frame.
    nodeB.requestFocus();
    tester.platformDispatcher.notifyViewFocusChanged(
      ViewFocusEvent(
        viewId: view.viewId,
        state: ViewFocusState.focused,
        direction: ViewFocusDirection.undefined,
      ),
    );
    await tester.pump();

    expect(nodeB.hasPrimaryFocus, isTrue);
    expect(nodeA.hasPrimaryFocus, isFalse);
  });

  testWidgets('ViewFocusEvent with a forward direction moves focus to the first child', (
    WidgetTester tester,
  ) async {
    final nodeA = FocusNode(debugLabel: 'a');
    addTearDown(nodeA.dispose);
    final nodeB = FocusNode(debugLabel: 'b');
    addTearDown(nodeB.dispose);

    late FlutterView view;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: <Widget>[
            Focus(focusNode: nodeA, child: const Text('a')),
            Focus(focusNode: nodeB, child: const Text('b')),
            Builder(
              builder: (BuildContext context) {
                view = View.of(context);
                return const SizedBox.shrink();
              },
            ),
          ],
        ),
      ),
    );

    tester.platformDispatcher.notifyViewFocusChanged(
      ViewFocusEvent(
        viewId: view.viewId,
        state: ViewFocusState.unfocused,
        direction: ViewFocusDirection.undefined,
      ),
    );
    await tester.pump();

    nodeB.requestFocus();
    tester.platformDispatcher.notifyViewFocusChanged(
      ViewFocusEvent(
        viewId: view.viewId,
        state: ViewFocusState.focused,
        direction: ViewFocusDirection.forward,
      ),
    );
    await tester.pump();

    expect(nodeA.hasPrimaryFocus, isTrue);
    expect(nodeB.hasPrimaryFocus, isFalse);
  });

  testWidgets(
    'View notifies engine that a view should have focus when a widget focus change occurs.',
    (WidgetTester tester) async {
      final nodeA = FocusNode(debugLabel: 'a');
      addTearDown(nodeA.dispose);

      FlutterView? view;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.rtl,
          child: Column(
            children: <Widget>[
              Focus(focusNode: nodeA, child: const Text('a')),
              Builder(
                builder: (BuildContext context) {
                  view = View.of(context);
                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
        ),
      );
      var notifyCount = 0;
      void handleFocusChange() {
        notifyCount++;
      }

      tester.binding.focusManager.addListener(handleFocusChange);
      addTearDown(() => tester.binding.focusManager.removeListener(handleFocusChange));
      tester.binding.platformDispatcher.resetFocusedViewTestValues();

      nodeA.requestFocus();
      await tester.pump();
      final List<ViewFocusEvent> events = tester.binding.platformDispatcher.testFocusEvents;
      expect(events.length, equals(1));
      expect(events.last.viewId, equals(view?.viewId));
      expect(events.last.direction, equals(ViewFocusDirection.forward));
      expect(events.last.state, equals(ViewFocusState.focused));
      expect(nodeA.hasPrimaryFocus, isTrue);
      expect(notifyCount, equals(1));
      notifyCount = 0;
    },
  );

  testWidgets('Switching focus between views yields the correct events.', (
    WidgetTester tester,
  ) async {
    final nodeA = FocusNode(debugLabel: 'a');
    addTearDown(nodeA.dispose);

    FlutterView? view;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.rtl,
        child: Column(
          children: <Widget>[
            Focus(focusNode: nodeA, child: const Text('a')),
            Builder(
              builder: (BuildContext context) {
                view = View.of(context);
                return const SizedBox.shrink();
              },
            ),
          ],
        ),
      ),
    );
    var notifyCount = 0;
    void handleFocusChange() {
      notifyCount++;
    }

    tester.binding.focusManager.addListener(handleFocusChange);
    addTearDown(() => tester.binding.focusManager.removeListener(handleFocusChange));
    tester.binding.platformDispatcher.resetFocusedViewTestValues();

    // Focus and make sure engine is notified.
    nodeA.requestFocus();
    await tester.pump();
    List<ViewFocusEvent> events = tester.binding.platformDispatcher.testFocusEvents;
    expect(events.length, equals(1));
    expect(events.last.viewId, equals(view?.viewId));
    expect(events.last.direction, equals(ViewFocusDirection.forward));
    expect(events.last.state, equals(ViewFocusState.focused));
    expect(nodeA.hasPrimaryFocus, isTrue);
    expect(notifyCount, equals(1));
    notifyCount = 0;
    tester.binding.platformDispatcher.resetFocusedViewTestValues();

    // Unfocus all views.
    tester.platformDispatcher.notifyViewFocusChanged(
      ViewFocusEvent(
        viewId: view!.viewId,
        state: ViewFocusState.unfocused,
        direction: ViewFocusDirection.forward,
      ),
    );
    await tester.pump();
    expect(nodeA.hasFocus, isFalse);
    expect(tester.binding.platformDispatcher.testFocusEvents, isEmpty);
    expect(notifyCount, equals(1));
    notifyCount = 0;
    tester.binding.platformDispatcher.resetFocusedViewTestValues();

    // Focus another view.
    tester.platformDispatcher.notifyViewFocusChanged(
      const ViewFocusEvent(
        viewId: 100,
        state: ViewFocusState.focused,
        direction: ViewFocusDirection.forward,
      ),
    );

    // Focusing another view should unfocus this node without notifying the
    // engine to unfocus.
    await tester.pump();
    expect(nodeA.hasFocus, isFalse);
    expect(tester.binding.platformDispatcher.testFocusEvents, isEmpty);
    expect(notifyCount, equals(0));
    notifyCount = 0;
    tester.binding.platformDispatcher.resetFocusedViewTestValues();

    // Re-focusing the node should notify the engine that this view is focused.
    nodeA.requestFocus();
    await tester.pump();
    expect(nodeA.hasPrimaryFocus, isTrue);
    events = tester.binding.platformDispatcher.testFocusEvents;
    expect(events.length, equals(1));
    expect(events.last.viewId, equals(view?.viewId));
    expect(events.last.direction, equals(ViewFocusDirection.forward));
    expect(events.last.state, equals(ViewFocusState.focused));
    expect(notifyCount, equals(1));
    notifyCount = 0;
    tester.binding.platformDispatcher.resetFocusedViewTestValues();
  });

  testWidgets('A view does not request focus when a nested child view is focused', (
    WidgetTester tester,
  ) async {
    // Regression test for https://github.com/flutter/flutter/issues/187436.
    // The child view's focus scope is nested under the surrounding view's scope
    // (e.g. a child window rendered through a ViewAnchor). Focusing a node in
    // the child view must not make the surrounding view request native focus,
    // which on Win32 would pull the surrounding window back to the front.
    final childNode = FocusNode(debugLabel: 'child');
    addTearDown(childNode.dispose);

    final childFlutterView = FakeView(tester.view);

    FlutterView? parentView;
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          parentView = View.of(context);
          return ViewAnchor(
            view: View(
              view: childFlutterView,
              child: Focus(focusNode: childNode, child: const SizedBox()),
            ),
            child: const SizedBox(),
          );
        },
      ),
    );
    tester.binding.platformDispatcher.resetFocusedViewTestValues();

    childNode.requestFocus();
    await tester.pump();

    expect(childNode.hasPrimaryFocus, isTrue);
    final List<ViewFocusEvent> events = tester.binding.platformDispatcher.testFocusEvents;
    // Only the child view is asked to take focus; the surrounding view must not
    // request focus.
    expect(
      events.map((ViewFocusEvent event) => event.viewId),
      everyElement(equals(childFlutterView.viewId)),
    );
    expect(events.map((ViewFocusEvent event) => event.viewId), isNot(contains(parentView!.viewId)));
    tester.binding.platformDispatcher.resetFocusedViewTestValues();
  });

  testWidgets(
    'Moving focus from a nested child view to the parent view requests focus for the parent view',
    (WidgetTester tester) async {
      final parentNode = FocusNode(debugLabel: 'parent');
      final childNode = FocusNode(debugLabel: 'child');
      addTearDown(parentNode.dispose);
      addTearDown(childNode.dispose);

      final childFlutterView = FakeView(tester.view);
      final FlutterView parentFlutterView = tester.view;

      await tester.pumpWidget(
        ViewAnchor(
          view: View(
            view: childFlutterView,
            child: Focus(focusNode: childNode, child: const SizedBox()),
          ),
          child: Focus(focusNode: parentNode, child: const SizedBox()),
        ),
      );

      // Focus a node in the nested child view first.
      childNode.requestFocus();
      await tester.pump();
      expect(childNode.hasPrimaryFocus, isTrue);
      tester.binding.platformDispatcher.resetFocusedViewTestValues();

      // Move focus to a node in the parent view: the parent view must be asked to
      // take focus.
      parentNode.requestFocus();
      await tester.pump();
      expect(parentNode.hasPrimaryFocus, isTrue);
      final List<ViewFocusEvent> events = tester.binding.platformDispatcher.testFocusEvents;
      expect(
        events.map((ViewFocusEvent event) => event.viewId),
        contains(parentFlutterView.viewId),
      );
      expect(
        events.map((ViewFocusEvent event) => event.viewId),
        isNot(contains(childFlutterView.viewId)),
      );
      tester.binding.platformDispatcher.resetFocusedViewTestValues();
    },
  );
}

class SpyRenderWidget extends SizedBox {
  const SpyRenderWidget({super.key, required this.label, required this.log, super.child});

  final int label;
  final List<String> log;

  @override
  RenderSpy createRenderObject(BuildContext context) {
    return RenderSpy(additionalConstraints: const BoxConstraints(), label: label, log: log);
  }

  @override
  void updateRenderObject(BuildContext context, RenderSpy renderObject) {
    renderObject
      ..label = label
      ..log = log;
  }
}

class RenderSpy extends RenderConstrainedBox {
  RenderSpy({required super.additionalConstraints, required this.label, required this.log});

  int label;
  List<String> log;

  @override
  void performLayout() {
    log.add('layout $label');
    super.performLayout();
  }
}

class _CallbackPainter extends CustomPainter {
  _CallbackPainter({required this.onPaint});

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_CallbackPainter oldDelegate) => false;
}

class _DisposeCallback extends StatefulWidget {
  const _DisposeCallback({required this.onDispose});

  final VoidCallback onDispose;

  @override
  State<_DisposeCallback> createState() => _DisposeCallbackState();
}

class _DisposeCallbackState extends State<_DisposeCallback> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
