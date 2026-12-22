// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'semantics_tester.dart';

void main() {
  group('BlockSemantics', () {
    testWidgets('hides semantic nodes of siblings', (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);

      await tester.pumpWidget(
        Stack(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            Semantics(label: 'layer#1', textDirection: TextDirection.ltr, child: Container()),
            const BlockSemantics(),
            Semantics(label: 'layer#2', textDirection: TextDirection.ltr, child: Container()),
          ],
        ),
      );

      expect(semantics, isNot(includesNodeWith(label: 'layer#1')));

      await tester.pumpWidget(
        Stack(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            Semantics(label: 'layer#1', textDirection: TextDirection.ltr, child: Container()),
          ],
        ),
      );

      expect(semantics, includesNodeWith(label: 'layer#1'));

      semantics.dispose();
    });

    testWidgets('does not hides semantic nodes of siblings outside the current semantic boundary', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Semantics(label: '#1', child: Container()),
              Semantics(
                label: '#2',
                container: true,
                explicitChildNodes: true,
                child: Stack(
                  children: <Widget>[
                    Semantics(label: 'NOT#2.1', child: Container()),
                    Semantics(
                      label: '#2.2',
                      child: BlockSemantics(
                        child: Semantics(container: true, label: '#2.2.1', child: Container()),
                      ),
                    ),
                    Semantics(label: '#2.3', child: Container()),
                  ],
                ),
              ),
              Semantics(label: '#3', child: Container()),
            ],
          ),
        ),
      );

      expect(semantics, includesNodeWith(label: '#1'));
      expect(semantics, includesNodeWith(label: '#2'));
      expect(semantics, isNot(includesNodeWith(label: 'NOT#2.1')));
      expect(semantics, includesNodeWith(label: '#2.2'));
      expect(semantics, includesNodeWith(label: '#2.2.1'));
      expect(semantics, includesNodeWith(label: '#2.3'));
      expect(semantics, includesNodeWith(label: '#3'));

      semantics.dispose();
    });

    testWidgets('node is semantic boundary and blocking previously painted nodes', (
      WidgetTester tester,
    ) async {
      final semantics = SemanticsTester(tester);
      final GlobalKey stackKey = GlobalKey();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            key: stackKey,
            children: <Widget>[
              Semantics(label: 'NOT#1', child: Container()),
              BoundaryBlockSemantics(
                child: Semantics(label: '#2.1', child: Container()),
              ),
              Semantics(label: '#3', child: Container()),
            ],
          ),
        ),
      );

      expect(semantics, isNot(includesNodeWith(label: 'NOT#1')));
      expect(semantics, includesNodeWith(label: '#2.1'));
      expect(semantics, includesNodeWith(label: '#3'));

      semantics.dispose();
    });

    Widget buildCoveredStack({
      required ValueNotifier<bool> innerBlocking,
      required ValueNotifier<bool> outerBlocking,
      required ValueNotifier<String> overlayLabel,
    }) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: ValueListenableBuilder<bool>(
          valueListenable: outerBlocking,
          builder: (BuildContext context, bool isOuterBlocking, Widget? child) {
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                child!,
                if (isOuterBlocking) const BlockSemantics(child: SizedBox.expand()),
              ],
            );
          },
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Semantics(container: true, label: 'page', child: const SizedBox.expand()),
              Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  ValueListenableBuilder<bool>(
                    valueListenable: innerBlocking,
                    builder: (BuildContext context, bool isInnerBlocking, Widget? child) {
                      return SizedBox.expand(
                        child: isInnerBlocking ? const BlockSemantics() : null,
                      );
                    },
                  ),
                  ValueListenableBuilder<String>(
                    valueListenable: overlayLabel,
                    builder: (BuildContext context, String label, Widget? child) {
                      return Semantics(
                        label: label,
                        child: const SizedBox(width: 100, height: 40),
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    testWidgets(
      'unmounting BlockSemantics while covered by an outer BlockSemantics '
      'does not keep hiding earlier siblings',
      (WidgetTester tester) async {
        final semantics = SemanticsTester(tester);
        final innerBlocking = ValueNotifier<bool>(true);
        addTearDown(innerBlocking.dispose);
        final outerBlocking = ValueNotifier<bool>(false);
        addTearDown(outerBlocking.dispose);
        final overlayLabel = ValueNotifier<String>('open');
        addTearDown(overlayLabel.dispose);

        await tester.pumpWidget(
          buildCoveredStack(
            innerBlocking: innerBlocking,
            outerBlocking: outerBlocking,
            overlayLabel: overlayLabel,
          ),
        );

        expect(semantics, isNot(includesNodeWith(label: 'page')));
        expect(semantics, includesNodeWith(label: 'open'));

        // Dirty the inner overlay stack and cover it with an outer
        // BlockSemantics in the same frame so _getNonBlockedChildren caches
        // _blocksPreviousSibling = true while its parentData stays dirty.
        overlayLabel.value = 'closing';
        outerBlocking.value = true;
        await tester.pump();
        expect(semantics, isNot(includesNodeWith(label: 'page')));
        expect(semantics, isNot(includesNodeWith(label: 'closing')));

        // Unmount the inner BlockSemantics while still covered.
        innerBlocking.value = false;
        await tester.pump();

        // Remove the outer BlockSemantics; the earlier sibling must reappear.
        outerBlocking.value = false;
        await tester.pump();

        expect(semantics, includesNodeWith(label: 'page'));
        expect(semantics, includesNodeWith(label: 'closing'));

        semantics.dispose();
      },
    );

    testWidgets(
      'unmounting an animated BlockSemantics overlay during a route push and pop '
      'restores earlier siblings',
      (WidgetTester tester) async {
        final semantics = SemanticsTester(tester);
        final isOpen = ValueNotifier<bool>(false);
        addTearDown(isOpen.dispose);
        final navigatorKey = GlobalKey<NavigatorState>();

        await tester.pumpWidget(
          WidgetsApp(
            color: const Color(0xFF000000),
            navigatorKey: navigatorKey,
            onGenerateRoute: (RouteSettings settings) => PageRouteBuilder<void>(
              settings: settings,
              pageBuilder:
                  (
                    BuildContext context,
                    Animation<double> animation,
                    Animation<double> secondaryAnimation,
                  ) {
                    return ValueListenableBuilder<bool>(
                      valueListenable: isOpen,
                      builder: (BuildContext context, bool open, Widget? child) {
                        return Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            Semantics(
                              container: true,
                              label: 'page',
                              child: const SizedBox.expand(),
                            ),
                            Stack(
                              fit: StackFit.expand,
                              children: <Widget>[
                                AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 150),
                                  child: open
                                      ? const BlockSemantics(child: SizedBox.expand())
                                      : null,
                                ),
                                Semantics(
                                  label: open ? 'overlay open' : 'overlay closed',
                                  child: const SizedBox(width: 100, height: 40),
                                ),
                              ],
                            ),
                          ],
                        );
                      },
                    );
                  },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(semantics, includesNodeWith(label: 'page'));

        isOpen.value = true;
        await tester.pumpAndSettle();
        expect(semantics, isNot(includesNodeWith(label: 'page')));

        // Close the animated overlay and push an opaque route in the same
        // frame. The exiting BlockSemantics unmounts 150ms later while covered
        // by the pushed route.
        isOpen.value = false;
        navigatorKey.currentState!.push<void>(
          PageRouteBuilder<void>(
            pageBuilder:
                (
                  BuildContext context,
                  Animation<double> animation,
                  Animation<double> secondaryAnimation,
                ) {
                  return Semantics(
                    container: true,
                    label: 'second route',
                    child: const SizedBox.expand(),
                  );
                },
          ),
        );
        await tester.pumpAndSettle();
        expect(semantics, includesNodeWith(label: 'second route'));

        navigatorKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(semantics, includesNodeWith(label: 'page'));
        expect(semantics, includesNodeWith(label: 'overlay closed'));

        semantics.dispose();
      },
    );

    testWidgets(
      'mounting BlockSemantics while covered by an outer BlockSemantics '
      'still blocks earlier siblings when uncovered',
      (WidgetTester tester) async {
        final semantics = SemanticsTester(tester);
        final innerBlocking = ValueNotifier<bool>(false);
        addTearDown(innerBlocking.dispose);
        final outerBlocking = ValueNotifier<bool>(false);
        addTearDown(outerBlocking.dispose);
        final overlayLabel = ValueNotifier<String>('a');
        addTearDown(overlayLabel.dispose);

        await tester.pumpWidget(
          buildCoveredStack(
            innerBlocking: innerBlocking,
            outerBlocking: outerBlocking,
            overlayLabel: overlayLabel,
          ),
        );

        expect(semantics, includesNodeWith(label: 'page'));

        // Dirty the inner overlay stack and cover it with an outer
        // BlockSemantics in the same frame so _getNonBlockedChildren caches
        // _blocksPreviousSibling = false while its parentData stays dirty.
        overlayLabel.value = 'b';
        outerBlocking.value = true;
        await tester.pump();

        // Mount an inner BlockSemantics while still covered.
        innerBlocking.value = true;
        await tester.pump();

        // Remove the outer BlockSemantics; the inner BlockSemantics must block
        // the earlier sibling.
        outerBlocking.value = false;
        await tester.pump();

        expect(semantics, isNot(includesNodeWith(label: 'page')));
        expect(semantics, includesNodeWith(label: 'b'));

        semantics.dispose();
      },
    );

    testWidgets(
      'repeated semantics updates in a branch covered by BlockSemantics '
      'do not keep scheduling root updates',
      (WidgetTester tester) async {
        final semantics = SemanticsTester(tester);
        final blocked = ValueNotifier<bool>(false);
        addTearDown(blocked.dispose);
        final tick = ValueNotifier<int>(0);
        addTearDown(tick.dispose);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: ValueListenableBuilder<bool>(
              valueListenable: blocked,
              builder: (BuildContext context, bool isBlocked, Widget? child) {
                return Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    child!,
                    if (isBlocked) const BlockSemantics(child: SizedBox.expand()),
                  ],
                );
              },
              child: SizedBox.expand(
                child: ValueListenableBuilder<int>(
                  valueListenable: tick,
                  builder: (BuildContext context, int value, Widget? child) {
                    return Semantics(
                      label: 'tick $value',
                      child: const SizedBox(width: 100, height: 40),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        expect(semantics, includesNodeWith(label: 'tick 0'));

        blocked.value = true;
        await tester.pump();
        expect(semantics, isNot(includesNodeWith(label: 'tick 0')));

        final SemanticsOwner semanticsOwner = tester.binding.pipelineOwner.semanticsOwner!;
        var semanticsUpdates = 0;
        void onSemanticsUpdate() {
          semanticsUpdates += 1;
        }

        semanticsOwner.addListener(onSemanticsUpdate);
        addTearDown(() => semanticsOwner.removeListener(onSemanticsUpdate));

        for (var i = 1; i <= 20; i += 1) {
          tick.value = i;
          await tester.pump();
        }

        // At most the first update dirties up to the covering boundary; later
        // updates must short-circuit without scheduling root semantics flushes.
        expect(semanticsUpdates, lessThanOrEqualTo(1));

        // Unblocking restores the latest semantics value.
        blocked.value = false;
        await tester.pump();
        expect(semantics, includesNodeWith(label: 'tick 20'));

        semantics.dispose();
      },
    );
  });
}

class BoundaryBlockSemantics extends SingleChildRenderObjectWidget {
  const BoundaryBlockSemantics({super.key, required Widget super.child});

  @override
  RenderBoundaryBlockSemantics createRenderObject(BuildContext context) =>
      RenderBoundaryBlockSemantics();
}

class RenderBoundaryBlockSemantics extends RenderProxyBox {
  RenderBoundaryBlockSemantics();

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);

    config
      ..isBlockingSemanticsOfPreviouslyPaintedNodes = true
      ..isSemanticBoundary = true;
  }
}
