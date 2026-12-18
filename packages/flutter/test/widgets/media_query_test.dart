// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui'
    show
        Brightness,
        DisplayFeature,
        DisplayFeatureState,
        DisplayFeatureType,
        GestureSettings,
        ViewVerticalBarEdge;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'button_tester.dart';

class _MediaQueryAspectCase {
  const _MediaQueryAspectCase(this.method, this.data);

  final void Function(BuildContext) method;
  final MediaQueryData data;
}

class _MediaQueryAspectVariant extends TestVariant<_MediaQueryAspectCase> {
  _MediaQueryAspectVariant({required this.values});

  @override
  final List<_MediaQueryAspectCase> values;

  static _MediaQueryAspectCase? aspect;

  @override
  String describeValue(_MediaQueryAspectCase value) {
    return value.method.toString();
  }

  @override
  Future<_MediaQueryAspectCase?> setUp(_MediaQueryAspectCase value) async {
    final _MediaQueryAspectCase? oldAspect = aspect;
    aspect = value;
    return oldAspect;
  }

  @override
  Future<void> tearDown(_MediaQueryAspectCase value, _MediaQueryAspectCase? memento) async {
    aspect = memento;
  }
}

void main() {
  testWidgets('MediaQuery does not have a default', (WidgetTester tester) async {
    late final FlutterError error;
    // Cannot use tester.pumpWidget here because it wraps the widget in a View,
    // which introduces a MediaQuery ancestor.
    await tester.pumpWidget(
      wrapWithView: false,
      Builder(
        builder: (BuildContext context) {
          try {
            MediaQuery.of(context);
          } on FlutterError catch (e) {
            error = e;
          }
          return View(view: tester.view, child: const SizedBox());
        },
      ),
    );
    expect(
      error.toStringDeep(),
      startsWith(
        'FlutterError\n'
        '   No MediaQuery widget ancestor found.\n'
        '   Builder widgets require a MediaQuery widget ancestor.\n'
        '   The specific widget that could not find a MediaQuery ancestor\n'
        '   was:\n'
        '     Builder\n'
        '   The ownership chain for the affected widget is: "Builder ←', // Full ownership chain omitted, not relevant for test.
      ),
    );
    expect(
      error.toStringDeep(),
      endsWith(
        '[root]"\n' // End of ownership chain.
        '   No MediaQuery ancestor could be found starting from the context\n'
        '   that was passed to MediaQuery.of(). This can happen because the\n'
        '   context used is not a descendant of a View widget, which\n'
        '   introduces a MediaQuery.\n',
      ),
    );
  });

  testWidgets('MediaQuery.of finds a MediaQueryData when there is one', (
    WidgetTester tester,
  ) async {
    var tested = false;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: Builder(
          builder: (BuildContext context) {
            final MediaQueryData data = MediaQuery.of(context);
            expect(data, isNotNull);
            tested = true;
            return Container();
          },
        ),
      ),
    );
    final dynamic exception = tester.takeException();
    expect(exception, isNull);
    expect(tested, isTrue);
  });

  testWidgets('MediaQuery.maybeOf defaults to null', (WidgetTester tester) async {
    var tested = false;
    // Cannot use tester.pumpWidget here because it wraps the widget in a View,
    // which introduces a MediaQuery ancestor.
    await tester.pumpWidget(
      wrapWithView: false,
      Builder(
        builder: (BuildContext context) {
          final MediaQueryData? data = MediaQuery.maybeOf(context);
          expect(data, isNull);
          tested = true;
          return View(view: tester.view, child: const SizedBox());
        },
      ),
    );
    expect(tested, isTrue);
  });

  testWidgets('MediaQuery.maybeOf finds a MediaQueryData when there is one', (
    WidgetTester tester,
  ) async {
    var tested = false;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: Builder(
          builder: (BuildContext context) {
            final MediaQueryData? data = MediaQuery.maybeOf(context);
            expect(data, isNotNull);
            tested = true;
            return Container();
          },
        ),
      ),
    );
    expect(tested, isTrue);
  });

  testWidgets('MediaQueryData.fromView is sane', (WidgetTester tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
    final data = MediaQueryData.fromView(tester.view);
    expect(data, hasOneLineDescription);
    expect(data.hashCode, equals(data.copyWith().hashCode));
    expect(data.size, equals(tester.view.physicalSize / tester.view.devicePixelRatio));
    expect(data.accessibleNavigation, false);
    expect(data.invertColors, false);
    expect(data.disableAnimations, false);
    expect(data.reduceMotion, false);
    expect(data.boldText, false);
    expect(data.highContrast, false);
    expect(data.onOffSwitchLabels, false);
    expect(data.supportsAnnounce, false);
    expect(data.platformBrightness, Brightness.light);
    expect(data.gestureSettings.touchSlop, null);
    expect(data.displayFeatures, isEmpty);
    expect(data.displayCornerRadii, isNull);
  });

  group('MediaQuery.verticalBarEdgeOf', () {
    VerticalBarEdge? edge;
    VerticalBarEdge? maybeEdge;
    final Widget reader = Builder(
      builder: (BuildContext context) {
        edge = MediaQuery.verticalBarEdgeOf(context);
        maybeEdge = MediaQuery.maybeVerticalBarEdgeOf(context);
        return const SizedBox();
      },
    );

    setUp(() {
      edge = null;
      maybeEdge = null;
    });

    const cases = <(ViewVerticalBarEdge?, TextDirection, VerticalBarEdge?)>[
      (ViewVerticalBarEdge.left, TextDirection.ltr, VerticalBarEdge.leading),
      (ViewVerticalBarEdge.right, TextDirection.ltr, VerticalBarEdge.trailing),
      (ViewVerticalBarEdge.left, TextDirection.rtl, VerticalBarEdge.trailing),
      (ViewVerticalBarEdge.right, TextDirection.rtl, VerticalBarEdge.leading),
      (ViewVerticalBarEdge.none, TextDirection.ltr, VerticalBarEdge.none),
      (ViewVerticalBarEdge.none, TextDirection.rtl, VerticalBarEdge.none),
      (null, TextDirection.ltr, null),
      (null, TextDirection.rtl, null),
    ];
    for (final (
          ViewVerticalBarEdge? viewEdge,
          TextDirection textDirection,
          VerticalBarEdge? expected,
        )
        in cases) {
      testWidgets('is $expected when the view reports $viewEdge in $textDirection', (
        WidgetTester tester,
      ) async {
        addTearDown(tester.view.resetVerticalBarEdge);
        tester.view.verticalBarEdge = viewEdge;

        await tester.pumpWidget(Directionality(textDirection: textDirection, child: reader));

        expect(edge, expected);
        expect(maybeEdge, expected);
      });
    }

    testWidgets('is null for data that does not come from a view', (WidgetTester tester) async {
      addTearDown(tester.view.resetVerticalBarEdge);
      tester.view.verticalBarEdge = ViewVerticalBarEdge.left;
      edge = VerticalBarEdge.none;
      maybeEdge = VerticalBarEdge.none;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(data: const MediaQueryData(), child: reader),
        ),
      );

      expect(edge, isNull);
      expect(maybeEdge, isNull);
    });

    testWidgets('rebuilds when the ambient Directionality changes', (WidgetTester tester) async {
      addTearDown(tester.view.resetVerticalBarEdge);
      tester.view.verticalBarEdge = ViewVerticalBarEdge.right;
      final edges = <VerticalBarEdge?>[];
      final Widget recorder = Builder(
        builder: (BuildContext context) {
          edges.add(MediaQuery.verticalBarEdgeOf(context));
          return const SizedBox();
        },
      );
      TextDirection textDirection = TextDirection.ltr;
      late StateSetter setTextDirectionState;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            setTextDirectionState = setState;
            return Directionality(textDirection: textDirection, child: recorder);
          },
        ),
      );
      expect(edges, <VerticalBarEdge?>[VerticalBarEdge.trailing]);

      setTextDirectionState(() {
        textDirection = TextDirection.rtl;
      });
      await tester.pump();
      expect(edges, <VerticalBarEdge?>[VerticalBarEdge.trailing, VerticalBarEdge.leading]);
    });

    testWidgets('rebuilds when the view edge changes, but not for other metrics', (
      WidgetTester tester,
    ) async {
      addTearDown(tester.view.reset);
      tester.view.verticalBarEdge = ViewVerticalBarEdge.left;
      final edges = <VerticalBarEdge?>[];
      var sizeBuildCount = 0;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: <Widget>[
              Builder(
                builder: (BuildContext context) {
                  edges.add(MediaQuery.verticalBarEdgeOf(context));
                  return const SizedBox();
                },
              ),
              Builder(
                builder: (BuildContext context) {
                  MediaQuery.sizeOf(context);
                  sizeBuildCount++;
                  return const SizedBox();
                },
              ),
            ],
          ),
        ),
      );
      expect(edges, <VerticalBarEdge?>[VerticalBarEdge.leading]);
      expect(sizeBuildCount, 1);

      tester.view.verticalBarEdge = ViewVerticalBarEdge.right;
      await tester.pump();
      expect(edges, <VerticalBarEdge?>[VerticalBarEdge.leading, VerticalBarEdge.trailing]);
      expect(sizeBuildCount, 1);

      tester.view.physicalSize = const Size(1200, 2400);
      await tester.pump();
      expect(edges, <VerticalBarEdge?>[VerticalBarEdge.leading, VerticalBarEdge.trailing]);
      expect(sizeBuildCount, 2);
    });

    testWidgets('is kept when the data is copied', (WidgetTester tester) async {
      addTearDown(tester.view.resetVerticalBarEdge);
      tester.view.verticalBarEdge = ViewVerticalBarEdge.left;
      final copies = <String, Widget Function(BuildContext context, Widget child)>{
        'removePadding': (BuildContext context, Widget child) =>
            MediaQuery.removePadding(context: context, removeLeft: true, child: child),
        'removeViewPadding': (BuildContext context, Widget child) =>
            MediaQuery.removeViewPadding(context: context, removeLeft: true, child: child),
        'removeViewInsets': (BuildContext context, Widget child) =>
            MediaQuery.removeViewInsets(context: context, removeBottom: true, child: child),
        'withNoTextScaling': (BuildContext context, Widget child) =>
            MediaQuery.withNoTextScaling(child: child),
        'withClampedTextScaling': (BuildContext context, Widget child) =>
            MediaQuery.withClampedTextScaling(maxScaleFactor: 1, child: child),
        'applyTextStyleOverrides': (BuildContext context, Widget child) =>
            MediaQuery.applyTextStyleOverrides(
              lineHeightScaleFactorOverride: 2,
              letterSpacingOverride: null,
              wordSpacingOverride: null,
              paragraphSpacingOverride: null,
              child: child,
            ),
        'copyWith': (BuildContext context, Widget child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(padding: EdgeInsets.zero),
          child: child,
        ),
        'applyDisplayCornerRadii': (BuildContext context, Widget child) =>
            MediaQuery(data: MediaQuery.of(context).applyDisplayCornerRadii(null), child: child),
      };

      for (final MapEntry<String, Widget Function(BuildContext, Widget)> copy in copies.entries) {
        edge = null;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (BuildContext context) => copy.value(
                context,
                Builder(
                  builder: (BuildContext context) {
                    edge = MediaQuery.verticalBarEdgeOf(context);
                    return const SizedBox();
                  },
                ),
              ),
            ),
          ),
        );
        expect(edge, VerticalBarEdge.leading, reason: copy.key);
      }
    });

    testWidgets('maybeVerticalBarEdgeOf is null without a MediaQuery', (WidgetTester tester) async {
      var tested = false;
      // Cannot use tester.pumpWidget here because it wraps the widget in a View,
      // which introduces a MediaQuery ancestor.
      await tester.pumpWidget(
        wrapWithView: false,
        Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
            builder: (BuildContext context) {
              expect(MediaQuery.maybeVerticalBarEdgeOf(context), isNull);
              tested = true;
              return View(view: tester.view, child: const SizedBox());
            },
          ),
        ),
      );
      expect(tested, isTrue);
    });

    testWidgets('maybeVerticalBarEdgeOf is null without a Directionality', (
      WidgetTester tester,
    ) async {
      addTearDown(tester.view.resetVerticalBarEdge);
      tester.view.verticalBarEdge = ViewVerticalBarEdge.left;
      var tested = false;
      await tester.pumpWidget(
        Builder(
          builder: (BuildContext context) {
            expect(MediaQuery.maybeVerticalBarEdgeOf(context), isNull);
            tested = true;
            return const SizedBox();
          },
        ),
      );
      expect(tested, isTrue);
    });

    testWidgets('verticalBarEdgeOf requires a Directionality', (WidgetTester tester) async {
      await tester.pumpWidget(
        Builder(
          builder: (BuildContext context) {
            MediaQuery.verticalBarEdgeOf(context);
            return const SizedBox();
          },
        ),
      );
      final Object? exception = tester.takeException();
      expect(exception, isFlutterError);
      expect(
        (exception! as FlutterError).toStringDeep(),
        contains('No Directionality widget found.'),
      );
    });
  });

  testWidgets('MediaQueryData from views that differ only in the vertical bar edge are not equal', (
    WidgetTester tester,
  ) async {
    addTearDown(tester.view.resetVerticalBarEdge);
    const platformData = MediaQueryData();

    tester.view.verticalBarEdge = ViewVerticalBarEdge.left;
    final left = MediaQueryData.fromView(tester.view, platformData: platformData);
    tester.view.verticalBarEdge = ViewVerticalBarEdge.right;
    final right = MediaQueryData.fromView(tester.view, platformData: platformData);

    expect(left, isNot(right));
    expect(left.hashCode, isNot(right.hashCode));
    expect(right, MediaQueryData.fromView(tester.view, platformData: platformData));
    expect(left.toString(), contains('verticalBarEdge: ViewVerticalBarEdge.left'));
  });

  testWidgets('MediaQueryData.fromView uses platformData if provided', (WidgetTester tester) async {
    const platformData = MediaQueryData(
      textScaler: TextScaler.linear(1234),
      platformBrightness: Brightness.dark,
      accessibleNavigation: true,
      invertColors: true,
      disableAnimations: true,
      reduceMotion: true,
      boldText: true,
      highContrast: true,
      onOffSwitchLabels: true,
      supportsAnnounce: true,
      alwaysUse24HourFormat: true,
      navigationMode: NavigationMode.directional,
    );

    final data = MediaQueryData.fromView(tester.view, platformData: platformData);
    expect(data, hasOneLineDescription);
    expect(data.hashCode, data.copyWith().hashCode);
    expect(data.size, tester.view.physicalSize / tester.view.devicePixelRatio);
    expect(data.devicePixelRatio, tester.view.devicePixelRatio);
    expect(data.textScaler, TextScaler.linear(platformData.textScaleFactor));
    expect(data.platformBrightness, platformData.platformBrightness);
    expect(
      data.padding,
      EdgeInsets.fromViewPadding(tester.view.padding, tester.view.devicePixelRatio),
    );
    expect(
      data.viewPadding,
      EdgeInsets.fromViewPadding(tester.view.viewPadding, tester.view.devicePixelRatio),
    );
    expect(
      data.viewInsets,
      EdgeInsets.fromViewPadding(tester.view.viewInsets, tester.view.devicePixelRatio),
    );
    expect(
      data.systemGestureInsets,
      EdgeInsets.fromViewPadding(tester.view.systemGestureInsets, tester.view.devicePixelRatio),
    );
    expect(data.accessibleNavigation, platformData.accessibleNavigation);
    expect(data.invertColors, platformData.invertColors);
    expect(data.disableAnimations, platformData.disableAnimations);
    expect(data.reduceMotion, platformData.reduceMotion);
    expect(data.boldText, platformData.boldText);
    expect(data.highContrast, platformData.highContrast);
    expect(data.onOffSwitchLabels, platformData.onOffSwitchLabels);
    expect(data.supportsAnnounce, platformData.supportsAnnounce);
    expect(data.alwaysUse24HourFormat, platformData.alwaysUse24HourFormat);
    expect(data.navigationMode, platformData.navigationMode);
    expect(data.gestureSettings, DeviceGestureSettings.fromView(tester.view));
    expect(data.displayFeatures, tester.view.displayFeatures);
  });

  testWidgets(
    'MediaQueryData.fromView uses data from platformDispatcher if no platformData is provided',
    (WidgetTester tester) async {
      tester.platformDispatcher
        ..textScaleFactorTestValue = 123
        ..platformBrightnessTestValue = Brightness.dark
        ..accessibilityFeaturesTestValue = FakeAccessibilityFeatures.allOn;
      addTearDown(() => tester.platformDispatcher.clearAllTestValues());

      final data = MediaQueryData.fromView(tester.view);
      expect(data, hasOneLineDescription);
      expect(data.hashCode, data.copyWith().hashCode);
      expect(data.size, tester.view.physicalSize / tester.view.devicePixelRatio);
      expect(data.devicePixelRatio, tester.view.devicePixelRatio);
      expect(data.textScaler, isSystemTextScaler(withScaleFactor: 123));
      expect(data.platformBrightness, tester.platformDispatcher.platformBrightness);
      expect(
        data.padding,
        EdgeInsets.fromViewPadding(tester.view.padding, tester.view.devicePixelRatio),
      );
      expect(
        data.viewPadding,
        EdgeInsets.fromViewPadding(tester.view.viewPadding, tester.view.devicePixelRatio),
      );
      expect(
        data.viewInsets,
        EdgeInsets.fromViewPadding(tester.view.viewInsets, tester.view.devicePixelRatio),
      );
      expect(
        data.systemGestureInsets,
        EdgeInsets.fromViewPadding(tester.view.systemGestureInsets, tester.view.devicePixelRatio),
      );
      expect(
        data.accessibleNavigation,
        tester.platformDispatcher.accessibilityFeatures.accessibleNavigation,
      );
      expect(data.invertColors, tester.platformDispatcher.accessibilityFeatures.invertColors);
      expect(
        data.disableAnimations,
        tester.platformDispatcher.accessibilityFeatures.disableAnimations,
      );
      expect(data.reduceMotion, tester.platformDispatcher.accessibilityFeatures.reduceMotion);
      expect(data.boldText, tester.platformDispatcher.accessibilityFeatures.boldText);
      expect(data.highContrast, tester.platformDispatcher.accessibilityFeatures.highContrast);
      expect(
        data.onOffSwitchLabels,
        tester.platformDispatcher.accessibilityFeatures.onOffSwitchLabels,
      );
      expect(
        data.supportsAnnounce,
        tester.platformDispatcher.accessibilityFeatures.supportsAnnounce,
      );
      expect(data.alwaysUse24HourFormat, tester.platformDispatcher.alwaysUse24HourFormat);
      expect(data.navigationMode, NavigationMode.traditional);
      expect(data.gestureSettings, DeviceGestureSettings.fromView(tester.view));
      expect(data.displayFeatures, tester.view.displayFeatures);
    },
  );

  testWidgets(
    'MediaQuery.fromView injects a new MediaQuery with data from view, preserving platform-specific data',
    (WidgetTester tester) async {
      const platformData = MediaQueryData(
        textScaler: TextScaler.linear(1234),
        platformBrightness: Brightness.dark,
        accessibleNavigation: true,
        invertColors: true,
        disableAnimations: true,
        reduceMotion: true,
        boldText: true,
        highContrast: true,
        onOffSwitchLabels: true,
        supportsAnnounce: true,
        alwaysUse24HourFormat: true,
        navigationMode: NavigationMode.directional,
      );

      late MediaQueryData data;
      await tester.pumpWidget(
        MediaQuery(
          data: platformData,
          child: MediaQuery.fromView(
            view: tester.view,
            child: Builder(
              builder: (BuildContext context) {
                data = MediaQuery.of(context);
                return const Placeholder();
              },
            ),
          ),
        ),
      );

      expect(data, isNot(platformData));
      expect(data.size, tester.view.physicalSize / tester.view.devicePixelRatio);
      expect(data.devicePixelRatio, tester.view.devicePixelRatio);
      expect(data.textScaler, TextScaler.linear(platformData.textScaleFactor));
      expect(data.platformBrightness, platformData.platformBrightness);
      expect(
        data.padding,
        EdgeInsets.fromViewPadding(tester.view.padding, tester.view.devicePixelRatio),
      );
      expect(
        data.viewPadding,
        EdgeInsets.fromViewPadding(tester.view.viewPadding, tester.view.devicePixelRatio),
      );
      expect(
        data.viewInsets,
        EdgeInsets.fromViewPadding(tester.view.viewInsets, tester.view.devicePixelRatio),
      );
      expect(
        data.systemGestureInsets,
        EdgeInsets.fromViewPadding(tester.view.systemGestureInsets, tester.view.devicePixelRatio),
      );
      expect(data.accessibleNavigation, platformData.accessibleNavigation);
      expect(data.invertColors, platformData.invertColors);
      expect(data.disableAnimations, platformData.disableAnimations);
      expect(data.reduceMotion, platformData.reduceMotion);
      expect(data.boldText, platformData.boldText);
      expect(data.highContrast, platformData.highContrast);
      expect(data.onOffSwitchLabels, platformData.onOffSwitchLabels);
      expect(data.supportsAnnounce, platformData.supportsAnnounce);
      expect(data.alwaysUse24HourFormat, platformData.alwaysUse24HourFormat);
      expect(data.navigationMode, platformData.navigationMode);
      expect(data.gestureSettings, DeviceGestureSettings.fromView(tester.view));
      expect(data.displayFeatures, tester.view.displayFeatures);
    },
  );

  testWidgets(
    'MediaQuery.fromView injects a new MediaQuery with data from view when no surrounding MediaQuery exists',
    (WidgetTester tester) async {
      tester.platformDispatcher
        ..textScaleFactorTestValue = 123
        ..platformBrightnessTestValue = Brightness.dark
        ..accessibilityFeaturesTestValue = FakeAccessibilityFeatures.allOn;
      addTearDown(() => tester.platformDispatcher.clearAllTestValues());

      late MediaQueryData data;
      MediaQueryData? outerData;
      await tester.pumpWidget(
        wrapWithView: false,
        Builder(
          builder: (BuildContext context) {
            outerData = MediaQuery.maybeOf(context);
            return MediaQuery.fromView(
              view: tester.view,
              child: Builder(
                builder: (BuildContext context) {
                  data = MediaQuery.of(context);
                  return View(view: tester.view, child: const SizedBox());
                },
              ),
            );
          },
        ),
      );

      expect(outerData, isNull);
      expect(data.size, tester.view.physicalSize / tester.view.devicePixelRatio);
      expect(data.devicePixelRatio, tester.view.devicePixelRatio);
      expect(data.textScaler, isSystemTextScaler(withScaleFactor: 123));
      expect(data.platformBrightness, tester.platformDispatcher.platformBrightness);
      expect(
        data.padding,
        EdgeInsets.fromViewPadding(tester.view.padding, tester.view.devicePixelRatio),
      );
      expect(
        data.viewPadding,
        EdgeInsets.fromViewPadding(tester.view.viewPadding, tester.view.devicePixelRatio),
      );
      expect(
        data.viewInsets,
        EdgeInsets.fromViewPadding(tester.view.viewInsets, tester.view.devicePixelRatio),
      );
      expect(
        data.systemGestureInsets,
        EdgeInsets.fromViewPadding(tester.view.systemGestureInsets, tester.view.devicePixelRatio),
      );
      expect(
        data.accessibleNavigation,
        tester.platformDispatcher.accessibilityFeatures.accessibleNavigation,
      );
      expect(data.invertColors, tester.platformDispatcher.accessibilityFeatures.invertColors);
      expect(
        data.disableAnimations,
        tester.platformDispatcher.accessibilityFeatures.disableAnimations,
      );
      expect(data.reduceMotion, tester.platformDispatcher.accessibilityFeatures.reduceMotion);
      expect(data.boldText, tester.platformDispatcher.accessibilityFeatures.boldText);
      expect(data.highContrast, tester.platformDispatcher.accessibilityFeatures.highContrast);
      expect(
        data.onOffSwitchLabels,
        tester.platformDispatcher.accessibilityFeatures.onOffSwitchLabels,
      );
      expect(
        data.supportsAnnounce,
        tester.platformDispatcher.accessibilityFeatures.supportsAnnounce,
      );
      expect(data.alwaysUse24HourFormat, tester.platformDispatcher.alwaysUse24HourFormat);
      expect(data.navigationMode, NavigationMode.traditional);
      expect(data.gestureSettings, DeviceGestureSettings.fromView(tester.view));
      expect(data.displayFeatures, tester.view.displayFeatures);
    },
  );

  testWidgets('MediaQuery.fromView updates on notifications (no parent data)', (
    WidgetTester tester,
  ) async {
    addTearDown(() => tester.platformDispatcher.clearAllTestValues());
    addTearDown(() => tester.view.reset());

    tester.platformDispatcher
      ..textScaleFactorTestValue = 123
      ..platformBrightnessTestValue = Brightness.dark
      ..accessibilityFeaturesTestValue = FakeAccessibilityFeatures.allOn
      ..alwaysUse24HourFormatTestValue = false;
    tester.view.devicePixelRatio = 44;

    late MediaQueryData data;
    MediaQueryData? outerData;
    var rebuildCount = 0;
    await tester.pumpWidget(
      wrapWithView: false,
      Builder(
        builder: (BuildContext context) {
          outerData = MediaQuery.maybeOf(context);
          return MediaQuery.fromView(
            view: tester.view,
            child: Builder(
              builder: (BuildContext context) {
                rebuildCount++;
                data = MediaQuery.of(context);
                return View(view: tester.view, child: const SizedBox());
              },
            ),
          );
        },
      ),
    );

    expect(outerData, isNull);
    expect(rebuildCount, 1);

    expect(data.textScaler.scale(10), 10 * 123);
    tester.platformDispatcher.textScaleFactorTestValue = 456;
    await tester.pump();
    expect(data.textScaler.scale(10), 10 * 456);
    expect(rebuildCount, 2);

    expect(data.platformBrightness, Brightness.dark);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pump();
    expect(data.platformBrightness, Brightness.light);
    expect(rebuildCount, 3);

    expect(data.accessibleNavigation, true);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
    await tester.pumpAndSettle();
    expect(data.accessibleNavigation, false);
    expect(rebuildCount, 4);

    expect(data.alwaysUse24HourFormat, false);
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = true;
    await tester.pump();
    expect(data.alwaysUse24HourFormat, true);
    expect(rebuildCount, 5);

    expect(data.devicePixelRatio, 44);
    tester.view.devicePixelRatio = 55;
    await tester.pump();
    expect(data.devicePixelRatio, 55);
    expect(rebuildCount, 6);
  });

  testWidgets('MediaQuery.fromView updates on notifications (with parent data)', (
    WidgetTester tester,
  ) async {
    addTearDown(() => tester.platformDispatcher.clearAllTestValues());
    addTearDown(() => tester.view.reset());

    tester.platformDispatcher
      ..textScaleFactorTestValue = 123
      ..platformBrightnessTestValue = Brightness.dark
      ..accessibilityFeaturesTestValue = FakeAccessibilityFeatures.allOn
      ..alwaysUse24HourFormatTestValue = false;
    tester.view.devicePixelRatio = 44;

    late MediaQueryData data;
    var rebuildCount = 0;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          textScaler: TextScaler.linear(44),
          platformBrightness: Brightness.dark,
          accessibleNavigation: true,
          alwaysUse24HourFormat: true,
        ),
        child: MediaQuery.fromView(
          view: tester.view,
          child: Builder(
            builder: (BuildContext context) {
              rebuildCount++;
              data = MediaQuery.of(context);
              return const Placeholder();
            },
          ),
        ),
      ),
    );

    expect(rebuildCount, 1);

    expect(data.textScaler.scale(10), 10 * 44);
    tester.platformDispatcher.textScaleFactorTestValue = 456;
    await tester.pump();
    expect(data.textScaler.scale(10), 10 * 44);
    expect(rebuildCount, 1);

    expect(data.platformBrightness, Brightness.dark);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pump();
    expect(data.platformBrightness, Brightness.dark);
    expect(rebuildCount, 1);

    expect(data.accessibleNavigation, true);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
    await tester.pumpAndSettle();
    expect(data.accessibleNavigation, true);
    expect(rebuildCount, 1);

    expect(data.alwaysUse24HourFormat, true);
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = true;
    await tester.pump();
    expect(data.alwaysUse24HourFormat, true);
    expect(rebuildCount, 1);

    expect(data.devicePixelRatio, 44);
    tester.view.devicePixelRatio = 55;
    await tester.pump();
    expect(data.devicePixelRatio, 55);
    expect(rebuildCount, 2);
  });

  testWidgets('MediaQuery.fromView updates when parent data changes', (WidgetTester tester) async {
    late MediaQueryData data;
    var rebuildCount = 0;
    var textScaler = const TextScaler.linear(55);
    late StateSetter stateSetter;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) {
          stateSetter = setState;
          return MediaQuery(
            data: MediaQueryData(textScaler: textScaler),
            child: MediaQuery.fromView(
              view: tester.view,
              child: Builder(
                builder: (BuildContext context) {
                  rebuildCount++;
                  data = MediaQuery.of(context);
                  return const Placeholder();
                },
              ),
            ),
          );
        },
      ),
    );

    expect(rebuildCount, 1);
    expect(data.textScaler, const TextScaler.linear(55));

    stateSetter(() {
      textScaler = const TextScaler.linear(66);
    });
    await tester.pump();
    expect(data.textScaler, const TextScaler.linear(66));
    expect(rebuildCount, 2);
  });

  testWidgets('MediaQueryData.copyWith defaults to source', (WidgetTester tester) async {
    final data = MediaQueryData.fromView(tester.view);
    final MediaQueryData copied = data.copyWith();
    expect(copied.size, data.size);
    expect(copied.devicePixelRatio, data.devicePixelRatio);
    expect(copied.textScaler, data.textScaler);
    expect(copied.padding, data.padding);
    expect(copied.viewPadding, data.viewPadding);
    expect(copied.viewInsets, data.viewInsets);
    expect(copied.systemGestureInsets, data.systemGestureInsets);
    expect(copied.alwaysUse24HourFormat, data.alwaysUse24HourFormat);
    expect(copied.accessibleNavigation, data.accessibleNavigation);
    expect(copied.invertColors, data.invertColors);
    expect(copied.disableAnimations, data.disableAnimations);
    expect(copied.reduceMotion, data.reduceMotion);
    expect(copied.boldText, data.boldText);
    expect(copied.highContrast, data.highContrast);
    expect(copied.onOffSwitchLabels, data.onOffSwitchLabels);
    expect(copied.supportsAnnounce, data.supportsAnnounce);
    expect(copied.platformBrightness, data.platformBrightness);
    expect(copied.gestureSettings, data.gestureSettings);
    expect(copied.displayFeatures, data.displayFeatures);
    expect(copied.displayCornerRadii, data.displayCornerRadii);
  });

  testWidgets('MediaQuery.copyWith copies specified values', (WidgetTester tester) async {
    // Random and unique double values are used to ensure that the correct
    // values are copied over exactly
    const customSize = Size(3.14, 2.72);
    const customDevicePixelRatio = 1.41;
    const customTextScaler = TextScaler.linear(1.23);
    const customPadding = EdgeInsets.all(9.10938);
    const customViewPadding = EdgeInsets.all(11.24031);
    const customViewInsets = EdgeInsets.all(1.67262);
    const customSystemGestureInsets = EdgeInsets.all(1.5556);
    const gestureSettings = DeviceGestureSettings(touchSlop: 8.0);
    const customDisplayFeatures = <DisplayFeature>[
      DisplayFeature(
        bounds: Rect.zero,
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ];

    final data = MediaQueryData.fromView(tester.view);
    final MediaQueryData copied = data.copyWith(
      size: customSize,
      devicePixelRatio: customDevicePixelRatio,
      textScaler: customTextScaler,
      padding: customPadding,
      viewPadding: customViewPadding,
      viewInsets: customViewInsets,
      systemGestureInsets: customSystemGestureInsets,
      alwaysUse24HourFormat: true,
      accessibleNavigation: true,
      invertColors: true,
      disableAnimations: true,
      reduceMotion: true,
      boldText: true,
      highContrast: true,
      onOffSwitchLabels: true,
      supportsAnnounce: true,
      platformBrightness: Brightness.dark,
      navigationMode: NavigationMode.directional,
      gestureSettings: gestureSettings,
      displayFeatures: customDisplayFeatures,
    );
    expect(copied.size, customSize);
    expect(copied.devicePixelRatio, customDevicePixelRatio);
    expect(copied.textScaler, customTextScaler);
    expect(copied.padding, customPadding);
    expect(copied.viewPadding, customViewPadding);
    expect(copied.viewInsets, customViewInsets);
    expect(copied.systemGestureInsets, customSystemGestureInsets);
    expect(copied.alwaysUse24HourFormat, true);
    expect(copied.accessibleNavigation, true);
    expect(copied.invertColors, true);
    expect(copied.disableAnimations, true);
    expect(copied.reduceMotion, true);
    expect(copied.boldText, true);
    expect(copied.highContrast, true);
    expect(copied.onOffSwitchLabels, true);
    expect(copied.supportsAnnounce, true);
    expect(copied.platformBrightness, Brightness.dark);
    expect(copied.navigationMode, NavigationMode.directional);
    expect(copied.gestureSettings, gestureSettings);
    expect(copied.displayFeatures, customDisplayFeatures);
  });

  testWidgets('MediaQueryData.applyDisplayCornerRadii applies specified display corner radii', (
    WidgetTester tester,
  ) async {
    const data = MediaQueryData(displayCornerRadii: BorderRadius.all(Radius.circular(33)));

    late MediaQueryData updatedData;

    await tester.pumpWidget(
      MediaQuery(
        data: data,
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery(
              data: MediaQuery.of(context)
                  .applyDisplayCornerRadii(const BorderRadius.all(Radius.circular(99))),
              child: Builder(
                builder: (BuildContext context) {
                  updatedData = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(updatedData.size, data.size);
    expect(updatedData.devicePixelRatio, data.devicePixelRatio);
    expect(updatedData.textScaler, data.textScaler);
    expect(updatedData.padding, data.padding);
    expect(updatedData.viewPadding, data.viewPadding);
    expect(updatedData.viewInsets, data.viewInsets);
    expect(updatedData.systemGestureInsets, data.systemGestureInsets);
    expect(updatedData.alwaysUse24HourFormat, data.alwaysUse24HourFormat);
    expect(updatedData.accessibleNavigation, data.accessibleNavigation);
    expect(updatedData.invertColors, data.invertColors);
    expect(updatedData.disableAnimations, data.disableAnimations);
    expect(updatedData.reduceMotion, data.reduceMotion);
    expect(updatedData.boldText, data.boldText);
    expect(updatedData.highContrast, data.highContrast);
    expect(updatedData.onOffSwitchLabels, data.onOffSwitchLabels);
    expect(updatedData.supportsAnnounce, data.supportsAnnounce);
    expect(updatedData.platformBrightness, data.platformBrightness);
    expect(updatedData.gestureSettings, data.gestureSettings);
    expect(updatedData.displayFeatures, data.displayFeatures);
    expect(updatedData.supportsShowingSystemContextMenu, data.supportsShowingSystemContextMenu);
    expect(updatedData.lineHeightScaleFactorOverride, data.lineHeightScaleFactorOverride);
    expect(updatedData.letterSpacingOverride, data.letterSpacingOverride);
    expect(updatedData.wordSpacingOverride, data.wordSpacingOverride);
    expect(updatedData.paragraphSpacingOverride, data.paragraphSpacingOverride);
    expect(updatedData.displayCornerRadii, const BorderRadius.all(Radius.circular(99)));

    await tester.pumpWidget(
      MediaQuery(
        data: data,
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery(
              data: MediaQuery.of(context).applyDisplayCornerRadii(null),
              child: Builder(
                builder: (BuildContext context) {
                  updatedData = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(updatedData.size, data.size);
    expect(updatedData.devicePixelRatio, data.devicePixelRatio);
    expect(updatedData.textScaler, data.textScaler);
    expect(updatedData.padding, data.padding);
    expect(updatedData.viewPadding, data.viewPadding);
    expect(updatedData.viewInsets, data.viewInsets);
    expect(updatedData.systemGestureInsets, data.systemGestureInsets);
    expect(updatedData.alwaysUse24HourFormat, data.alwaysUse24HourFormat);
    expect(updatedData.accessibleNavigation, data.accessibleNavigation);
    expect(updatedData.invertColors, data.invertColors);
    expect(updatedData.disableAnimations, data.disableAnimations);
    expect(updatedData.reduceMotion, data.reduceMotion);
    expect(updatedData.boldText, data.boldText);
    expect(updatedData.highContrast, data.highContrast);
    expect(updatedData.onOffSwitchLabels, data.onOffSwitchLabels);
    expect(updatedData.supportsAnnounce, data.supportsAnnounce);
    expect(updatedData.platformBrightness, data.platformBrightness);
    expect(updatedData.gestureSettings, data.gestureSettings);
    expect(updatedData.displayFeatures, data.displayFeatures);
    expect(updatedData.supportsShowingSystemContextMenu, data.supportsShowingSystemContextMenu);
    expect(updatedData.lineHeightScaleFactorOverride, data.lineHeightScaleFactorOverride);
    expect(updatedData.letterSpacingOverride, data.letterSpacingOverride);
    expect(updatedData.wordSpacingOverride, data.wordSpacingOverride);
    expect(updatedData.paragraphSpacingOverride, data.paragraphSpacingOverride);
    expect(updatedData.displayCornerRadii, isNull);
  });

  testWidgets('MediaQuery.removePadding removes specified padding', (WidgetTester tester) async {
    const size = Size(2.0, 4.0);
    const devicePixelRatio = 2.0;
    const textScaler = TextScaler.linear(1.2);
    const padding = EdgeInsets.only(top: 1.0, right: 2.0, left: 3.0, bottom: 4.0);
    const viewPadding = EdgeInsets.only(top: 6.0, right: 8.0, left: 10.0, bottom: 12.0);
    const viewInsets = EdgeInsets.only(top: 5.0, right: 6.0, left: 7.0, bottom: 8.0);
    const displayFeatures = <DisplayFeature>[
      DisplayFeature(
        bounds: Rect.zero,
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ];

    late MediaQueryData unpadded;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: size,
          devicePixelRatio: devicePixelRatio,
          textScaler: textScaler,
          padding: padding,
          viewPadding: viewPadding,
          viewInsets: viewInsets,
          alwaysUse24HourFormat: true,
          accessibleNavigation: true,
          invertColors: true,
          disableAnimations: true,
          reduceMotion: true,
          boldText: true,
          highContrast: true,
          onOffSwitchLabels: true,
          supportsAnnounce: true,
          navigationMode: NavigationMode.directional,
          displayFeatures: displayFeatures,
        ),
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery.removePadding(
              context: context,
              removeLeft: true,
              removeTop: true,
              removeRight: true,
              removeBottom: true,
              child: Builder(
                builder: (BuildContext context) {
                  unpadded = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(unpadded.size, size);
    expect(unpadded.devicePixelRatio, devicePixelRatio);
    expect(unpadded.textScaler, textScaler);
    expect(unpadded.padding, EdgeInsets.zero);
    expect(unpadded.viewPadding, viewInsets);
    expect(unpadded.viewInsets, viewInsets);
    expect(unpadded.alwaysUse24HourFormat, true);
    expect(unpadded.accessibleNavigation, true);
    expect(unpadded.invertColors, true);
    expect(unpadded.disableAnimations, true);
    expect(unpadded.reduceMotion, true);
    expect(unpadded.boldText, true);
    expect(unpadded.highContrast, true);
    expect(unpadded.onOffSwitchLabels, true);
    expect(unpadded.supportsAnnounce, true);
    expect(unpadded.navigationMode, NavigationMode.directional);
    expect(unpadded.displayFeatures, displayFeatures);
  });

  testWidgets('MediaQuery.removePadding only removes specified padding', (
    WidgetTester tester,
  ) async {
    const size = Size(2.0, 4.0);
    const devicePixelRatio = 2.0;
    const textScaler = TextScaler.linear(1.2);
    const padding = EdgeInsets.only(top: 1.0, right: 2.0, left: 3.0, bottom: 4.0);
    const viewPadding = EdgeInsets.only(top: 6.0, right: 8.0, left: 10.0, bottom: 12.0);
    const viewInsets = EdgeInsets.only(top: 5.0, right: 6.0, left: 7.0, bottom: 8.0);
    const displayFeatures = <DisplayFeature>[
      DisplayFeature(
        bounds: Rect.zero,
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ];

    late MediaQueryData unpadded;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: size,
          devicePixelRatio: devicePixelRatio,
          textScaler: textScaler,
          padding: padding,
          viewPadding: viewPadding,
          viewInsets: viewInsets,
          alwaysUse24HourFormat: true,
          accessibleNavigation: true,
          invertColors: true,
          disableAnimations: true,
          reduceMotion: true,
          boldText: true,
          highContrast: true,
          onOffSwitchLabels: true,
          supportsAnnounce: true,
          navigationMode: NavigationMode.directional,
          displayFeatures: displayFeatures,
        ),
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery.removePadding(
              removeTop: true,
              context: context,
              child: Builder(
                builder: (BuildContext context) {
                  unpadded = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(unpadded.size, size);
    expect(unpadded.devicePixelRatio, devicePixelRatio);
    expect(unpadded.textScaler, textScaler);
    expect(unpadded.padding, padding.copyWith(top: 0));
    expect(unpadded.viewPadding, viewPadding.copyWith(top: viewInsets.top));
    expect(unpadded.viewInsets, viewInsets);
    expect(unpadded.alwaysUse24HourFormat, true);
    expect(unpadded.accessibleNavigation, true);
    expect(unpadded.invertColors, true);
    expect(unpadded.disableAnimations, true);
    expect(unpadded.reduceMotion, true);
    expect(unpadded.boldText, true);
    expect(unpadded.highContrast, true);
    expect(unpadded.onOffSwitchLabels, true);
    expect(unpadded.supportsAnnounce, true);
    expect(unpadded.navigationMode, NavigationMode.directional);
    expect(unpadded.displayFeatures, displayFeatures);
  });

  testWidgets('MediaQuery.removeViewInsets removes specified viewInsets', (
    WidgetTester tester,
  ) async {
    const size = Size(2.0, 4.0);
    const devicePixelRatio = 2.0;
    const textScaler = TextScaler.linear(1.2);
    const padding = EdgeInsets.only(top: 5.0, right: 6.0, left: 7.0, bottom: 8.0);
    const viewPadding = EdgeInsets.only(top: 6.0, right: 8.0, left: 10.0, bottom: 12.0);
    const viewInsets = EdgeInsets.only(top: 1.0, right: 2.0, left: 3.0, bottom: 4.0);
    const displayFeatures = <DisplayFeature>[
      DisplayFeature(
        bounds: Rect.zero,
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ];

    late MediaQueryData unpadded;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: size,
          devicePixelRatio: devicePixelRatio,
          textScaler: textScaler,
          padding: padding,
          viewPadding: viewPadding,
          viewInsets: viewInsets,
          alwaysUse24HourFormat: true,
          accessibleNavigation: true,
          invertColors: true,
          disableAnimations: true,
          reduceMotion: true,
          boldText: true,
          highContrast: true,
          onOffSwitchLabels: true,
          supportsAnnounce: true,
          navigationMode: NavigationMode.directional,
          displayFeatures: displayFeatures,
        ),
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery.removeViewInsets(
              context: context,
              removeLeft: true,
              removeTop: true,
              removeRight: true,
              removeBottom: true,
              child: Builder(
                builder: (BuildContext context) {
                  unpadded = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(unpadded.size, size);
    expect(unpadded.devicePixelRatio, devicePixelRatio);
    expect(unpadded.textScaler, textScaler);
    expect(unpadded.padding, padding);
    expect(unpadded.viewPadding, padding);
    expect(unpadded.viewInsets, EdgeInsets.zero);
    expect(unpadded.alwaysUse24HourFormat, true);
    expect(unpadded.accessibleNavigation, true);
    expect(unpadded.invertColors, true);
    expect(unpadded.disableAnimations, true);
    expect(unpadded.reduceMotion, true);
    expect(unpadded.boldText, true);
    expect(unpadded.highContrast, true);
    expect(unpadded.onOffSwitchLabels, true);
    expect(unpadded.supportsAnnounce, true);
    expect(unpadded.navigationMode, NavigationMode.directional);
    expect(unpadded.displayFeatures, displayFeatures);
  });

  testWidgets('MediaQuery.removeViewInsets removes only specified viewInsets', (
    WidgetTester tester,
  ) async {
    const size = Size(2.0, 4.0);
    const devicePixelRatio = 2.0;
    const textScaler = TextScaler.linear(1.2);
    const padding = EdgeInsets.only(top: 5.0, right: 6.0, left: 7.0, bottom: 8.0);
    const viewPadding = EdgeInsets.only(top: 6.0, right: 8.0, left: 10.0, bottom: 12.0);
    const viewInsets = EdgeInsets.only(top: 1.0, right: 2.0, left: 3.0, bottom: 4.0);
    const displayFeatures = <DisplayFeature>[
      DisplayFeature(
        bounds: Rect.zero,
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ];

    late MediaQueryData unpadded;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: size,
          devicePixelRatio: devicePixelRatio,
          textScaler: textScaler,
          padding: padding,
          viewPadding: viewPadding,
          viewInsets: viewInsets,
          alwaysUse24HourFormat: true,
          accessibleNavigation: true,
          invertColors: true,
          disableAnimations: true,
          reduceMotion: true,
          boldText: true,
          highContrast: true,
          onOffSwitchLabels: true,
          supportsAnnounce: true,
          navigationMode: NavigationMode.directional,
          displayFeatures: displayFeatures,
        ),
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery.removeViewInsets(
              context: context,
              removeBottom: true,
              child: Builder(
                builder: (BuildContext context) {
                  unpadded = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(unpadded.size, size);
    expect(unpadded.devicePixelRatio, devicePixelRatio);
    expect(unpadded.textScaler, textScaler);
    expect(unpadded.padding, padding);
    expect(unpadded.viewPadding, viewPadding.copyWith(bottom: 8));
    expect(unpadded.viewInsets, viewInsets.copyWith(bottom: 0));
    expect(unpadded.alwaysUse24HourFormat, true);
    expect(unpadded.accessibleNavigation, true);
    expect(unpadded.invertColors, true);
    expect(unpadded.disableAnimations, true);
    expect(unpadded.reduceMotion, true);
    expect(unpadded.boldText, true);
    expect(unpadded.highContrast, true);
    expect(unpadded.onOffSwitchLabels, true);
    expect(unpadded.supportsAnnounce, true);
    expect(unpadded.navigationMode, NavigationMode.directional);
    expect(unpadded.displayFeatures, displayFeatures);
  });

  testWidgets('MediaQuery.removeViewPadding removes specified viewPadding', (
    WidgetTester tester,
  ) async {
    const size = Size(2.0, 4.0);
    const devicePixelRatio = 2.0;
    const textScaler = TextScaler.linear(1.2);
    const padding = EdgeInsets.only(top: 5.0, right: 6.0, left: 7.0, bottom: 8.0);
    const viewPadding = EdgeInsets.only(top: 6.0, right: 8.0, left: 10.0, bottom: 12.0);
    const viewInsets = EdgeInsets.only(top: 1.0, right: 2.0, left: 3.0, bottom: 4.0);
    const displayFeatures = <DisplayFeature>[
      DisplayFeature(
        bounds: Rect.zero,
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ];

    late MediaQueryData unpadded;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: size,
          devicePixelRatio: devicePixelRatio,
          textScaler: textScaler,
          padding: padding,
          viewPadding: viewPadding,
          viewInsets: viewInsets,
          alwaysUse24HourFormat: true,
          accessibleNavigation: true,
          invertColors: true,
          disableAnimations: true,
          reduceMotion: true,
          boldText: true,
          highContrast: true,
          onOffSwitchLabels: true,
          supportsAnnounce: true,
          navigationMode: NavigationMode.directional,
          displayFeatures: displayFeatures,
        ),
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery.removeViewPadding(
              context: context,
              removeLeft: true,
              removeTop: true,
              removeRight: true,
              removeBottom: true,
              child: Builder(
                builder: (BuildContext context) {
                  unpadded = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(unpadded.size, size);
    expect(unpadded.devicePixelRatio, devicePixelRatio);
    expect(unpadded.textScaler, textScaler);
    expect(unpadded.padding, EdgeInsets.zero);
    expect(unpadded.viewPadding, EdgeInsets.zero);
    expect(unpadded.viewInsets, viewInsets);
    expect(unpadded.alwaysUse24HourFormat, true);
    expect(unpadded.accessibleNavigation, true);
    expect(unpadded.invertColors, true);
    expect(unpadded.disableAnimations, true);
    expect(unpadded.reduceMotion, true);
    expect(unpadded.boldText, true);
    expect(unpadded.highContrast, true);
    expect(unpadded.onOffSwitchLabels, true);
    expect(unpadded.supportsAnnounce, true);
    expect(unpadded.navigationMode, NavigationMode.directional);
    expect(unpadded.displayFeatures, displayFeatures);
  });

  testWidgets('MediaQuery.removeViewPadding removes only specified viewPadding', (
    WidgetTester tester,
  ) async {
    const size = Size(2.0, 4.0);
    const devicePixelRatio = 2.0;
    const textScaler = TextScaler.linear(1.2);
    const padding = EdgeInsets.only(top: 5.0, right: 6.0, left: 7.0, bottom: 8.0);
    const viewPadding = EdgeInsets.only(top: 6.0, right: 8.0, left: 10.0, bottom: 12.0);
    const viewInsets = EdgeInsets.only(top: 1.0, right: 2.0, left: 3.0, bottom: 4.0);
    const displayFeatures = <DisplayFeature>[
      DisplayFeature(
        bounds: Rect.zero,
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ];

    late MediaQueryData unpadded;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: size,
          devicePixelRatio: devicePixelRatio,
          textScaler: textScaler,
          padding: padding,
          viewPadding: viewPadding,
          viewInsets: viewInsets,
          alwaysUse24HourFormat: true,
          accessibleNavigation: true,
          invertColors: true,
          disableAnimations: true,
          reduceMotion: true,
          boldText: true,
          highContrast: true,
          onOffSwitchLabels: true,
          supportsAnnounce: true,
          navigationMode: NavigationMode.directional,
          displayFeatures: displayFeatures,
        ),
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery.removeViewPadding(
              context: context,
              removeLeft: true,
              child: Builder(
                builder: (BuildContext context) {
                  unpadded = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(unpadded.size, size);
    expect(unpadded.devicePixelRatio, devicePixelRatio);
    expect(unpadded.textScaler, textScaler);
    expect(unpadded.padding, padding.copyWith(left: 0));
    expect(unpadded.viewPadding, viewPadding.copyWith(left: 0));
    expect(unpadded.viewInsets, viewInsets);
    expect(unpadded.alwaysUse24HourFormat, true);
    expect(unpadded.accessibleNavigation, true);
    expect(unpadded.invertColors, true);
    expect(unpadded.disableAnimations, true);
    expect(unpadded.reduceMotion, true);
    expect(unpadded.boldText, true);
    expect(unpadded.highContrast, true);
    expect(unpadded.onOffSwitchLabels, true);
    expect(unpadded.supportsAnnounce, true);
    expect(unpadded.navigationMode, NavigationMode.directional);
    expect(unpadded.displayFeatures, displayFeatures);
  });

  testWidgets('MediaQuery.applyTextStyleOverrides applies the specified text style overrides', (
    WidgetTester tester,
  ) async {
    late MediaQueryData withTextStyleOverrides;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          lineHeightScaleFactorOverride: 9.0,
          letterSpacingOverride: 9.0,
          wordSpacingOverride: 9.0,
          paragraphSpacingOverride: 9.0,
        ),
        child: MediaQuery.applyTextStyleOverrides(
          lineHeightScaleFactorOverride: 2.0,
          letterSpacingOverride: 2.0,
          wordSpacingOverride: 2.0,
          paragraphSpacingOverride: 2.0,
          child: Builder(
            builder: (BuildContext context) {
              withTextStyleOverrides = MediaQuery.of(context);
              return Container();
            },
          ),
        ),
      ),
    );

    expect(withTextStyleOverrides.lineHeightScaleFactorOverride, 2.0);
    expect(withTextStyleOverrides.letterSpacingOverride, 2.0);
    expect(withTextStyleOverrides.wordSpacingOverride, 2.0);
    expect(withTextStyleOverrides.paragraphSpacingOverride, 2.0);

    await tester.pumpAndSettle();

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          lineHeightScaleFactorOverride: 9.0,
          letterSpacingOverride: 9.0,
          wordSpacingOverride: 9.0,
          paragraphSpacingOverride: 9.0,
        ),
        child: MediaQuery.applyTextStyleOverrides(
          lineHeightScaleFactorOverride: null,
          letterSpacingOverride: null,
          wordSpacingOverride: null,
          paragraphSpacingOverride: null,
          child: Builder(
            builder: (BuildContext context) {
              withTextStyleOverrides = MediaQuery.of(context);
              return Container();
            },
          ),
        ),
      ),
    );
    expect(withTextStyleOverrides.lineHeightScaleFactorOverride, isNull);
    expect(withTextStyleOverrides.letterSpacingOverride, isNull);
    expect(withTextStyleOverrides.wordSpacingOverride, isNull);
    expect(withTextStyleOverrides.paragraphSpacingOverride, isNull);
  });

  testWidgets('MediaQuery.textScalerOf', (WidgetTester tester) async {
    late TextScaler outsideTextScaler;
    late TextScaler insideTextScaler;

    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          outsideTextScaler = MediaQuery.textScalerOf(context);
          return MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(4.0)),
            child: Builder(
              builder: (BuildContext context) {
                insideTextScaler = MediaQuery.textScalerOf(context);
                return Container();
              },
            ),
          );
        },
      ),
    );

    expect(outsideTextScaler, isSystemTextScaler(withScaleFactor: 1.0));
    expect(insideTextScaler, const TextScaler.linear(4.0));
  });

  testWidgets('MediaQuery.platformBrightnessOf', (WidgetTester tester) async {
    late Brightness outsideBrightness;
    late Brightness insideBrightness;

    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          outsideBrightness = MediaQuery.platformBrightnessOf(context);
          return MediaQuery(
            data: const MediaQueryData(platformBrightness: Brightness.dark),
            child: Builder(
              builder: (BuildContext context) {
                insideBrightness = MediaQuery.platformBrightnessOf(context);
                return Container();
              },
            ),
          );
        },
      ),
    );

    expect(outsideBrightness, Brightness.light);
    expect(insideBrightness, Brightness.dark);
  });

  testWidgets('MediaQuery.highContrastOf', (WidgetTester tester) async {
    late bool outsideHighContrast;
    late bool insideHighContrast;

    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          outsideHighContrast = MediaQuery.highContrastOf(context);
          return MediaQuery(
            data: const MediaQueryData(highContrast: true),
            child: Builder(
              builder: (BuildContext context) {
                insideHighContrast = MediaQuery.highContrastOf(context);
                return Container();
              },
            ),
          );
        },
      ),
    );

    expect(outsideHighContrast, false);
    expect(insideHighContrast, true);
  });

  testWidgets('MediaQuery.onOffSwitchLabelsOf', (WidgetTester tester) async {
    late bool outsideOnOffSwitchLabels;
    late bool insideOnOffSwitchLabels;

    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          outsideOnOffSwitchLabels = MediaQuery.onOffSwitchLabelsOf(context);
          return MediaQuery(
            data: const MediaQueryData(onOffSwitchLabels: true),
            child: Builder(
              builder: (BuildContext context) {
                insideOnOffSwitchLabels = MediaQuery.onOffSwitchLabelsOf(context);
                return Container();
              },
            ),
          );
        },
      ),
    );

    expect(outsideOnOffSwitchLabels, false);
    expect(insideOnOffSwitchLabels, true);
  });

  testWidgets('MediaQuery.supportsAnnounce', (WidgetTester tester) async {
    late bool outsideSupportsAnnounce;
    late bool insideSupportsAnnounce;

    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          outsideSupportsAnnounce = MediaQuery.supportsAnnounceOf(context);
          return MediaQuery(
            data: const MediaQueryData(supportsAnnounce: true),
            child: Builder(
              builder: (BuildContext context) {
                insideSupportsAnnounce = MediaQuery.supportsAnnounceOf(context);
                return Container();
              },
            ),
          );
        },
      ),
    );

    expect(outsideSupportsAnnounce, false);
    expect(insideSupportsAnnounce, true);
  });

  testWidgets('MediaQuery.boldTextOf', (WidgetTester tester) async {
    late bool outsideBoldTextOverride;
    late bool insideBoldTextOverride;

    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          outsideBoldTextOverride = MediaQuery.boldTextOf(context);
          return MediaQuery(
            data: const MediaQueryData(boldText: true),
            child: Builder(
              builder: (BuildContext context) {
                insideBoldTextOverride = MediaQuery.boldTextOf(context);
                return Container();
              },
            ),
          );
        },
      ),
    );

    expect(outsideBoldTextOverride, false);
    expect(insideBoldTextOverride, true);
  });

  testWidgets('MediaQuery.fromView creates a MediaQuery', (WidgetTester tester) async {
    MediaQuery? mediaQueryOutside;
    MediaQuery? mediaQueryInside;

    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          mediaQueryOutside = context.findAncestorWidgetOfExactType<MediaQuery>();
          return MediaQuery.fromView(
            view: View.of(context),
            child: Builder(
              builder: (BuildContext context) {
                mediaQueryInside = context.findAncestorWidgetOfExactType<MediaQuery>();
                return const SizedBox();
              },
            ),
          );
        },
      ),
    );

    expect(mediaQueryInside, isNotNull);
    expect(mediaQueryOutside, isNot(mediaQueryInside));
  });

  testWidgets('MediaQuery.fromView creates a SystemTextScaler', (WidgetTester tester) async {
    addTearDown(() => tester.platformDispatcher.clearAllTestValues());
    tester.platformDispatcher.textScaleFactorTestValue = 123.0;
    expect(
      MediaQueryData.fromView(tester.view).textScaler,
      isSystemTextScaler(withScaleFactor: 123.0),
    );
  });

  testWidgets('MediaQueryData.fromWindow is created using window values', (
    WidgetTester tester,
  ) async {
    final windowData = MediaQueryData.fromWindow(tester.view);
    late MediaQueryData fromWindowData;

    await tester.pumpWidget(
      MediaQuery.fromWindow(
        child: Builder(
          builder: (BuildContext context) {
            fromWindowData = MediaQuery.of(context);
            return const SizedBox();
          },
        ),
      ),
    );

    expect(windowData, equals(fromWindowData));
  });

  test('DeviceGestureSettings has reasonable hashCode', () {
    final settingsA = DeviceGestureSettings(touchSlop: nonconst(16));
    final settingsB = DeviceGestureSettings(touchSlop: nonconst(8));
    final settingsC = DeviceGestureSettings(touchSlop: nonconst(16));

    expect(settingsA.hashCode, settingsC.hashCode);
    expect(settingsA.hashCode, isNot(settingsB.hashCode));
  });

  test('DeviceGestureSettings has reasonable equality', () {
    final settingsA = DeviceGestureSettings(touchSlop: nonconst(16));
    final settingsB = DeviceGestureSettings(touchSlop: nonconst(8));
    final settingsC = DeviceGestureSettings(touchSlop: nonconst(16));

    expect(settingsA, equals(settingsC));
    expect(settingsA, isNot(settingsB));
  });

  testWidgets('MediaQuery.removeDisplayFeatures removes specified display features and padding', (
    WidgetTester tester,
  ) async {
    const size = Size(82.0, 40.0);
    const devicePixelRatio = 2.0;
    const textScaler = TextScaler.linear(1.2);
    const padding = EdgeInsets.only(top: 1.0, right: 2.0, left: 3.0, bottom: 4.0);
    const viewPadding = EdgeInsets.only(top: 6.0, right: 8.0, left: 10.0, bottom: 12.0);
    const viewInsets = EdgeInsets.only(top: 5.0, right: 6.0, left: 7.0, bottom: 8.0);
    const displayFeatures = <DisplayFeature>[
      DisplayFeature(
        bounds: Rect.fromLTRB(40, 0, 42, 40),
        type: DisplayFeatureType.hinge,
        state: DisplayFeatureState.postureFlat,
      ),
      DisplayFeature(
        bounds: Rect.fromLTRB(70, 10, 74, 14),
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ];

    // A section of the screen that intersects no display feature or padding area
    const subScreen = Rect.fromLTRB(20, 10, 40, 20);

    late MediaQueryData subScreenMediaQuery;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: size,
          devicePixelRatio: devicePixelRatio,
          textScaler: textScaler,
          padding: padding,
          viewPadding: viewPadding,
          viewInsets: viewInsets,
          alwaysUse24HourFormat: true,
          accessibleNavigation: true,
          invertColors: true,
          disableAnimations: true,
          reduceMotion: true,
          boldText: true,
          highContrast: true,
          onOffSwitchLabels: true,
          supportsAnnounce: true,
          displayFeatures: displayFeatures,
        ),
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery(
              data: MediaQuery.of(context).removeDisplayFeatures(subScreen),
              child: Builder(
                builder: (BuildContext context) {
                  subScreenMediaQuery = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(subScreenMediaQuery.size, size);
    expect(subScreenMediaQuery.devicePixelRatio, devicePixelRatio);
    expect(subScreenMediaQuery.textScaler, textScaler);
    expect(subScreenMediaQuery.padding, EdgeInsets.zero);
    expect(subScreenMediaQuery.viewPadding, EdgeInsets.zero);
    expect(subScreenMediaQuery.viewInsets, EdgeInsets.zero);
    expect(subScreenMediaQuery.alwaysUse24HourFormat, true);
    expect(subScreenMediaQuery.accessibleNavigation, true);
    expect(subScreenMediaQuery.invertColors, true);
    expect(subScreenMediaQuery.disableAnimations, true);
    expect(subScreenMediaQuery.reduceMotion, true);
    expect(subScreenMediaQuery.boldText, true);
    expect(subScreenMediaQuery.highContrast, true);
    expect(subScreenMediaQuery.onOffSwitchLabels, true);
    expect(subScreenMediaQuery.supportsAnnounce, true);
    expect(subScreenMediaQuery.displayFeatures, isEmpty);
  });

  testWidgets('MediaQuery.removePadding only removes specified display features and padding', (
    WidgetTester tester,
  ) async {
    const size = Size(82.0, 40.0);
    const devicePixelRatio = 2.0;
    const textScaler = TextScaler.linear(1.2);
    const padding = EdgeInsets.only(top: 1.0, right: 2.0, left: 3.0, bottom: 4.0);
    const viewPadding = EdgeInsets.only(top: 6.0, right: 8.0, left: 46.0, bottom: 12.0);
    const viewInsets = EdgeInsets.only(top: 5.0, right: 6.0, left: 7.0, bottom: 8.0);
    const cutoutDisplayFeature = DisplayFeature(
      bounds: Rect.fromLTRB(70, 10, 74, 14),
      type: DisplayFeatureType.cutout,
      state: DisplayFeatureState.unknown,
    );
    const displayFeatures = <DisplayFeature>[
      DisplayFeature(
        bounds: Rect.fromLTRB(40, 0, 42, 40),
        type: DisplayFeatureType.hinge,
        state: DisplayFeatureState.postureFlat,
      ),
      cutoutDisplayFeature,
    ];

    // A section of the screen that does contain display features and padding
    const subScreen = Rect.fromLTRB(42, 0, 82, 40);

    late MediaQueryData subScreenMediaQuery;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: size,
          devicePixelRatio: devicePixelRatio,
          textScaler: textScaler,
          padding: padding,
          viewPadding: viewPadding,
          viewInsets: viewInsets,
          alwaysUse24HourFormat: true,
          accessibleNavigation: true,
          invertColors: true,
          disableAnimations: true,
          reduceMotion: true,
          boldText: true,
          highContrast: true,
          onOffSwitchLabels: true,
          supportsAnnounce: true,
          displayFeatures: displayFeatures,
        ),
        child: Builder(
          builder: (BuildContext context) {
            return MediaQuery(
              data: MediaQuery.of(context).removeDisplayFeatures(subScreen),
              child: Builder(
                builder: (BuildContext context) {
                  subScreenMediaQuery = MediaQuery.of(context);
                  return Container();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(subScreenMediaQuery.size, size);
    expect(subScreenMediaQuery.devicePixelRatio, devicePixelRatio);
    expect(subScreenMediaQuery.textScaler, textScaler);
    expect(subScreenMediaQuery.padding, const EdgeInsets.only(top: 1.0, right: 2.0, bottom: 4.0));
    expect(
      subScreenMediaQuery.viewPadding,
      const EdgeInsets.only(top: 6.0, left: 4.0, right: 8.0, bottom: 12.0),
    );
    expect(
      subScreenMediaQuery.viewInsets,
      const EdgeInsets.only(top: 5.0, right: 6.0, bottom: 8.0),
    );
    expect(subScreenMediaQuery.alwaysUse24HourFormat, true);
    expect(subScreenMediaQuery.accessibleNavigation, true);
    expect(subScreenMediaQuery.invertColors, true);
    expect(subScreenMediaQuery.disableAnimations, true);
    expect(subScreenMediaQuery.reduceMotion, true);
    expect(subScreenMediaQuery.boldText, true);
    expect(subScreenMediaQuery.highContrast, true);
    expect(subScreenMediaQuery.onOffSwitchLabels, true);
    expect(subScreenMediaQuery.supportsAnnounce, true);
    expect(subScreenMediaQuery.displayFeatures, <DisplayFeature>[cutoutDisplayFeature]);
  });

  testWidgets('MediaQueryData.gestureSettings is set from view.gestureSettings', (
    WidgetTester tester,
  ) async {
    tester.view.gestureSettings = const GestureSettings(
      physicalDoubleTapSlop: 100,
      physicalTouchSlop: 100,
    );
    addTearDown(tester.view.resetGestureSettings);

    expect(
      MediaQueryData.fromView(tester.view).gestureSettings.touchSlop,
      closeTo(33.33, 0.1),
    ); // Repeating, of course
  });

  testWidgets('MediaQuery can be partially depended-on', (WidgetTester tester) async {
    var data = const MediaQueryData(size: Size(800, 600), textScaler: TextScaler.linear(1.1));

    var sizeBuildCount = 0;
    var textScalerBuildCount = 0;

    final Widget showSize = Builder(
      builder: (BuildContext context) {
        sizeBuildCount++;
        return Text('size: ${MediaQuery.sizeOf(context)}');
      },
    );

    final Widget showTextScaler = Builder(
      builder: (BuildContext context) {
        textScalerBuildCount++;
        return Text('textScaler: ${MediaQuery.textScalerOf(context)}');
      },
    );

    final Widget page = StatefulBuilder(
      builder: (BuildContext context, StateSetter setState) {
        return MediaQuery(
          data: data,
          child: Center(
            child: Column(
              children: <Widget>[
                showSize,
                showTextScaler,
                TestButton(
                  onPressed: () {
                    setState(() {
                      data = data.copyWith(size: Size(data.size.width + 100, data.size.height));
                    });
                  },
                  child: const Text('Increase width by 100'),
                ),
                TestButton(
                  onPressed: () {
                    setState(() {
                      data = data.copyWith(textScaler: TextScaler.noScaling);
                    });
                  },
                  child: const Text('Disable text scaling'),
                ),
              ],
            ),
          ),
        );
      },
    );

    await tester.pumpWidget(TestWidgetsApp(home: page));
    expect(find.text('size: Size(800.0, 600.0)'), findsOneWidget);
    expect(find.text('textScaler: linear (1.1x)'), findsOneWidget);
    expect(sizeBuildCount, 1);
    expect(textScalerBuildCount, 1);

    await tester.tap(find.text('Increase width by 100'));
    await tester.pumpAndSettle();
    expect(find.text('size: Size(900.0, 600.0)'), findsOneWidget);
    expect(find.text('textScaler: linear (1.1x)'), findsOneWidget);
    expect(sizeBuildCount, 2);
    expect(textScalerBuildCount, 1);

    await tester.tap(find.text('Disable text scaling'));
    await tester.pumpAndSettle();
    expect(find.text('size: Size(900.0, 600.0)'), findsOneWidget);
    expect(find.text('textScaler: no scaling'), findsOneWidget);
    expect(sizeBuildCount, 2);
    expect(textScalerBuildCount, 2);
  });

  testWidgets(
    'MediaQuery partial dependencies',
    (WidgetTester tester) async {
      var data = const MediaQueryData();

      var buildCount = 0;

      final Widget builder = Builder(
        builder: (BuildContext context) {
          _MediaQueryAspectVariant.aspect!.method(context);
          buildCount++;
          return const SizedBox.shrink();
        },
      );

      final Widget page = StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) {
          return MediaQuery(
            data: data,
            child: ListView(
              children: <Widget>[
                builder,
                TestButton(
                  onPressed: () {
                    setState(() {
                      data = _MediaQueryAspectVariant.aspect!.data;
                    });
                  },
                  child: const Text('Change data'),
                ),
                TestButton(
                  onPressed: () {
                    setState(() {
                      data = data.copyWith();
                    });
                  },
                  child: const Text('Copy data'),
                ),
              ],
            ),
          );
        },
      );

      await tester.pumpWidget(TestWidgetsApp(home: page));
      expect(buildCount, 1);

      await tester.tap(find.text('Copy data'));
      await tester.pumpAndSettle();
      expect(buildCount, 1);

      await tester.tap(find.text('Change data'));
      await tester.pumpAndSettle();
      expect(buildCount, 2);

      await tester.tap(find.text('Copy data'));
      await tester.pumpAndSettle();
      expect(buildCount, 2);
    },
    variant: _MediaQueryAspectVariant(
      values: <_MediaQueryAspectCase>[
        const _MediaQueryAspectCase(MediaQuery.sizeOf, MediaQueryData(size: Size(1, 1))),
        const _MediaQueryAspectCase(MediaQuery.maybeSizeOf, MediaQueryData(size: Size(1, 1))),
        const _MediaQueryAspectCase(MediaQuery.widthOf, MediaQueryData(size: Size(1, 0))),
        const _MediaQueryAspectCase(MediaQuery.maybeWidthOf, MediaQueryData(size: Size(1, 0))),
        const _MediaQueryAspectCase(MediaQuery.heightOf, MediaQueryData(size: Size(0, 1))),
        const _MediaQueryAspectCase(MediaQuery.maybeHeightOf, MediaQueryData(size: Size(0, 1))),
        const _MediaQueryAspectCase(MediaQuery.orientationOf, MediaQueryData(size: Size(2, 1))),
        const _MediaQueryAspectCase(
          MediaQuery.maybeOrientationOf,
          MediaQueryData(size: Size(2, 1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.devicePixelRatioOf,
          MediaQueryData(devicePixelRatio: 1.1),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeDevicePixelRatioOf,
          MediaQueryData(devicePixelRatio: 1.1),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.textScaleFactorOf,
          MediaQueryData(textScaleFactor: 1.1),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeTextScaleFactorOf,
          MediaQueryData(textScaleFactor: 1.1),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.textScalerOf,
          MediaQueryData(textScaler: TextScaler.linear(1.1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeTextScalerOf,
          MediaQueryData(textScaler: TextScaler.linear(1.1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.platformBrightnessOf,
          MediaQueryData(platformBrightness: Brightness.dark),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybePlatformBrightnessOf,
          MediaQueryData(platformBrightness: Brightness.dark),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.paddingOf,
          MediaQueryData(padding: EdgeInsets.all(1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybePaddingOf,
          MediaQueryData(padding: EdgeInsets.all(1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.viewInsetsOf,
          MediaQueryData(viewInsets: EdgeInsets.all(1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeViewInsetsOf,
          MediaQueryData(viewInsets: EdgeInsets.all(1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.systemGestureInsetsOf,
          MediaQueryData(systemGestureInsets: EdgeInsets.all(1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeSystemGestureInsetsOf,
          MediaQueryData(systemGestureInsets: EdgeInsets.all(1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.viewPaddingOf,
          MediaQueryData(viewPadding: EdgeInsets.all(1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeViewPaddingOf,
          MediaQueryData(viewPadding: EdgeInsets.all(1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.alwaysUse24HourFormatOf,
          MediaQueryData(alwaysUse24HourFormat: true),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeAlwaysUse24HourFormatOf,
          MediaQueryData(alwaysUse24HourFormat: true),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.accessibleNavigationOf,
          MediaQueryData(accessibleNavigation: true),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeAccessibleNavigationOf,
          MediaQueryData(accessibleNavigation: true),
        ),
        const _MediaQueryAspectCase(MediaQuery.invertColorsOf, MediaQueryData(invertColors: true)),
        const _MediaQueryAspectCase(
          MediaQuery.maybeInvertColorsOf,
          MediaQueryData(invertColors: true),
        ),
        const _MediaQueryAspectCase(MediaQuery.highContrastOf, MediaQueryData(highContrast: true)),
        const _MediaQueryAspectCase(
          MediaQuery.maybeHighContrastOf,
          MediaQueryData(highContrast: true),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.onOffSwitchLabelsOf,
          MediaQueryData(onOffSwitchLabels: true),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeOnOffSwitchLabelsOf,
          MediaQueryData(onOffSwitchLabels: true),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.supportsAnnounceOf,
          MediaQueryData(supportsAnnounce: true),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeSupportsAnnounceOf,
          MediaQueryData(supportsAnnounce: true),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.disableAnimationsOf,
          MediaQueryData(disableAnimations: true),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeDisableAnimationsOf,
          MediaQueryData(disableAnimations: true),
        ),
        const _MediaQueryAspectCase(MediaQuery.reduceMotionOf, MediaQueryData(reduceMotion: true)),
        const _MediaQueryAspectCase(
          MediaQuery.maybeReduceMotionOf,
          MediaQueryData(reduceMotion: true),
        ),
        const _MediaQueryAspectCase(MediaQuery.boldTextOf, MediaQueryData(boldText: true)),
        const _MediaQueryAspectCase(MediaQuery.maybeBoldTextOf, MediaQueryData(boldText: true)),
        const _MediaQueryAspectCase(
          MediaQuery.navigationModeOf,
          MediaQueryData(navigationMode: NavigationMode.directional),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeNavigationModeOf,
          MediaQueryData(navigationMode: NavigationMode.directional),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.gestureSettingsOf,
          MediaQueryData(gestureSettings: DeviceGestureSettings(touchSlop: 1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeGestureSettingsOf,
          MediaQueryData(gestureSettings: DeviceGestureSettings(touchSlop: 1)),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.displayFeaturesOf,
          MediaQueryData(
            displayFeatures: <DisplayFeature>[
              DisplayFeature(
                bounds: Rect.zero,
                type: DisplayFeatureType.unknown,
                state: DisplayFeatureState.unknown,
              ),
            ],
          ),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeDisplayFeaturesOf,
          MediaQueryData(
            displayFeatures: <DisplayFeature>[
              DisplayFeature(
                bounds: Rect.zero,
                type: DisplayFeatureType.unknown,
                state: DisplayFeatureState.unknown,
              ),
            ],
          ),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.displayCornerRadiiOf,
          MediaQueryData(displayCornerRadii: BorderRadius.all(Radius.circular(33))),
        ),
        const _MediaQueryAspectCase(
          MediaQuery.maybeDisplayCornerRadiiOf,
          MediaQueryData(displayCornerRadii: BorderRadius.all(Radius.circular(33))),
        ),
      ],
    ),
  );

  testWidgets('MediaQuery width and height can be listened to independently', (
    WidgetTester tester,
  ) async {
    var data = const MediaQueryData(size: Size(800, 600));

    var widthBuildCount = 0;
    var heightBuildCount = 0;

    final Widget showWidth = Builder(
      builder: (BuildContext context) {
        widthBuildCount++;
        return Text('width: ${MediaQuery.widthOf(context).toStringAsFixed(1)}');
      },
    );

    final Widget showHeight = Builder(
      builder: (BuildContext context) {
        heightBuildCount++;
        return Text('height: ${MediaQuery.heightOf(context).toStringAsFixed(1)}');
      },
    );

    final Widget page = StatefulBuilder(
      builder: (BuildContext context, StateSetter setState) {
        return MediaQuery(
          data: data,
          child: Center(
            child: Column(
              children: <Widget>[
                showWidth,
                showHeight,
                TestButton(
                  onPressed: () {
                    setState(() {
                      data = data.copyWith(size: Size(data.size.width + 100, data.size.height));
                    });
                  },
                  child: const Text('Increase width by 100'),
                ),
                TestButton(
                  onPressed: () {
                    setState(() {
                      data = data.copyWith(size: Size(data.size.width, data.size.height + 100));
                    });
                  },
                  child: const Text('Increase height by 100'),
                ),
              ],
            ),
          ),
        );
      },
    );

    await tester.pumpWidget(TestWidgetsApp(home: page));
    expect(find.text('width: 800.0'), findsOneWidget);
    expect(find.text('height: 600.0'), findsOneWidget);
    expect(widthBuildCount, 1);
    expect(heightBuildCount, 1);

    await tester.tap(find.text('Increase width by 100'));
    await tester.pumpAndSettle();
    expect(find.text('width: 900.0'), findsOneWidget);
    expect(find.text('height: 600.0'), findsOneWidget);
    expect(widthBuildCount, 2);
    expect(heightBuildCount, 1);

    await tester.tap(find.text('Increase height by 100'));
    await tester.pumpAndSettle();
    expect(find.text('width: 900.0'), findsOneWidget);
    expect(find.text('height: 700.0'), findsOneWidget);
    expect(widthBuildCount, 2);
    expect(heightBuildCount, 2);
  });

  testWidgets('MediaQuery.fromView updates when alwaysUse24HourFormat changes at runtime', (
    WidgetTester tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearAlwaysUse24HourTestValue);
    await tester.pumpWidget(
      MediaQuery.fromView(
        view: tester.view,
        child: Builder(
          builder: (BuildContext context) {
            return Text(
              MediaQuery.alwaysUse24HourFormatOf(context) ? '24-hour' : '12-hour',
              textDirection: TextDirection.ltr,
            );
          },
        ),
      ),
    );
    expect(find.text('12-hour'), findsOneWidget);

    tester.platformDispatcher.alwaysUse24HourFormatTestValue = true;
    await tester.pump();

    expect(find.text('24-hour'), findsOneWidget);
  });
}
