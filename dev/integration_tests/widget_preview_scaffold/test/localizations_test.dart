// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:cupertino_ui/cupertino_ui.dart';
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart'
    as legacy_cupertino
    show DefaultCupertinoLocalizations;
// ignore: deprecated_member_use
import 'package:flutter/material.dart'
    as legacy_material
    show DefaultMaterialLocalizations;
import 'package:flutter/widget_previews.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart';
import 'package:widget_preview_scaffold/src/widget_preview_rendering.dart'
    hide PreviewWidget;

import 'utils/localizations_utils.dart';
import 'utils/widget_preview_scaffold_test_utils.dart';

const _kDefaultLocale = Locale('en', 'US');
const _kSpanishLocale = Locale('es');
const _kPreviewWidth = 220.0;

PreviewLocalizationsData _explicitSpanishLocalizations() => forLocale('es');

void expectLocalization<T extends AppLocalizations?>({
  required BuildContext context,
  required PreviewLocalizationsData? expected,
}) {
  final AppLocalizations? actual = AppLocalizations.of(context);
  expect(actual, isA<T>());
  if (expected == null) {
    expect(actual, isNull);
  }
  expect(actual!.localeName, expected!.locale?.languageCode);
  expect(
    AppLocalizations.localizationsDelegates,
    expected.localizationsDelegates,
  );
}

WidgetPreviewerWidgetScaffolding previewForLocalizations({
  required Key key,
  PreviewLocalizations? previewLocalizationsData,
}) {
  final controller = FakeWidgetPreviewScaffoldController();
  return WidgetPreviewerWidgetScaffolding(
    child: WidgetPreviewWidget(
      controller: controller,
      preview: WidgetPreview.test(
        builder: () => Text('Foo', key: key),
        previewData: Preview(localizations: previewLocalizationsData),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'Localization data is correctly propagated down to the previewed widget',
    (tester) async {
      final key = GlobalKey();
      PreviewLocalizationsData previewLocalizationsData = forLocale('en');

      // Check that both en and es localizations are available to the previewed widget.
      WidgetPreviewerWidgetScaffolding widgetPreview = previewForLocalizations(
        key: key,
        previewLocalizationsData: () => previewLocalizationsData,
      );
      await tester.pumpWidget(widgetPreview);

      expectLocalization<AppLocalizationsEn>(
        context: key.currentContext!,
        expected: previewLocalizationsData,
      );

      previewLocalizationsData = forLocale('es');
      widgetPreview = previewForLocalizations(
        key: key,
        previewLocalizationsData: () => previewLocalizationsData,
      );
      await tester.pumpWidget(widgetPreview);

      expectLocalization<AppLocalizationsEs>(
        context: key.currentContext!,
        expected: previewLocalizationsData,
      );
    },
  );

  test(
    'WidgetPreview falls back to default en_US localizations only when preview.localizations is null',
    () {
      final WidgetPreview fallbackPreview = makeTestPreview(
        functionName: 'myPreview',
        packageName: 'foo',
        previewFunction: () => const Text('Hello'),
      );

      expect(fallbackPreview.localizations.locale, _kDefaultLocale);
      expect(
        fallbackPreview.localizations.localizationsDelegates,
        containsAll(<LocalizationsDelegate<Object?>>[
          DefaultMaterialLocalizations.delegate,
          DefaultCupertinoLocalizations.delegate,
          DefaultWidgetsLocalizations.delegate,
          legacy_material.DefaultMaterialLocalizations.delegate,
          legacy_cupertino.DefaultCupertinoLocalizations.delegate,
        ]),
      );

      final WidgetPreview explicitPreview = makeTestPreview(
        functionName: 'spanishPreview',
        packageName: 'foo',
        previewData: const Preview(
          localizations: _explicitSpanishLocalizations,
        ),
        previewFunction: () => const Text('Hola'),
      );
      expect(explicitPreview.localizations.locale, _kSpanishLocale);
    },
  );

  testWidgets(
    'bare Material TextField and CupertinoTextField render with default localizations',
    (WidgetTester tester) async {
      final controller = FakeWidgetPreviewScaffoldController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        WidgetPreviewerWidgetScaffolding(
          child: Column(
            children: <Widget>[
              WidgetPreviewWidget(
                controller: controller,
                preview: makeTestPreview(
                  functionName: 'bareTextField',
                  packageName: 'foo',
                  previewFunction: () => const Material(
                    child: SizedBox(width: _kPreviewWidth, child: TextField()),
                  ),
                ),
              ),
              WidgetPreviewWidget(
                controller: controller,
                preview: makeTestPreview(
                  functionName: 'bareCupertinoTextField',
                  packageName: 'foo',
                  previewFunction: () => const SizedBox(
                    width: _kPreviewWidth,
                    child: CupertinoTextField(),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(CupertinoTextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'typed text');
      await tester.pump();
      expect(find.text('typed text'), findsOneWidget);
    },
  );
}
