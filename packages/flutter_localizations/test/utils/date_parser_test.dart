// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_localizations/src/utils/date_parser.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl4x/calendar.dart' as intl_calendar;
import 'package:intl4x/datetime_format.dart' as intl_datetime;
import 'package:intl4x/locale.dart' as intl_locale;

const bool _allowBrittleI18nTesting = bool.fromEnvironment('intl4x.brittle_i18n_testing');

intl_datetime.DateTimeFormatter _compactFormatter(
  String tag, {
  intl_datetime.YearStyle yearStyle = intl_datetime.YearStyle.full,
  bool gregorian = true,
}) {
  intl_locale.Locale locale = intl_locale.Locale.parse(tag);
  if (gregorian) {
    locale = locale.withCalendar(intl_calendar.Calendar.gregorian);
  }
  return intl_datetime.DateTimeFormat.yearMonthDay(
    locale: locale,
    length: intl_datetime.DateTimeLength.short,
    yearStyle: yearStyle,
  );
}

void _withFormatting(void Function() body) {
  runZoned(body, zoneValues: const <Object?, Object?>{#test.allowFormatting: true});
}

void main() {
  test('returns local DateTime and validates calendar bounds', () {
    _withFormatting(() {
      final intl_datetime.DateTimeFormatter en = _compactFormatter('en-US');
      final DateTime? parsed = DateParser.parse('12/17/2026', en);
      expect(parsed, DateTime(2026, 12, 17));
      expect(parsed!.isUtc, isFalse);

      expect(DateParser.parse('2/29/2024', en), DateTime(2024, 2, 29));
      expect(DateParser.parse('2/29/2000', en), DateTime(2000, 2, 29));
      expect(DateParser.parse('2/29/2026', en), isNull);
      expect(DateParser.parse('2/29/1900', en), isNull);
      expect(DateParser.parse('4/31/2026', en), isNull);
      expect(DateParser.parse('0/10/2026', en), isNull);
      expect(DateParser.parse('13/10/2026', en), isNull);
      expect(DateParser.parse('12/0/2026', en), isNull);
      expect(DateParser.parse('12/17/0000', en), isNull);
      expect(DateParser.parse('12/17/0', en), isNull);
      expect(DateParser.parse('12/17/275761', en), isNull);
      expect(DateParser.parse('12/17/99999999999999999999', en), isNull);
      expect(DateParser.parse(null, en), isNull);
      expect(DateParser.parse('', en), isNull);
    });
  });

  test('enforces exact separators and boundaries', () {
    _withFormatting(() {
      final intl_datetime.DateTimeFormatter en = _compactFormatter('en-US');
      for (final invalid in const <String>[
        '12-17-2026',
        '12.17.2026',
        '12 17 2026',
        '12abc17def2026',
        'foo 12/17/2026 bar',
        '  12/17/2026  ',
        '12/17/2026/extra',
        '12/17/2026\n',
        '-12/17/2026',
        '12/17/-100',
        '12//17/2026',
      ]) {
        expect(DateParser.parse(invalid, en), isNull, reason: 'Expected rejection for "$invalid"');
      }
    });
  });

  test('expands two-digit years only for two-digit year formats with -80..+20 window', () {
    _withFormatting(() {
      final intl_datetime.DateTimeFormatter full = _compactFormatter('en-US');
      expect(DateParser.parse('01/01/20', full), DateTime(20));
      expect(DateParser.parse('01/01/1920', full), DateTime(1920));

      final intl_datetime.DateTimeFormatter twoDigit = _compactFormatter(
        'en-US',
        yearStyle: intl_datetime.YearStyle.auto,
      );
      expect(DateParser.parse('01/01/46', twoDigit, currentYear: 2026), DateTime(2046));
      expect(DateParser.parse('01/01/47', twoDigit, currentYear: 2026), DateTime(1947));
      expect(DateParser.parse('01/01/02', twoDigit, currentYear: 2085), DateTime(2102));
      expect(DateParser.parse('01/01/05', twoDigit, currentYear: 2085), DateTime(2105));
      expect(DateParser.parse('01/01/06', twoDigit, currentYear: 2085), DateTime(2006));
      expect(DateParser.parse('01/01/99', twoDigit, currentYear: 2005), DateTime(1999));
      expect(DateParser.parse('01/01/0020', twoDigit, currentYear: 2026), DateTime(20));
      expect(DateParser.parse('01/01/5', twoDigit, currentYear: 2026), DateTime(5));
    });
  });

  test('round-trips non-Latin digits and special-separator Gregorian locales', () {
    _withFormatting(() {
      final sample = DateTime(2026, 3, 9);
      for (final tag in const <String>[
        'en-US',
        'de-DE',
        'ja',
        'ar',
        'ar-EG',
        'ar-SA',
        'as',
        'bn',
        'fa',
        'mr',
        'my',
        'ne',
        'ps',
        'th',
        'bg',
        'mk',
        'cs',
        'ko',
        'ky',
        'ug',
        'lv',
      ]) {
        final intl_datetime.DateTimeFormatter formatter = _compactFormatter(tag);
        final String formatted = formatter.format(sample);
        expect(
          DateParser.parse(formatted, formatter),
          sample,
          reason: 'Failed round-trip for $tag ("$formatted")',
        );
      }

      // ASCII digits are also accepted in non-Latin locales and Arabic-Indic in `ar`.
      expect(DateParser.parse('2026/3/9', _compactFormatter('fa')), sample);
      expect(DateParser.parse('٩\u200f/٣\u200f/٢٠٢٦', _compactFormatter('ar')), sample);

      // Non-Gregorian formatter returns null rather than misparsing.
      final intl_datetime.DateTimeFormatter thBuddhist = _compactFormatter('th', gregorian: false);
      expect(DateParser.parse(thBuddhist.format(sample), thBuddhist), isNull);
    });
  });

  test('does not poison pattern cache in intl4x test stub mode', () {
    final intl_datetime.DateTimeFormatter en = _compactFormatter('en-US');
    if (!_allowBrittleI18nTesting) {
      expect(DateParser.parse('12/17/2026', en), isNull);
      expect(DateParser.parse('2026/12/17', en), isNull);
    }
    _withFormatting(() {
      expect(DateParser.parse('12/17/2026', en), DateTime(2026, 12, 17));
    });
    if (!_allowBrittleI18nTesting) {
      expect(DateParser.parse('12/17/2026', en), isNull);
    }
  });
}
