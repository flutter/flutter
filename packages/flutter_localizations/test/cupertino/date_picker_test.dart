// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

const Map<Object?, Object?> _allowFormattingZone = <Object?, Object?>{#test.allowFormatting: true};

T _withFormatting<T>(T Function() body) => runZoned(body, zoneValues: _allowFormattingZone);

void main() {
  testWidgets(
    'Test correct month form for CupertinoDatePicker in monthYear mode',
    (WidgetTester tester) => _withFormatting(() async {
      await tester.pumpWidget(
        CupertinoApp(
          home: CupertinoPageScaffold(
            child: Center(
              child: CupertinoDatePicker(
                initialDateTime: DateTime(2023, 5),
                onDateTimeChanged: (_) {},
                mode: CupertinoDatePickerMode.monthYear,
              ),
            ),
          ),
          supportedLocales: const <Locale>[Locale('ru', 'RU')],
          localizationsDelegates: GlobalCupertinoLocalizations.delegates,
        ),
      );

      expect(find.text('Май'), findsWidgets);
    }),
  );

  testWidgets(
    'Test correct month form for CupertinoDatePicker in date mode',
    (WidgetTester tester) => _withFormatting(() async {
      await tester.pumpWidget(
        CupertinoApp(
          home: CupertinoPageScaffold(
            child: Center(
              child: CupertinoDatePicker(
                initialDateTime: DateTime(2023, 5),
                onDateTimeChanged: (_) {},
                mode: CupertinoDatePickerMode.date,
              ),
            ),
          ),
          supportedLocales: const <Locale>[Locale('ru', 'RU')],
          localizationsDelegates: GlobalCupertinoLocalizations.delegates,
        ),
      );

      expect(find.text('мая'), findsWidgets);
    }),
  );

  test('datePickerMonth strips day tokens cleanly and preserves Gregorian calendar', () async {
    Future<CupertinoLocalizations> load(Locale locale) =>
        GlobalCupertinoLocalizations.delegate.load(locale);

    final CupertinoLocalizations en = await load(const Locale('en', 'US'));
    // In stub mode (when -Dintl4x.brittle_i18n_testing is false), months must
    // still be non-empty and must not poison the cache for real formatting.
    expect(en.datePickerMonth(1), isNotEmpty);

    await runZoned(() async {
      expect(en.datePickerMonth(1), 'January');
      final CupertinoLocalizations ca = await load(const Locale('ca'));
      expect(ca.datePickerMonth(1), 'gener');
      expect(ca.datePickerMonth(4), 'abril');
      expect(ca.datePickerMonth(8), 'agost');
      expect(ca.datePickerMonth(10), 'octubre');

      expect((await load(const Locale('es', 'HN'))).datePickerMonth(1), 'enero');
      expect((await load(const Locale('ky'))).datePickerMonth(1), 'январь');
      expect((await load(const Locale('ug'))).datePickerMonth(1), 'يانۋار');
      expect((await load(const Locale('uz'))).datePickerMonth(1), 'yanvar');
      expect((await load(const Locale('eu'))).datePickerMonth(1), 'urtarrilaren');
      expect((await load(const Locale('lt'))).datePickerMonth(1), 'sausio');
      expect((await load(const Locale('ja'))).datePickerMonth(1), '1月');
      expect((await load(const Locale('ko'))).datePickerMonth(1), '1월');
      expect((await load(const Locale('fa'))).datePickerMonth(1), 'ژانویه');
      expect((await load(const Locale('th'))).datePickerMonth(1), 'มกราคม');

      expect((await load(const Locale('az'))).datePickerStandaloneMonth(6), 'İyun');
      expect((await load(const Locale('ru', 'RU'))).datePickerStandaloneMonth(5), 'Май');
      expect(en.datePickerDayOfMonth(15, DateTime.monday), 'Mon 15');
      expect(en.datePickerDayOfMonth(15, DateTime.sunday), 'Sun 15');
      expect(en.datePickerDayOfMonth(15), '15');
      expect(en.datePickerYear(2024), '2024');
      expect((await load(const Locale('ja'))).datePickerYear(2024), '2024年');
      expect((await load(const Locale('fa'))).datePickerYear(2024), '۲۰۲۴');
      expect((await load(const Locale('th'))).datePickerYear(2024), '2024');
    }, zoneValues: _allowFormattingZone);
  });
}
