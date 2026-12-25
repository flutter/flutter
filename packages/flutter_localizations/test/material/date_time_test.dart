// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Locale;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl4x/datetime_format.dart' as intl_datetime;
import 'package:intl4x/locale.dart';

const Map<Object?, Object?> _allowFormattingZone = <Object?, Object?>{#test.allowFormatting: true};

T _withFormatting<T>(T Function() body) => runZoned(body, zoneValues: _allowFormattingZone);

void main() {
  group(GlobalMaterialLocalizations, () {
    test(
      'uses exact locale when exists',
      () => _withFormatting(() async {
        final localizations = await GlobalMaterialLocalizations.delegate.load(
          const ui.Locale('pt', 'PT'),
        ) as GlobalMaterialLocalizations;
        expect(localizations.formatDecimal(10000), '10\u00A0000');
      }),
    );

    test(
      'falls back to language code when exact locale is missing',
      () => _withFormatting(() async {
        final localizations = await GlobalMaterialLocalizations.delegate.load(
          const ui.Locale('pt', 'XX'),
        ) as GlobalMaterialLocalizations;
        expect(localizations.formatDecimal(10000), '10.000');
      }),
    );

    test('fails when neither language code nor exact locale are available', () async {
      await expectLater(() async {
        await GlobalMaterialLocalizations.delegate.load(const ui.Locale('xx', 'XX'));
      }, throwsAssertionError);
    });

    group('formatHour', () {
      Future<String> formatHour(WidgetTester tester, ui.Locale locale, TimeOfDay timeOfDay) async {
        final completer = Completer<String>();
        await tester.pumpWidget(
          MaterialApp(
            supportedLocales: <ui.Locale>[locale],
            locale: locale,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Builder(
              builder: (BuildContext context) {
                completer.complete(MaterialLocalizations.of(context).formatHour(timeOfDay));
                return Container();
              },
            ),
          ),
        );
        return completer.future;
      }

      testWidgets(
        'formats h',
        (WidgetTester tester) => _withFormatting(() async {
          expect(
            await formatHour(
              tester,
              const ui.Locale('en', 'US'),
              const TimeOfDay(hour: 10, minute: 0),
            ),
            '10',
          );
          expect(
            await formatHour(
              tester,
              const ui.Locale('en', 'US'),
              const TimeOfDay(hour: 20, minute: 0),
            ),
            '8',
          );
        }),
      );

      testWidgets(
        'formats HH',
        (WidgetTester tester) => _withFormatting(() async {
          expect(
            await formatHour(tester, const ui.Locale('de'), const TimeOfDay(hour: 9, minute: 0)),
            '09',
          );
          expect(
            await formatHour(tester, const ui.Locale('de'), const TimeOfDay(hour: 20, minute: 0)),
            '20',
          );

          expect(
            await formatHour(
              tester,
              const ui.Locale('en', 'GB'),
              const TimeOfDay(hour: 9, minute: 0),
            ),
            '09',
          );
          expect(
            await formatHour(
              tester,
              const ui.Locale('en', 'GB'),
              const TimeOfDay(hour: 20, minute: 0),
            ),
            '20',
          );
        }),
      );

      testWidgets(
        'formats H',
        (WidgetTester tester) => _withFormatting(() async {
          expect(
            await formatHour(tester, const ui.Locale('es'), const TimeOfDay(hour: 9, minute: 0)),
            '9',
          );
          expect(
            await formatHour(tester, const ui.Locale('es'), const TimeOfDay(hour: 20, minute: 0)),
            '20',
          );

          expect(
            await formatHour(tester, const ui.Locale('fa'), const TimeOfDay(hour: 9, minute: 0)),
            '۹',
          );
          expect(
            await formatHour(tester, const ui.Locale('fa'), const TimeOfDay(hour: 20, minute: 0)),
            '۲۰',
          );
        }),
      );
    });

    group('formatMinute', () {
      test(
        'formats English',
        () => _withFormatting(() async {
          final localizations = await GlobalMaterialLocalizations.delegate.load(
            const ui.Locale('en', 'US'),
          ) as GlobalMaterialLocalizations;
          expect(localizations.formatMinute(const TimeOfDay(hour: 1, minute: 32)), '32');
        }),
      );
    });

    group('formatTimeOfDay', () {
      Future<String> formatTimeOfDay(
        WidgetTester tester,
        ui.Locale locale,
        TimeOfDay timeOfDay,
      ) async {
        final completer = Completer<String>();
        await tester.pumpWidget(
          MaterialApp(
            supportedLocales: <ui.Locale>[locale],
            locale: locale,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Builder(
              builder: (BuildContext context) {
                completer.complete(MaterialLocalizations.of(context).formatTimeOfDay(timeOfDay));
                return Container();
              },
            ),
          ),
        );
        return completer.future;
      }

      testWidgets(
        'formats ${TimeOfDayFormat.h_colon_mm_space_a}',
        (WidgetTester tester) => _withFormatting(() async {
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('en'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '9:32 AM',
          );
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('en'),
              const TimeOfDay(hour: 20, minute: 32),
            ),
            '8:32 PM',
          );
        }),
      );

      testWidgets(
        'formats ${TimeOfDayFormat.HH_colon_mm}',
        (WidgetTester tester) => _withFormatting(() async {
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('de'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '09:32',
          );
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('en', 'ZA'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '09:32',
          );
        }),
      );

      testWidgets(
        'formats ${TimeOfDayFormat.H_colon_mm}',
        (WidgetTester tester) => _withFormatting(() async {
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('es'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '9:32',
          );
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('es'),
              const TimeOfDay(hour: 20, minute: 32),
            ),
            '20:32',
          );

          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('ja'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '9:32',
          );
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('ja'),
              const TimeOfDay(hour: 20, minute: 32),
            ),
            '20:32',
          );
        }),
      );

      testWidgets(
        'formats ${TimeOfDayFormat.HH_dot_mm}',
        (WidgetTester tester) => _withFormatting(() async {
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('fi'),
              const TimeOfDay(hour: 20, minute: 32),
            ),
            '20.32',
          );
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('fi'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '09.32',
          );
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('da'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '09.32',
          );
        }),
      );

      testWidgets(
        'formats ${TimeOfDayFormat.frenchCanadian}',
        (WidgetTester tester) => _withFormatting(() async {
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('fr', 'CA'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '09 h 32',
          );
        }),
      );

      testWidgets(
        'formats ${TimeOfDayFormat.a_space_h_colon_mm}',
        (WidgetTester tester) => _withFormatting(() async {
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('zh'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '上午 9:32',
          );
          expect(
            await formatTimeOfDay(
              tester,
              const ui.Locale('ta'),
              const TimeOfDay(hour: 9, minute: 32),
            ),
            '9:32 AM',
          );
        }),
      );
    });

    group('date formatters', () {
      Future<Map<DateType, String>> formatDate(
        WidgetTester tester,
        ui.Locale locale,
        DateTime dateTime,
      ) async {
        final completer = Completer<Map<DateType, String>>();
        await tester.pumpWidget(
          MaterialApp(
            supportedLocales: <ui.Locale>[locale],
            locale: locale,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Builder(
              builder: (BuildContext context) {
                final MaterialLocalizations localizations = MaterialLocalizations.of(context);
                completer.complete(<DateType, String>{
                  DateType.year: localizations.formatYear(dateTime),
                  DateType.medium: localizations.formatMediumDate(dateTime),
                  DateType.full: localizations.formatFullDate(dateTime),
                  DateType.monthYear: localizations.formatMonthYear(dateTime),
                });
                return Container();
              },
            ),
          ),
        );
        return completer.future;
      }

      testWidgets(
        'formats dates in English',
        (WidgetTester tester) => _withFormatting(() async {
          final Map<DateType, String> formatted = await formatDate(
            tester,
            const ui.Locale('en'),
            DateTime(2018, 8),
          );
          expect(formatted[DateType.year], '2018');
          expect(formatted[DateType.medium], 'Wed, Aug 1');
          expect(formatted[DateType.full], 'Wednesday, August 1, 2018');
          expect(formatted[DateType.monthYear], 'August 2018');
        }),
      );

      testWidgets(
        'formats dates in German',
        (WidgetTester tester) => _withFormatting(() async {
          final Map<DateType, String> formatted = await formatDate(
            tester,
            const ui.Locale('de'),
            DateTime(2018, 8),
          );
          expect(formatted[DateType.year], '2018');
          expect(formatted[DateType.medium], 'Mi., 1. Aug.');
          expect(formatted[DateType.full], 'Mittwoch, 1. August 2018');
          expect(formatted[DateType.monthYear], 'August 2018');
        }),
      );

      testWidgets(
        'formats dates in Serbian',
        (WidgetTester tester) => _withFormatting(() async {
          final Map<DateType, String> formatted = await formatDate(
            tester,
            const ui.Locale('sr'),
            DateTime(2018, 8),
          );
          expect(formatted[DateType.year], '2018.');
          expect(formatted[DateType.medium], 'сре 1. авг');
          expect(formatted[DateType.full], 'среда, 1. август 2018.');
          expect(formatted[DateType.monthYear], 'август 2018.');
        }),
      );

      testWidgets(
        'formats dates in Serbian (Latin)',
        (WidgetTester tester) => _withFormatting(() async {
          final Map<DateType, String> formatted = await formatDate(
            tester,
            const ui.Locale.fromSubtags(languageCode: 'sr', scriptCode: 'Latn'),
            DateTime(2018, 8),
          );
          expect(formatted[DateType.year], '2018.');
          expect(formatted[DateType.medium], 'sre 1. avg');
          expect(formatted[DateType.full], 'sreda, 1. avgust 2018.');
          expect(formatted[DateType.monthYear], 'avgust 2018.');
        }),
      );

      test('formatCompactDate uses full year and round-trips as local DateTime', () async {
        await runZoned(() async {
          final MaterialLocalizations localizations = await GlobalMaterialLocalizations.delegate
              .load(const ui.Locale('en', 'US'));
          final date = DateTime(1920);
          expect(localizations.formatCompactDate(date), '1/1/1920');
          final DateTime? parsed = localizations.parseCompactDate('1/1/1920');
          expect(parsed, date);
          expect(parsed!.isUtc, isFalse);
          expect(localizations.parseCompactDate('1-1-1920'), isNull);
        }, zoneValues: _allowFormattingZone);
      });

      test('uses Gregorian calendar for fa, ps, and th', () async {
        await runZoned(() async {
          final MaterialLocalizations fa = await GlobalMaterialLocalizations.delegate.load(
            const ui.Locale('fa'),
          );
          final MaterialLocalizations ps = await GlobalMaterialLocalizations.delegate.load(
            const ui.Locale('ps'),
          );
          final MaterialLocalizations th = await GlobalMaterialLocalizations.delegate.load(
            const ui.Locale('th'),
          );
          final date = DateTime(2026, 12, 17);
          expect(fa.formatCompactDate(date), '۲۰۲۶/۱۲/۱۷');
          expect(fa.parseCompactDate('۲۰۲۶/۱۲/۱۷'), date);
          expect(fa.formatYear(date), '۲۰۲۶');
          expect(ps.formatCompactDate(date), '۲۰۲۶/۱۲/۱۷');
          expect(ps.parseCompactDate('۲۰۲۶/۱۲/۱۷'), date);
          expect(th.formatCompactDate(date), '17/12/2026');
          expect(th.parseCompactDate('17/12/2026'), date);
          expect(th.formatYear(date), '2026');
        }, zoneValues: _allowFormattingZone);
      });

      test('firstDayOfWeekIndex preserves caller region', () async {
        Future<int> firstDayOf(ui.Locale locale) async {
          final MaterialLocalizations localizations = await GlobalMaterialLocalizations.delegate
              .load(locale);
          return localizations.firstDayOfWeekIndex;
        }

        expect(await firstDayOf(const ui.Locale('en', 'US')), 0);
        expect(await firstDayOf(const ui.Locale('en', 'GB')), 1);
        expect(await firstDayOf(const ui.Locale('en', 'DE')), 1);
        expect(await firstDayOf(const ui.Locale('ar')), 6);
        expect(await firstDayOf(const ui.Locale('ar', 'MA')), 1);
        expect(await firstDayOf(const ui.Locale('ar', 'IL')), 0);
        expect(await firstDayOf(const ui.Locale('pt', 'BR')), 0);
      });

      test('narrowWeekdays preserves grapheme clusters and avoids stub cache poisoning', () async {
        final MaterialLocalizations hi = await GlobalMaterialLocalizations.delegate.load(
          const ui.Locale('hi'),
        );
        // Trigger a read in the default zone (stubbed unless
        // -Dintl4x.brittle_i18n_testing=true) before verifying real output.
        expect(hi.narrowWeekdays, hasLength(7));

        await runZoned(() async {
          expect(hi.narrowWeekdays, <String>['र', 'सो', 'मं', 'बु', 'गु', 'शु', 'श']);
          final MaterialLocalizations bn = await GlobalMaterialLocalizations.delegate.load(
            const ui.Locale('bn'),
          );
          expect(bn.narrowWeekdays, <String>['র', 'সো', 'ম', 'বু', 'বৃ', 'শু', 'শ']);
        }, zoneValues: _allowFormattingZone);
      });
    });
  });

  // Regression test for https://github.com/flutter/flutter/issues/67644.
  // Note: package:intl4x requires no global initialization from
  // GlobalMaterialLocalizations.delegates; this verifies both direct
  // DateTimeFormat usage and loaded MaterialLocalizations output.
  testWidgets(
    'en_US is initialized correctly by Flutter when DateTimeFormat is used',
    (WidgetTester tester) => _withFormatting(() async {
      late intl_datetime.DateTimeFormatter dateFormat;

      await tester.pumpWidget(
        MaterialApp(
          locale: const ui.Locale('en', 'US'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (BuildContext context) {
              dateFormat = intl_datetime.DateTimeFormat.yearMonthDayWeekdayTime(
                locale: Locale.parse('en-US'),
                length: intl_datetime.DateTimeLength.medium,
                timePrecision: intl_datetime.TimePrecision.second,
                yearStyle: intl_datetime.YearStyle.full,
              );
              return Container();
            },
          ),
        ),
      );

      expect(
        dateFormat.format(DateTime(2023, 4, 10, 2, 32)),
        equals('Mon, Apr 10, 2023, 2:32:00\u202fAM'),
      );
    }),
  );

  testWidgets(
    'cy is initialized correctly by Flutter when DateTimeFormat is used',
    (WidgetTester tester) => _withFormatting(() async {
      late intl_datetime.DateTimeFormatter dateFormat;

      await tester.pumpWidget(
        MaterialApp(
          locale: const ui.Locale('cy'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (BuildContext context) {
              dateFormat = intl_datetime.DateTimeFormat.yearMonthDay(
                locale: Locale.parse('cy'),
                length: intl_datetime.DateTimeLength.medium,
              );
              return Container();
            },
          ),
        ),
      );

      expect(dateFormat.format(DateTime(2023, 4, 10, 2, 32)), equals('10 Ebr 2023'));
    }),
  );

  testWidgets(
    'ga is initialized correctly by Flutter when DateTimeFormat is used',
    (WidgetTester tester) => _withFormatting(() async {
      late intl_datetime.DateTimeFormatter dateFormat;

      await tester.pumpWidget(
        MaterialApp(
          locale: const ui.Locale('ga'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (BuildContext context) {
              dateFormat = intl_datetime.DateTimeFormat.yearMonthDay(
                locale: Locale.parse('ga'),
                length: intl_datetime.DateTimeLength.medium,
              );
              return Container();
            },
          ),
        ),
      );

      expect(dateFormat.format(DateTime(2023, 4, 10, 2, 32)), equals('10 Aib 2023'));
    }),
  );

  // Regression test for https://github.com/flutter/flutter/issues/187767.
  testWidgets(
    'ar is initialized correctly when DateTimeFormat is used',
    (WidgetTester tester) => _withFormatting(() async {
      late intl_datetime.DateTimeFormatter dateFormat;

      await tester.pumpWidget(
        MaterialApp(
          locale: const ui.Locale('ar'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (BuildContext context) {
              dateFormat = intl_datetime.DateTimeFormat.time(
                locale: Locale.parse('ar'),
                timePrecision: intl_datetime.TimePrecision.minute,
              );
              return Container();
            },
          ),
        ),
      );

      expect(dateFormat.format(DateTime(2026, 1, 1, 20, 30)), equals('٨:٣٠ م'));
    }),
  );
}

enum DateType { year, medium, full, monthYear }
