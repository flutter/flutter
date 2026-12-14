// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

class FooWidgetsLocalizations extends WidgetsLocalizationEn {
  FooWidgetsLocalizations(this.copyButtonLabel);

  @override
  final String copyButtonLabel;
}

class FooWidgetsLocalizationsDelegate extends LocalizationsDelegate<WidgetsLocalizations> {
  const FooWidgetsLocalizationsDelegate({
    this.supportedLanguage = 'en',
    this.copyButtonLabel = 'foo',
  });

  final String supportedLanguage;
  final String copyButtonLabel;

  @override
  bool isSupported(Locale locale) {
    return supportedLanguage == 'allLanguages' || locale.languageCode == supportedLanguage;
  }

  @override
  Future<FooWidgetsLocalizations> load(Locale locale) {
    return SynchronousFuture<FooWidgetsLocalizations>(FooWidgetsLocalizations(copyButtonLabel));
  }

  @override
  bool shouldReload(FooWidgetsLocalizationsDelegate old) => false;
}

Widget buildFrame({
  Locale? locale,
  Iterable<LocalizationsDelegate<dynamic>> delegates = const <LocalizationsDelegate<dynamic>>[
    GlobalWidgetsLocalizations.delegate,
  ],
  required WidgetBuilder buildContent,
  LocaleResolutionCallback? localeResolutionCallback,
  Iterable<Locale> supportedLocales = const <Locale>[Locale('en', 'US'), Locale('es', 'ES')],
}) {
  return WidgetsApp(
    color: const Color(0xFFFFFFFF),
    locale: locale,
    supportedLocales: supportedLocales,
    localizationsDelegates: delegates,
    localeResolutionCallback: localeResolutionCallback,
    onGenerateRoute: (RouteSettings settings) {
      return PageRouteBuilder<void>(
        pageBuilder:
            (BuildContext context, Animation<double> animation, Animation<double> secondary) {
              return buildContent(context);
            },
      );
    },
  );
}

void main() {
  testWidgets('Locale fallbacks', (WidgetTester tester) async {
    final Key textKey = UniqueKey();

    await tester.pumpWidget(
      buildFrame(
        buildContent: (BuildContext context) {
          return Text(WidgetsLocalizations.of(context).copyButtonLabel, key: textKey);
        },
      ),
    );

    expect(tester.widget<Text>(find.byKey(textKey)).data, 'Copy');

    // Unrecognized locale falls back to 'en'
    await tester.binding.setLocale('foo', 'BAR');
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(textKey)).data, 'Copy');

    // Spanish Bolivia locale, falls back to just 'es'
    await tester.binding.setLocale('es', 'BO');
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(textKey)).data, 'Copiar');
  });

  testWidgets("Localizations.override widget tracks parent's locale", (WidgetTester tester) async {
    Widget buildLocaleFrame(Locale locale) {
      return buildFrame(
        locale: locale,
        supportedLocales: <Locale>[locale],
        buildContent: (BuildContext context) {
          return Localizations.override(
            context: context,
            child: Builder(
              builder: (BuildContext context) {
                return Text(WidgetsLocalizations.of(context).copyButtonLabel);
              },
            ),
          );
        },
      );
    }

    await tester.pumpWidget(buildLocaleFrame(const Locale('en', 'US')));
    expect(find.text('Copy'), findsOneWidget);

    await tester.pumpWidget(buildLocaleFrame(const Locale('es', 'ES')));
    await tester.pump();
    expect(find.text('Copiar'), findsOneWidget);
  });

  testWidgets('Localizations.override widget overrides delegate', (WidgetTester tester) async {
    await tester.pumpWidget(
      buildFrame(
        buildContent: (BuildContext context) {
          return Localizations.override(
            context: context,
            delegates: const <LocalizationsDelegate<dynamic>>[FooWidgetsLocalizationsDelegate()],
            child: Builder(
              builder: (BuildContext context) {
                return Text(WidgetsLocalizations.of(context).copyButtonLabel);
              },
            ),
          );
        },
      ),
    );

    expect(find.text('foo'), findsOneWidget);
  });
}
