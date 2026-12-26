// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DisplayFeatureSubScreen', () {
    testWidgets('without Directionality or anchor', (WidgetTester tester) async {
      const childKey = Key('childKey');
      final MediaQueryData mediaQuery = MediaQueryData.fromView(tester.view).copyWith(
        displayFeatures: <DisplayFeature>[
          const DisplayFeature(
            bounds: Rect.fromLTRB(390, 0, 410, 600),
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.unknown,
          ),
        ],
      );

      await tester.pumpWidget(
        MediaQuery(
          data: mediaQuery,
          child: const DisplayFeatureSubScreen(child: SizedBox.expand(key: childKey)),
        ),
      );

      // With no Directionality or anchorpoint, the widget throws
      final message = tester.takeException().toString();
      expect(message, contains('Directionality'));
    });

    testWidgets('with anchorPoint', (WidgetTester tester) async {
      const childKey = Key('childKey');
      final MediaQueryData mediaQuery = MediaQueryData.fromView(tester.view).copyWith(
        displayFeatures: <DisplayFeature>[
          const DisplayFeature(
            bounds: Rect.fromLTRB(390, 0, 410, 600),
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.unknown,
          ),
        ],
      );

      await tester.pumpWidget(
        MediaQuery(
          data: mediaQuery,
          child: const DisplayFeatureSubScreen(
            anchorPoint: Offset(600, 300),
            child: SizedBox.expand(key: childKey),
          ),
        ),
      );

      // anchorPoint is in the middle of the right screen
      final RenderBox renderBox = tester.renderObject(find.byKey(childKey));
      expect(renderBox.size.width, equals(390.0));
      expect(renderBox.size.height, equals(600.0));
      expect(renderBox.localToGlobal(Offset.zero), equals(const Offset(410, 0)));
    });

    testWidgets('with infinity anchorpoint', (WidgetTester tester) async {
      const childKey = Key('childKey');
      final MediaQueryData mediaQuery = MediaQueryData.fromView(tester.view).copyWith(
        displayFeatures: <DisplayFeature>[
          const DisplayFeature(
            bounds: Rect.fromLTRB(390, 0, 410, 600),
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.unknown,
          ),
        ],
      );

      await tester.pumpWidget(
        MediaQuery(
          data: mediaQuery,
          child: const DisplayFeatureSubScreen(
            anchorPoint: Offset.infinite,
            child: SizedBox.expand(key: childKey),
          ),
        ),
      );

      // anchorPoint is infinite, so the bottom-most & right-most screen is chosen
      final RenderBox renderBox = tester.renderObject(find.byKey(childKey));
      expect(renderBox.size.width, equals(390.0));
      expect(renderBox.size.height, equals(600.0));
      expect(renderBox.localToGlobal(Offset.zero), equals(const Offset(410, 0)));
    });

    testWidgets('with horizontal hinge and anchorPoint', (WidgetTester tester) async {
      const childKey = Key('childKey');
      final MediaQueryData mediaQuery = MediaQueryData.fromView(tester.view).copyWith(
        displayFeatures: <DisplayFeature>[
          const DisplayFeature(
            bounds: Rect.fromLTRB(0, 290, 800, 310),
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.unknown,
          ),
        ],
      );

      await tester.pumpWidget(
        MediaQuery(
          data: mediaQuery,
          child: const DisplayFeatureSubScreen(
            anchorPoint: Offset(1000, 1000),
            child: SizedBox.expand(key: childKey),
          ),
        ),
      );

      final RenderBox renderBox = tester.renderObject(find.byKey(childKey));
      expect(renderBox.size.width, equals(800.0));
      expect(renderBox.size.height, equals(290.0));
      expect(renderBox.localToGlobal(Offset.zero), equals(const Offset(0, 310)));
    });

    testWidgets('with multiple display features and anchorPoint', (WidgetTester tester) async {
      const childKey = Key('childKey');
      final MediaQueryData mediaQuery = MediaQueryData.fromView(tester.view).copyWith(
        displayFeatures: <DisplayFeature>[
          const DisplayFeature(
            bounds: Rect.fromLTRB(0, 290, 800, 310),
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.unknown,
          ),
          const DisplayFeature(
            bounds: Rect.fromLTRB(390, 0, 410, 600),
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.unknown,
          ),
        ],
      );

      await tester.pumpWidget(
        MediaQuery(
          data: mediaQuery,
          child: const DisplayFeatureSubScreen(
            anchorPoint: Offset(1000, 1000),
            child: SizedBox.expand(key: childKey),
          ),
        ),
      );

      final RenderBox renderBox = tester.renderObject(find.byKey(childKey));
      expect(renderBox.size.width, equals(390.0));
      expect(renderBox.size.height, equals(290.0));
      expect(renderBox.localToGlobal(Offset.zero), equals(const Offset(410, 310)));
    });

    testWidgets('with multiple vertical display features in any order', (
      WidgetTester tester,
    ) async {
      // This is a regression test for https://github.com/flutter/flutter/issues/195216
      const childKey = Key('childKey');
      const fold = DisplayFeature(
        bounds: Rect.fromLTRB(390, 0, 410, 600),
        type: DisplayFeatureType.fold,
        state: DisplayFeatureState.postureHalfOpened,
      );
      // A full-height band at the right edge.
      const band = DisplayFeature(
        bounds: Rect.fromLTRB(760, 0, 800, 600),
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      );

      for (final features in <List<DisplayFeature>>[
        <DisplayFeature>[fold, band],
        <DisplayFeature>[band, fold],
      ]) {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData.fromView(tester.view).copyWith(displayFeatures: features),
            child: const DisplayFeatureSubScreen(
              anchorPoint: Offset.zero,
              child: SizedBox.expand(key: childKey),
            ),
          ),
        );

        final RenderBox renderBox = tester.renderObject(find.byKey(childKey));
        expect(renderBox.size, equals(const Size(390, 600)), reason: '$features');
        expect(renderBox.localToGlobal(Offset.zero), equals(Offset.zero), reason: '$features');
      }
    });

    test('subScreensInBounds with avoidBounds that span the bounds, in any order', () {
      const wantedBounds = Rect.fromLTRB(0, 0, 800, 600);

      const verticalFold = Rect.fromLTRB(390, 0, 410, 600);
      const rightBand = Rect.fromLTRB(760, 0, 800, 600);
      const verticalSubScreens = <Rect>[
        Rect.fromLTRB(0, 0, 390, 600),
        Rect.fromLTRB(410, 0, 760, 600),
      ];
      expect(
        DisplayFeatureSubScreen.subScreensInBounds(wantedBounds, <Rect>[verticalFold, rightBand]),
        unorderedEquals(verticalSubScreens),
      );
      expect(
        DisplayFeatureSubScreen.subScreensInBounds(wantedBounds, <Rect>[rightBand, verticalFold]),
        unorderedEquals(verticalSubScreens),
      );

      const horizontalFold = Rect.fromLTRB(0, 290, 800, 310);
      const bottomBand = Rect.fromLTRB(0, 560, 800, 600);
      const horizontalSubScreens = <Rect>[
        Rect.fromLTRB(0, 0, 800, 290),
        Rect.fromLTRB(0, 310, 800, 560),
      ];
      expect(
        DisplayFeatureSubScreen.subScreensInBounds(wantedBounds, <Rect>[
          horizontalFold,
          bottomBand,
        ]),
        unorderedEquals(horizontalSubScreens),
      );
      expect(
        DisplayFeatureSubScreen.subScreensInBounds(wantedBounds, <Rect>[
          bottomBand,
          horizontalFold,
        ]),
        unorderedEquals(horizontalSubScreens),
      );
    });

    test('subScreensInBounds with two display features inside the bounds', () {
      const wantedBounds = Rect.fromLTRB(0, 0, 800, 600);

      const leftFold = Rect.fromLTRB(250, 0, 270, 600);
      const rightFold = Rect.fromLTRB(530, 0, 550, 600);
      const verticalSubScreens = <Rect>[
        Rect.fromLTRB(0, 0, 250, 600),
        Rect.fromLTRB(270, 0, 530, 600),
        Rect.fromLTRB(550, 0, 800, 600),
      ];
      expect(
        DisplayFeatureSubScreen.subScreensInBounds(wantedBounds, <Rect>[leftFold, rightFold]),
        unorderedEquals(verticalSubScreens),
      );
      // The left fold is outside the sub-screen to the right of the right fold.
      expect(
        DisplayFeatureSubScreen.subScreensInBounds(wantedBounds, <Rect>[rightFold, leftFold]),
        unorderedEquals(verticalSubScreens),
      );

      const topFold = Rect.fromLTRB(0, 190, 800, 210);
      const bottomFold = Rect.fromLTRB(0, 390, 800, 410);
      const horizontalSubScreens = <Rect>[
        Rect.fromLTRB(0, 0, 800, 190),
        Rect.fromLTRB(0, 210, 800, 390),
        Rect.fromLTRB(0, 410, 800, 600),
      ];
      expect(
        DisplayFeatureSubScreen.subScreensInBounds(wantedBounds, <Rect>[topFold, bottomFold]),
        unorderedEquals(horizontalSubScreens),
      );
      // The top fold is outside the sub-screen below the bottom fold.
      expect(
        DisplayFeatureSubScreen.subScreensInBounds(wantedBounds, <Rect>[bottomFold, topFold]),
        unorderedEquals(horizontalSubScreens),
      );
    });

    testWidgets('with non-splitting display features and anchorPoint', (WidgetTester tester) async {
      const childKey = Key('childKey');
      final MediaQueryData mediaQuery = MediaQueryData.fromView(tester.view).copyWith(
        displayFeatures: <DisplayFeature>[
          // Top notch
          const DisplayFeature(
            bounds: Rect.fromLTRB(100, 0, 700, 100),
            type: DisplayFeatureType.cutout,
            state: DisplayFeatureState.unknown,
          ),
          // Bottom notch
          const DisplayFeature(
            bounds: Rect.fromLTRB(100, 500, 700, 600),
            type: DisplayFeatureType.cutout,
            state: DisplayFeatureState.unknown,
          ),
          const DisplayFeature(
            bounds: Rect.fromLTRB(0, 300, 800, 300),
            type: DisplayFeatureType.fold,
            state: DisplayFeatureState.postureFlat,
          ),
        ],
      );

      await tester.pumpWidget(
        MediaQuery(
          data: mediaQuery,
          child: const Directionality(
            textDirection: TextDirection.ltr,
            child: DisplayFeatureSubScreen(child: SizedBox.expand(key: childKey)),
          ),
        ),
      );

      // The display features provided are not wide enough to produce sub-screens
      final RenderBox renderBox = tester.renderObject(find.byKey(childKey));
      expect(renderBox.size.width, equals(800.0));
      expect(renderBox.size.height, equals(600.0));
      expect(renderBox.localToGlobal(Offset.zero), equals(Offset.zero));
    });

    testWidgets('with size 0 display feature in half-opened posture and anchorPoint', (
      WidgetTester tester,
    ) async {
      const childKey = Key('childKey');
      final MediaQueryData mediaQuery = MediaQueryData.fromView(tester.view).copyWith(
        displayFeatures: <DisplayFeature>[
          const DisplayFeature(
            bounds: Rect.fromLTRB(0, 300, 800, 300),
            type: DisplayFeatureType.fold,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ],
      );

      await tester.pumpWidget(
        MediaQuery(
          data: mediaQuery,
          child: const DisplayFeatureSubScreen(
            anchorPoint: Offset(1000, 1000),
            child: SizedBox.expand(key: childKey),
          ),
        ),
      );

      final RenderBox renderBox = tester.renderObject(find.byKey(childKey));
      expect(renderBox.size.width, equals(800.0));
      expect(renderBox.size.height, equals(300.0));
      expect(renderBox.localToGlobal(Offset.zero), equals(const Offset(0, 300)));
    });
  });

  testWidgets('DisplayFeatureSubScreen does not crash at zero area', (WidgetTester tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox.shrink(child: DisplayFeatureSubScreen(child: Text('X'))),
        ),
      ),
    );
    expect(tester.getSize(find.byType(DisplayFeatureSubScreen)), Size.zero);
  });
}
