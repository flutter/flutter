// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

library;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:intl4x/case_mapping.dart' hide Locale;
import 'package:intl4x/datetime_format.dart' as intl_datetime;
import 'package:intl4x/locale.dart' as intl_locale;
import 'package:intl4x/number_format.dart' as intl_number;

import 'l10n/generated_cupertino_localizations.dart';
import 'utils/plural_rules.dart' as plural_rules;
import 'widgets_localizations.dart';

// Examples can assume:
// // ignore_for_file: deprecated_member_use
// import 'package:flutter_localizations/flutter_localizations.dart';
// import 'package:flutter/cupertino.dart';

/// Implementation of localized strings for Cupertino widgets using the `intl`
/// package for date and time formatting.
///
/// Further localization of strings beyond date time formatting are provided
/// by language specific subclasses of [GlobalCupertinoLocalizations].
///
/// ## Supported languages
///
/// This class supports locales with the following [Locale.languageCode]s:
///
/// {@macro flutter.localizations.cupertino.languages}
///
/// This list is available programmatically via [kCupertinoSupportedLanguages].
///
/// ## Sample code
///
/// To include the localizations provided by this class in a [CupertinoApp],
/// add [GlobalCupertinoLocalizations.delegates] to
/// [CupertinoApp.localizationsDelegates], and specify the locales your
/// app supports with [CupertinoApp.supportedLocales]:
///
/// ```dart
/// const CupertinoApp(
///   localizationsDelegates: GlobalCupertinoLocalizations.delegates,
///   supportedLocales: <Locale>[
///     Locale('en', 'US'), // American English
///     Locale('he', 'IL'), // Israeli Hebrew
///     // ...
///   ],
///   // ...
/// )
/// ```
///
/// See also:
///
///  * [DefaultCupertinoLocalizations], which provides US English localizations
///    for Cupertino widgets.
@Deprecated(
  'Use GlobalCupertinoLocalizations from package:cupertino_ui/cupertino_ui.dart instead. '
  'This feature was deprecated after v3.47.0-0.0.pre.',
)
abstract class GlobalCupertinoLocalizations implements CupertinoLocalizations {
  /// Initializes an object that defines the Cupertino widgets' localized
  /// strings for the given `localeName`.
  ///
  /// The remaining '*Format' arguments uses the intl package to provide
  /// [DateFormat] configurations for the `localeName`.
  @Deprecated(
    'Use GlobalCupertinoLocalizations from package:cupertino_ui/cupertino_ui.dart instead. '
    'This feature was deprecated after v3.47.0-0.0.pre.',
  )
  const GlobalCupertinoLocalizations({
    required this._localeName,
    required this._fullYearFormat,
    required this._dayFormat,
    required this._weekdayFormat,
    required this._mediumDateFormat,
    required this._singleDigitHourFormat,
    required this._singleDigitMinuteFormat,
    required this._doubleDigitMinuteFormat,
    required this._singleDigitSecondFormat,
    required this._decimalFormat,
  });

  final String _localeName;
  final intl_datetime.DateTimeFormatterStandalone _fullYearFormat;
  final intl_datetime.DateTimeFormatter _dayFormat;
  final intl_datetime.DateTimeFormatter _weekdayFormat;
  final intl_datetime.DateTimeFormatter _mediumDateFormat;
  final intl_number.NumberFormat _singleDigitHourFormat;
  final intl_number.NumberFormat _singleDigitMinuteFormat;
  final intl_number.NumberFormat _doubleDigitMinuteFormat;
  final intl_number.NumberFormat _singleDigitSecondFormat;
  final intl_number.NumberFormat _decimalFormat;

  @override
  String datePickerYear(int yearIndex) {
    return _fullYearFormat.format(DateTime.utc(yearIndex));
  }

  static final Map<String, List<String>> _monthsCache = <String, List<String>>{};
  static final Map<String, List<String>> _standaloneMonthsCache = <String, List<String>>{};

  List<String> _getMonths() {
    // TODO(intl4x): Replace with in-context month symbols or formatToParts()
    // once available in intl4x/icu4x.
    return _monthsCache.putIfAbsent(_localeName, () {
      final intl_locale.Locale intlLocale = intl_locale.Locale.parse(
        _localeName.replaceAll('_', '-'),
      );
      final intl_datetime.DateTimeFormatter mdFormatter = intl_datetime.DateTimeFormat.monthDay(
        locale: intlLocale,
        length: intl_datetime.DateTimeLength.long,
      );
      final intl_datetime.DateTimeFormatter dFormatter = intl_datetime.DateTimeFormat.day(
        locale: intlLocale,
      );
      return List<String>.unmodifiable(
        List<String>.generate(12, (int index) {
          final DateTime date = DateTime.utc(2026, index + 1, 15);
          final String mdStr = mdFormatter.format(date);
          final String dStr = dFormatter.format(date);
          final String stripped = mdStr
              .replaceAll(dStr, '')
              .replaceAll(
                RegExp(
                  r'^[\s,.\u200f\u200e\u202f\u200b\u200c\u200d]+|[\s,.\u200f\u200e\u202f\u200b\u200c\u200d]+$',
                ),
                '',
              )
              .replaceFirst(RegExp(r'^de\s+'), '');
          return stripped;
        }),
      );
    });
  }

  List<String> _getStandaloneMonths() {
    return _standaloneMonthsCache.putIfAbsent(_localeName, () {
      final intl_locale.Locale intlLocale = intl_locale.Locale.parse(
        _localeName.replaceAll('_', '-'),
      );
      final intl_datetime.DateTimeFormatterStandalone formatter =
          intl_datetime.DateTimeFormat.month(
            locale: intlLocale,
            length: intl_datetime.DateTimeLength.long,
          );
      return List<String>.unmodifiable(
        List<String>.generate(12, (int index) => formatter.format(DateTime.utc(2026, index + 1))),
      );
    });
  }

  @override
  String datePickerMonth(int monthIndex) {
    return _getMonths()[monthIndex - 1];
  }

  @override
  String datePickerStandaloneMonth(int monthIndex) {
    // TODO(intl4x): Replace with TitlecaseMapper / toBeginningOfSentenceCase
    // once exposed in intl4x.
    final String month = _getStandaloneMonths()[monthIndex - 1];
    if (month.isEmpty) {
      return month;
    }
    final intl_locale.Locale intlLocale = intl_locale.Locale.parse(
      _localeName.replaceAll('_', '-'),
    );
    final int firstRune = month.runes.first;
    final String firstChar = String.fromCharCode(firstRune);
    return firstChar.toLocaleUpperCase(intlLocale) + month.substring(firstChar.length);
  }

  @override
  String datePickerDayOfMonth(int dayIndex, [int? weekDay]) {
    return weekDay != null
        ? '${_weekdayFormat.format(DateTime.utc(1, 1, weekDay))} ${_dayFormat.format(DateTime.utc(1, 1, dayIndex))}'
        // Year and month doesn't matter since we just want to day formatted.
        : _dayFormat.format(DateTime.utc(0, 0, dayIndex));
  }

  @override
  String datePickerMediumDate(DateTime date) {
    return _mediumDateFormat.format(date);
  }

  @override
  String datePickerHour(int hour) {
    return _singleDigitHourFormat.format(hour);
  }

  @override
  String datePickerMinute(int minute) {
    return _doubleDigitMinuteFormat.format(minute);
  }

  /// Subclasses should provide the optional zero pluralization of [datePickerHourSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerHourSemanticsLabelZero => null;

  /// Subclasses should provide the optional one pluralization of [datePickerHourSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerHourSemanticsLabelOne => null;

  /// Subclasses should provide the optional two pluralization of [datePickerHourSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerHourSemanticsLabelTwo => null;

  /// Subclasses should provide the optional few pluralization of [datePickerHourSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerHourSemanticsLabelFew => null;

  /// Subclasses should provide the optional many pluralization of [datePickerHourSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerHourSemanticsLabelMany => null;

  /// Subclasses should provide the required other pluralization of [datePickerHourSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerHourSemanticsLabelOther;

  @override
  String? datePickerHourSemanticsLabel(int hour) {
    return plural_rules.pluralLogic(
      hour,
      zero: datePickerHourSemanticsLabelZero,
      one: datePickerHourSemanticsLabelOne,
      two: datePickerHourSemanticsLabelTwo,
      few: datePickerHourSemanticsLabelFew,
      many: datePickerHourSemanticsLabelMany,
      other: datePickerHourSemanticsLabelOther,
      locale: _localeName,
    )?.replaceFirst(r'$hour', _decimalFormat.format(hour));
  }

  /// Subclasses should provide the optional zero pluralization of [datePickerMinuteSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerMinuteSemanticsLabelZero => null;

  /// Subclasses should provide the optional one pluralization of [datePickerMinuteSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerMinuteSemanticsLabelOne => null;

  /// Subclasses should provide the optional two pluralization of [datePickerMinuteSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerMinuteSemanticsLabelTwo => null;

  /// Subclasses should provide the optional few pluralization of [datePickerMinuteSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerMinuteSemanticsLabelFew => null;

  /// Subclasses should provide the optional many pluralization of [datePickerMinuteSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerMinuteSemanticsLabelMany => null;

  /// Subclasses should provide the required other pluralization of [datePickerMinuteSemanticsLabel] based on the ARB file.
  @protected
  String? get datePickerMinuteSemanticsLabelOther;

  @override
  String? datePickerMinuteSemanticsLabel(int minute) {
    return plural_rules.pluralLogic(
      minute,
      zero: datePickerMinuteSemanticsLabelZero,
      one: datePickerMinuteSemanticsLabelOne,
      two: datePickerMinuteSemanticsLabelTwo,
      few: datePickerMinuteSemanticsLabelFew,
      many: datePickerMinuteSemanticsLabelMany,
      other: datePickerMinuteSemanticsLabelOther,
      locale: _localeName,
    )?.replaceFirst(r'$minute', _decimalFormat.format(minute));
  }

  /// A string describing the [DatePickerDateOrder] enum value.
  ///
  /// Subclasses should provide this string value based on the ARB file for
  /// the locale.
  ///
  /// See also:
  ///
  ///  * [datePickerDateOrder], which provides the [DatePickerDateOrder]
  ///    enum value for [CupertinoLocalizations] based on this string value
  @protected
  String get datePickerDateOrderString;

  @override
  DatePickerDateOrder get datePickerDateOrder {
    switch (datePickerDateOrderString) {
      case 'dmy':
        return DatePickerDateOrder.dmy;
      case 'mdy':
        return DatePickerDateOrder.mdy;
      case 'ymd':
        return DatePickerDateOrder.ymd;
      case 'ydm':
        return DatePickerDateOrder.ydm;
      default:
        assert(
          false,
          'Failed to load DatePickerDateOrder $datePickerDateOrderString for '
          "locale $_localeName.\nNon conforming string for $_localeName's "
          '.arb file',
        );
        return DatePickerDateOrder.mdy;
    }
  }

  /// A string describing the [DatePickerDateTimeOrder] enum value.
  ///
  /// Subclasses should provide this string value based on the ARB file for
  /// the locale.
  ///
  /// See also:
  ///
  ///  * [datePickerDateTimeOrder], which provides the [DatePickerDateTimeOrder]
  ///    enum value for [CupertinoLocalizations] based on this string value.
  @protected
  String get datePickerDateTimeOrderString;

  @override
  DatePickerDateTimeOrder get datePickerDateTimeOrder {
    switch (datePickerDateTimeOrderString) {
      case 'date_time_dayPeriod':
        return DatePickerDateTimeOrder.date_time_dayPeriod;
      case 'date_dayPeriod_time':
        return DatePickerDateTimeOrder.date_dayPeriod_time;
      case 'time_dayPeriod_date':
        return DatePickerDateTimeOrder.time_dayPeriod_date;
      case 'dayPeriod_time_date':
        return DatePickerDateTimeOrder.dayPeriod_time_date;
      default:
        assert(
          false,
          'Failed to load DatePickerDateTimeOrder $datePickerDateTimeOrderString '
          "for locale $_localeName.\nNon conforming string for $_localeName's "
          '.arb file',
        );
        return DatePickerDateTimeOrder.date_time_dayPeriod;
    }
  }

  /// The raw version of [tabSemanticsLabel], with `$tabIndex` and `$tabCount` verbatim
  /// in the string.
  @protected
  String get tabSemanticsLabelRaw;

  @override
  String tabSemanticsLabel({required int tabIndex, required int tabCount}) {
    assert(tabIndex >= 1);
    assert(tabCount >= 1);
    final String template = tabSemanticsLabelRaw;
    return template
        .replaceFirst(r'$tabIndex', _decimalFormat.format(tabIndex))
        .replaceFirst(r'$tabCount', _decimalFormat.format(tabCount));
  }

  @override
  String timerPickerHour(int hour) {
    return _singleDigitHourFormat.format(hour);
  }

  @override
  String timerPickerMinute(int minute) {
    return _singleDigitMinuteFormat.format(minute);
  }

  @override
  String timerPickerSecond(int second) {
    return _singleDigitSecondFormat.format(second);
  }

  /// Subclasses should provide the optional zero pluralization of [timerPickerHourLabel] based on the ARB file.
  @protected
  String? get timerPickerHourLabelZero => null;

  /// Subclasses should provide the optional one pluralization of [timerPickerHourLabel] based on the ARB file.
  @protected
  String? get timerPickerHourLabelOne => null;

  /// Subclasses should provide the optional two pluralization of [timerPickerHourLabel] based on the ARB file.
  @protected
  String? get timerPickerHourLabelTwo => null;

  /// Subclasses should provide the optional few pluralization of [timerPickerHourLabel] based on the ARB file.
  @protected
  String? get timerPickerHourLabelFew => null;

  /// Subclasses should provide the optional many pluralization of [timerPickerHourLabel] based on the ARB file.
  @protected
  String? get timerPickerHourLabelMany => null;

  /// Subclasses should provide the required other pluralization of [timerPickerHourLabel] based on the ARB file.
  @protected
  String? get timerPickerHourLabelOther;

  @override
  String? timerPickerHourLabel(int hour) {
    return plural_rules.pluralLogic(
      hour,
      zero: timerPickerHourLabelZero,
      one: timerPickerHourLabelOne,
      two: timerPickerHourLabelTwo,
      few: timerPickerHourLabelFew,
      many: timerPickerHourLabelMany,
      other: timerPickerHourLabelOther,
      locale: _localeName,
    )?.replaceFirst(r'$hour', _decimalFormat.format(hour));
  }

  @override
  List<String> get timerPickerHourLabels => <String>[
    ?timerPickerHourLabelZero,
    ?timerPickerHourLabelOne,
    ?timerPickerHourLabelTwo,
    ?timerPickerHourLabelFew,
    ?timerPickerHourLabelMany,
    ?timerPickerHourLabelOther,
  ];

  /// Subclasses should provide the optional zero pluralization of [timerPickerMinuteLabel] based on the ARB file.
  @protected
  String? get timerPickerMinuteLabelZero => null;

  /// Subclasses should provide the optional one pluralization of [timerPickerMinuteLabel] based on the ARB file.
  @protected
  String? get timerPickerMinuteLabelOne => null;

  /// Subclasses should provide the optional two pluralization of [timerPickerMinuteLabel] based on the ARB file.
  @protected
  String? get timerPickerMinuteLabelTwo => null;

  /// Subclasses should provide the optional few pluralization of [timerPickerMinuteLabel] based on the ARB file.
  @protected
  String? get timerPickerMinuteLabelFew => null;

  /// Subclasses should provide the optional many pluralization of [timerPickerMinuteLabel] based on the ARB file.
  @protected
  String? get timerPickerMinuteLabelMany => null;

  /// Subclasses should provide the required other pluralization of [timerPickerMinuteLabel] based on the ARB file.
  @protected
  String? get timerPickerMinuteLabelOther;

  @override
  String? timerPickerMinuteLabel(int minute) {
    return plural_rules.pluralLogic(
      minute,
      zero: timerPickerMinuteLabelZero,
      one: timerPickerMinuteLabelOne,
      two: timerPickerMinuteLabelTwo,
      few: timerPickerMinuteLabelFew,
      many: timerPickerMinuteLabelMany,
      other: timerPickerMinuteLabelOther,
      locale: _localeName,
    )?.replaceFirst(r'$minute', _decimalFormat.format(minute));
  }

  @override
  List<String> get timerPickerMinuteLabels => <String>[
    ?timerPickerMinuteLabelZero,
    ?timerPickerMinuteLabelOne,
    ?timerPickerMinuteLabelTwo,
    ?timerPickerMinuteLabelFew,
    ?timerPickerMinuteLabelMany,
    ?timerPickerMinuteLabelOther,
  ];

  /// Subclasses should provide the optional zero pluralization of [timerPickerSecondLabel] based on the ARB file.
  @protected
  String? get timerPickerSecondLabelZero => null;

  /// Subclasses should provide the optional one pluralization of [timerPickerSecondLabel] based on the ARB file.
  @protected
  String? get timerPickerSecondLabelOne => null;

  /// Subclasses should provide the optional two pluralization of [timerPickerSecondLabel] based on the ARB file.
  @protected
  String? get timerPickerSecondLabelTwo => null;

  /// Subclasses should provide the optional few pluralization of [timerPickerSecondLabel] based on the ARB file.
  @protected
  String? get timerPickerSecondLabelFew => null;

  /// Subclasses should provide the optional many pluralization of [timerPickerSecondLabel] based on the ARB file.
  @protected
  String? get timerPickerSecondLabelMany => null;

  /// Subclasses should provide the required other pluralization of [timerPickerSecondLabel] based on the ARB file.
  @protected
  String? get timerPickerSecondLabelOther;

  @override
  String? timerPickerSecondLabel(int second) {
    return plural_rules.pluralLogic(
      second,
      zero: timerPickerSecondLabelZero,
      one: timerPickerSecondLabelOne,
      two: timerPickerSecondLabelTwo,
      few: timerPickerSecondLabelFew,
      many: timerPickerSecondLabelMany,
      other: timerPickerSecondLabelOther,
      locale: _localeName,
    )?.replaceFirst(r'$second', _decimalFormat.format(second));
  }

  @override
  List<String> get timerPickerSecondLabels => <String>[
    ?timerPickerSecondLabelZero,
    ?timerPickerSecondLabelOne,
    ?timerPickerSecondLabelTwo,
    ?timerPickerSecondLabelFew,
    ?timerPickerSecondLabelMany,
    ?timerPickerSecondLabelOther,
  ];

  /// A [LocalizationsDelegate] for [CupertinoLocalizations].
  ///
  /// Most internationalized apps will use [GlobalCupertinoLocalizations.delegates]
  /// as the value of [CupertinoApp.localizationsDelegates] to include
  /// the localizations for both the cupertino and widget libraries.
  static const LocalizationsDelegate<CupertinoLocalizations> delegate =
      _GlobalCupertinoLocalizationsDelegate();

  /// A value for [CupertinoApp.localizationsDelegates] that's typically used by
  /// internationalized apps.
  ///
  /// ## Sample code
  ///
  /// To include the localizations provided by this class and by
  /// [GlobalWidgetsLocalizations] in a [CupertinoApp],
  /// use [GlobalCupertinoLocalizations.delegates] as the value of
  /// [CupertinoApp.localizationsDelegates], and specify the locales your
  /// app supports with [CupertinoApp.supportedLocales]:
  ///
  /// ```dart
  /// const CupertinoApp(
  ///   localizationsDelegates: GlobalCupertinoLocalizations.delegates,
  ///   supportedLocales: <Locale>[
  ///     Locale('en', 'US'), // English
  ///     Locale('he', 'IL'), // Hebrew
  ///   ],
  ///   // ...
  /// )
  /// ```
  static const List<LocalizationsDelegate<dynamic>> delegates = <LocalizationsDelegate<dynamic>>[
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ];
}

class _GlobalCupertinoLocalizationsDelegate extends LocalizationsDelegate<CupertinoLocalizations> {
  const _GlobalCupertinoLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => kCupertinoSupportedLanguages.contains(locale.languageCode);

  static final Map<Locale, Future<CupertinoLocalizations>> _loadedTranslations =
      <Locale, Future<CupertinoLocalizations>>{};

  @override
  Future<CupertinoLocalizations> load(Locale locale) {
    assert(isSupported(locale));
    return _loadedTranslations.putIfAbsent(locale, () {
      final intl_locale.Locale intlLocale = intl_locale.Locale.parse(locale.toLanguageTag());

      final intl_datetime.DateTimeFormatterStandalone fullYearFormat =
          intl_datetime.DateTimeFormat.year(
            locale: intlLocale,
            yearStyle: intl_datetime.YearStyle.full,
          );
      final intl_datetime.DateTimeFormatter dayFormat = intl_datetime.DateTimeFormat.day(
        locale: intlLocale,
      );
      final intl_datetime.DateTimeFormatter weekdayFormat = intl_datetime.DateTimeFormat.weekday(
        locale: intlLocale,
        length: intl_datetime.DateTimeLength.short,
      );
      final intl_datetime.DateTimeFormatter mediumDateFormat =
          intl_datetime.DateTimeFormat.monthDayWeekday(
            locale: intlLocale,
            length: intl_datetime.DateTimeLength.medium,
          );
      // We don't want any additional decoration here. The am/pm is handled in
      // the date picker. We just want an hour/minute/second number localized.
      // TODO(intl4x): Consider standalone hour/minute/second DateTimeFormat if added.
      final intl_number.NumberFormat singleDigitHourFormat = intl_number.NumberFormat(
        locale: intlLocale,
        minimumIntegerDigits: 2,
        useGrouping: intl_number.Grouping.never,
      );
      final intl_number.NumberFormat singleDigitMinuteFormat = intl_number.NumberFormat(
        locale: intlLocale,
        useGrouping: intl_number.Grouping.never,
      );
      final intl_number.NumberFormat doubleDigitMinuteFormat = intl_number.NumberFormat(
        locale: intlLocale,
        minimumIntegerDigits: 2,
        useGrouping: intl_number.Grouping.never,
      );
      final intl_number.NumberFormat singleDigitSecondFormat = intl_number.NumberFormat(
        locale: intlLocale,
        useGrouping: intl_number.Grouping.never,
      );
      final intl_number.NumberFormat decimalFormat = intl_number.NumberFormat(locale: intlLocale);

      return SynchronousFuture<CupertinoLocalizations>(
        getCupertinoTranslation(
          locale,
          fullYearFormat,
          dayFormat,
          weekdayFormat,
          mediumDateFormat,
          singleDigitHourFormat,
          singleDigitMinuteFormat,
          doubleDigitMinuteFormat,
          singleDigitSecondFormat,
          decimalFormat,
        )!,
      );
    });
  }

  @override
  bool shouldReload(_GlobalCupertinoLocalizationsDelegate old) => false;

  @override
  String toString() =>
      'GlobalCupertinoLocalizations.delegate(${kCupertinoSupportedLanguages.length} locales)';
}
