// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:cupertino_ui/cupertino_ui.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as legacy_material show Theme;
import 'package:flutter/widget_previews.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:widget_preview_scaffold/src/controls.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart';
import 'package:widget_preview_scaffold/src/widget_preview_rendering.dart';

import 'utils/widget_preview_scaffold_test_utils.dart';

// Applies localization theming allowing for direct comparison of `themeData` against the theme
// data retreived from the tree.
ThemeData localizeThemeData(ThemeData themeData) {
  return ThemeData.localize(
    themeData,
    themeData.typography.geometryThemeFor(ScriptCategory.englishLike),
  );
}

// Resolves `themeData` so it can be directly compared against the theme data retreived from the
// tree.
CupertinoThemeData resolveCupertinoThemeData(
  BuildContext context,
  CupertinoThemeData themeData,
) {
  return themeData.resolveFrom(context);
}

void expectTheme({
  required BuildContext context,
  required ThemeData materialTheme,
  required CupertinoThemeData cupertinoTheme,
}) {
  ThemeData actualMaterialTheme = Theme.of(context);
  CupertinoThemeData actualCupertinoTheme = CupertinoTheme.of(context);
  expect(actualMaterialTheme, localizeThemeData(materialTheme));
  expect(
    actualCupertinoTheme,
    resolveCupertinoThemeData(context, cupertinoTheme),
  );
}

WidgetPreviewerWidgetScaffolding previewForBrightness({
  required Key key,
  Brightness? brightness,
  Brightness? platformBrightness,
  PreviewTheme? previewTheme,
}) {
  final controller = FakeWidgetPreviewScaffoldController();
  return WidgetPreviewerWidgetScaffolding(
    platformBrightness: platformBrightness ?? Brightness.light,
    child: WidgetPreviewWidget(
      controller: controller,
      preview: WidgetPreview.test(
        builder: () => Text('Foo', key: key),
        previewData: Preview(theme: previewTheme, brightness: brightness),
      ),
    ),
  );
}

final class TestMaterialPreviewThemeData extends PreviewThemeData {
  const TestMaterialPreviewThemeData({this.light, this.dark});

  final ThemeData? light;
  final ThemeData? dark;

  @override
  Widget apply(BuildContext context, Widget child) {
    final Brightness brightness = MediaQuery.platformBrightnessOf(context);
    final ThemeData? theme = brightness == Brightness.light ? light : dark;
    if (theme != null) {
      return Theme(data: theme, child: child);
    }
    return child;
  }
}

final class TestCupertinoPreviewThemeData extends PreviewThemeData {
  const TestCupertinoPreviewThemeData({this.light, this.dark});

  final CupertinoThemeData? light;
  final CupertinoThemeData? dark;

  @override
  Widget apply(BuildContext context, Widget child) {
    final Brightness brightness = MediaQuery.platformBrightnessOf(context);
    final CupertinoThemeData? theme = brightness == Brightness.light
        ? light
        : dark;
    if (theme != null) {
      return CupertinoTheme(data: theme, child: child);
    }
    return child;
  }
}

final TestMaterialPreviewThemeData materialPreviewTheme =
    TestMaterialPreviewThemeData(
      light: ThemeData.light().copyWith(primaryColor: Colors.red),
      dark: ThemeData.dark().copyWith(primaryColor: Colors.blue),
    );

final TestCupertinoPreviewThemeData cupertinoPreviewTheme =
    TestCupertinoPreviewThemeData(
      light: CupertinoThemeData(
        brightness: Brightness.light,
        primaryColor: Colors.yellow,
      ),
      dark: CupertinoThemeData(
        brightness: Brightness.dark,
        primaryColor: Colors.green,
      ),
    );

final PreviewThemeData previewThemeData = MultiPreviewThemeData([
  materialPreviewTheme,
  cupertinoPreviewTheme,
]);

void main() {
  testWidgets('Theming is correctly propagated down to the previewed widget', (
    tester,
  ) async {
    final key = GlobalKey();

    // Check that both Material and Cupertino light themes are available to the previewed widget.
    WidgetPreviewerWidgetScaffolding widgetPreview = previewForBrightness(
      key: key,
      brightness: Brightness.light,
      previewTheme: () => previewThemeData,
    );
    await tester.pumpWidget(widgetPreview);

    expectTheme(
      context: key.currentContext!,
      materialTheme: materialPreviewTheme.light!,
      cupertinoTheme: cupertinoPreviewTheme.light!,
    );

    // Check that both Material and Cupertino dark themes are available to the previewed widget.
    widgetPreview = previewForBrightness(
      key: key,
      brightness: Brightness.dark,
      previewTheme: () => previewThemeData,
    );
    await tester.pumpWidget(widgetPreview);

    expectTheme(
      context: key.currentContext!,
      materialTheme: materialPreviewTheme.dark!,
      cupertinoTheme: cupertinoPreviewTheme.dark!,
    );
  });

  testWidgets('Default theme is used if no preview theme is specified', (
    tester,
  ) async {
    final key = GlobalKey();
    // Check that both Material and Cupertino light themes are available to the previewed widget.
    WidgetPreviewerWidgetScaffolding widgetPreview = previewForBrightness(
      key: key,
      brightness: Brightness.light,
    );
    await tester.pumpWidget(widgetPreview);

    expectTheme(
      context: key.currentContext!,
      materialTheme: ThemeData.light(),
      cupertinoTheme: MaterialBasedCupertinoThemeData(
        materialTheme: ThemeData.light(),
      ),
    );
    expect(
      legacy_material.Theme.of(key.currentContext!).brightness,
      Brightness.light,
    );

    // Check that both Material and Cupertino dark themes are available to the previewed widget.
    widgetPreview = previewForBrightness(key: key, brightness: Brightness.dark);
    await tester.pumpWidget(widgetPreview);

    expectTheme(
      context: key.currentContext!,
      materialTheme: ThemeData.dark(),
      cupertinoTheme: MaterialBasedCupertinoThemeData(
        materialTheme: ThemeData.dark(),
      ),
    );
    expect(
      legacy_material.Theme.of(key.currentContext!).brightness,
      Brightness.dark,
    );
  });

  testWidgets(
    'Default preview theme does not inherit dark MaterialApp CupertinoTheme from scaffold',
    (tester) async {
      final key = GlobalKey();
      await pumpTestScaffold(
        tester,
        disableSelectedFileFilter: true,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            functionName: 'lightPreview',
            previewData: const Preview(brightness: Brightness.light),
            previewFunction: () => Text('Light', key: key),
          ),
        ],
      );

      expectTheme(
        context: key.currentContext!,
        materialTheme: ThemeData.light(),
        cupertinoTheme: MaterialBasedCupertinoThemeData(
          materialTheme: ThemeData.light(),
        ),
      );
      expect(
        legacy_material.Theme.of(key.currentContext!).brightness,
        Brightness.light,
      );
    },
  );

  testWidgets('$BrightnessToggleButton correctly toggles preview brightness', (
    tester,
  ) async {
    final key = GlobalKey();

    // Check that both Material and Cupertino light themes are available to the previewed widget.
    WidgetPreviewerWidgetScaffolding widgetPreview = previewForBrightness(
      key: key,
      brightness: Brightness.light,
      previewTheme: () => previewThemeData,
    );
    await tester.pumpWidget(widgetPreview);

    final Finder brightnessToggle = find.byType(BrightnessToggleButton);
    expect(brightnessToggle, findsOne);
    expect(find.byTooltip('Switch to dark mode'), findsOne);
    final WidgetPreviewWidgetState state = tester
        .state<WidgetPreviewWidgetState>(find.byWidget(widgetPreview.child));
    expect(state.brightnessListenable.value, Brightness.light);

    expectTheme(
      context: key.currentContext!,
      materialTheme: materialPreviewTheme.light!,
      cupertinoTheme: cupertinoPreviewTheme.light!,
    );

    // Toggle to dark mode.
    await tester.tap(brightnessToggle);
    await tester.pumpAndSettle();

    expect(brightnessToggle, findsOne);
    expect(find.byTooltip('Switch to light mode'), findsOne);
    expect(state.brightnessListenable.value, Brightness.dark);

    // Check that both Material and Cupertino dark themes are available to the previewed widget.
    expectTheme(
      context: key.currentContext!,
      materialTheme: materialPreviewTheme.dark!,
      cupertinoTheme: cupertinoPreviewTheme.dark!,
    );
  });

  testWidgets(
    "Updated brightness property doesn't override state set by $BrightnessToggleButton",
    (tester) async {
      final key = GlobalKey();

      // Start with no explicit brightness set. This should use the system brightness (light).
      WidgetPreviewerWidgetScaffolding widgetPreview = previewForBrightness(
        key: key,
        previewTheme: () => previewThemeData,
      );
      await tester.pumpWidget(widgetPreview);

      final Finder brightnessToggle = find.byType(BrightnessToggleButton);
      final WidgetPreviewWidgetState state = tester
          .state<WidgetPreviewWidgetState>(find.byWidget(widgetPreview.child));

      void expectLightMode() {
        expect(brightnessToggle, findsOne);
        expect(find.byTooltip('Switch to dark mode'), findsOne);

        expect(state.brightnessListenable.value, Brightness.light);

        expectTheme(
          context: key.currentContext!,
          materialTheme: materialPreviewTheme.light!,
          cupertinoTheme: cupertinoPreviewTheme.light!,
        );
      }

      void expectDarkMode() {
        expect(brightnessToggle, findsOne);
        expect(find.byTooltip('Switch to light mode'), findsOne);

        expect(state.brightnessListenable.value, Brightness.dark);

        expectTheme(
          context: key.currentContext!,
          materialTheme: materialPreviewTheme.dark!,
          cupertinoTheme: cupertinoPreviewTheme.dark!,
        );
      }

      // We start in light mode.
      expectLightMode();

      // Switch to dark mode in the preview.
      await tester.tap(brightnessToggle);
      await tester.pumpAndSettle();
      expectDarkMode();

      // Set an initial brightness for the preview to 'light'.
      widgetPreview = previewForBrightness(
        key: key,
        previewTheme: () => previewThemeData,
        brightness: Brightness.light,
      );
      await tester.pumpWidget(widgetPreview);

      // Confirm that the initial brightness is set to light but that the preview is still using
      // dark mode since the theme was changed manually via the UI.
      expect(state.widget.preview.brightness, Brightness.light);
      expectDarkMode();

      // Manually switch back to light mode.
      await tester.tap(brightnessToggle);
      await tester.pumpAndSettle();
      expectLightMode();

      // The preview brightness is now light, matching the current platform brightness.
      // Change the platform brightness to `dark` and remove the initial brightness, which should
      // cause the preview to use the dark theme.
      widgetPreview = previewForBrightness(
        key: key,
        previewTheme: () => previewThemeData,
        brightness: Brightness.dark,
      );
      await tester.pumpWidget(widgetPreview);
      expectDarkMode();
    },
  );

  Future<void> pumpPreview(WidgetTester tester, WidgetBuilder builder) async {
    final controller = FakeWidgetPreviewScaffoldController(
      previews: [
        WidgetPreview.test(
          builder: () => Builder(builder: builder),
          previewData: Preview(),
        ),
      ],
    );

    await controller.initialize();
    if (controller.filterBySelectedFileListenable.value) {
      await controller.toggleFilterBySelectedFile();
    }

    await tester.pumpWidget(TestWidgetPreviewScaffold(controller: controller));
    await tester.pumpAndSettle();
  }

  testWidgets('Previewed MaterialApp ListTileTheme is not overridden', (
    tester,
  ) async {
    Color? tileColor;

    await pumpPreview(
      tester,
      (_) => MaterialApp(
        theme: ThemeData(
          listTileTheme: const ListTileThemeData(tileColor: Colors.red),
        ),
        home: Builder(
          builder: (context) {
            tileColor = ListTileTheme.of(context).tileColor;
            return const SizedBox();
          },
        ),
      ),
    );

    expect(tileColor, Colors.red);
  });

  testWidgets(
    'ListTileTheme does not leak into previewed widgets without MaterialApp',
    (tester) async {
      bool builderRan = false;
      Color? inheritedTileColor;

      await pumpPreview(tester, (context) {
        builderRan = true;
        inheritedTileColor = ListTileTheme.of(context).tileColor;
        return const SizedBox();
      });

      expect(builderRan, isTrue);
      expect(inheritedTileColor, isNull);
    },
  );

  testWidgets(
    'SwitchListTile in preview has transparent background by default',
    (tester) async {
      await pumpPreview(
        tester,
        (_) => MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.green,
            body: Center(child: SwitchListTile(value: true, onChanged: (_) {})),
          ),
        ),
      );

      final switchListTileFinder = find.byType(SwitchListTile);
      expect(switchListTileFinder, findsOneWidget);

      final inkFinder = find.descendant(
        of: switchListTileFinder,
        matching: find.byType(Ink),
      );
      expect(inkFinder, findsOneWidget);

      final ink = tester.widget<Ink>(inkFinder);
      expect(
        ink.decoration,
        isA<ShapeDecoration>().having(
          (decoration) => decoration.color,
          'color',
          Colors.transparent,
        ),
      );
    },
  );
}
