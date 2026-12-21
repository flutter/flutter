// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl4x/calendar.dart' as intl_calendar;
import 'package:intl4x/datetime_format.dart' as intl_datetime;
import 'package:intl4x/locale.dart' as intl_locale;
import 'package:intl4x/number_format.dart' as intl_number;

import 'cupertino_localizations.dart';
import 'l10n/generated_material_localizations.dart';
import 'utils/date_parser.dart';
import 'utils/intl4x_utils.dart';
import 'utils/plural_rules.dart' as plural_rules;
import 'widgets_localizations.dart';

// Examples can assume:
// // ignore_for_file: deprecated_member_use
// import 'package:flutter_localizations/flutter_localizations.dart';
// import 'package:flutter/material.dart';

/// Implementation of localized strings for the material widgets using the
/// `intl4x` package for date, time, and number formatting.
///
/// ## Supported languages
///
/// This class supports locales with the following [Locale.languageCode]s:
///
/// {@macro flutter.localizations.material.languages}
///
/// This list is available programmatically via [kMaterialSupportedLanguages].
///
/// ## Sample code
///
/// To include the localizations provided by this class in a [MaterialApp],
/// add [GlobalMaterialLocalizations.delegates] to
/// [MaterialApp.localizationsDelegates], and specify the locales your
/// app supports with [MaterialApp.supportedLocales]:
///
/// ```dart
/// const MaterialApp(
///   localizationsDelegates: GlobalMaterialLocalizations.delegates,
///   supportedLocales: <Locale>[
///     Locale('en', 'US'), // American English
///     Locale('he', 'IL'), // Israeli Hebrew
///     // ...
///   ],
///   // ...
/// )
/// ```
///
/// ## Overriding translations
///
/// To create a translation that's similar to an existing language's translation
/// but has slightly different strings, subclass the relevant translation
/// directly and then create a [LocalizationsDelegate<MaterialLocalizations>]
/// subclass to define how to load it.
///
/// Avoid subclassing an unrelated language (for example, subclassing
/// [MaterialLocalizationEn] and then passing a non-English `localeName` to the
/// constructor). Doing so will cause confusion for locale-specific behaviors;
/// in particular, translations that use the `localeName` for determining how to
/// pluralize will end up doing invalid things. Subclassing an existing
/// language's translations is only suitable for making small changes to the
/// existing strings. For providing a new language entirely, implement
/// [MaterialLocalizations] directly.
///
/// See also:
///
///  * The Flutter Internationalization Tutorial,
///    <https://flutter.dev/to/internationalization/>.
///  * [DefaultMaterialLocalizations], which only provides US English translations.
@Deprecated(
  'Use GlobalMaterialLocalizations from package:material_ui/material_ui.dart instead. '
  'This feature was deprecated after v3.47.0-0.0.pre.',
)
abstract class GlobalMaterialLocalizations implements MaterialLocalizations {
  /// Initializes an object that defines the material widgets' localized strings
  /// for the given `locale`.
  ///
  /// The arguments are used for further runtime localization of data,
  /// specifically for selecting plurals, date and time formatting, and number
  /// formatting. They correspond to the following values:
  ///
  ///  1. The locale identifier string (underscore- or hyphen-separated, such as
  ///     `en_US` or `en-US`) for the locale.
  ///  2. The [intl_datetime.DateTimeFormatterStandalone] for [formatYear].
  ///  3. The [intl_datetime.DateTimeFormatter] for [formatCompactDate] and
  ///     [parseCompactDate].
  ///  4. The [intl_datetime.DateTimeFormatter] for [formatShortDate].
  ///  5. The [intl_datetime.DateTimeFormatter] for [formatMediumDate].
  ///  6. The [intl_datetime.DateTimeFormatter] for [formatFullDate].
  ///  7. The [intl_datetime.DateTimeFormatter] for [formatMonthYear].
  ///  8. The [intl_datetime.DateTimeFormatter] for [formatShortMonthDay].
  ///  9. The [intl_number.NumberFormat] for [formatDecimal] (also used by
  ///     [formatHour] and [formatTimeOfDay] when [timeOfDayFormat] doesn't use
  ///     [HourFormat.HH]).
  /// 10. The [intl_number.NumberFormat] for [formatHour] and the hour part of
  ///     [formatTimeOfDay] when [timeOfDayFormat] uses [HourFormat.HH], and for
  ///     [formatMinute] and the minute part of [formatTimeOfDay].
  ///
  /// The [narrowWeekdays] and [firstDayOfWeekIndex] properties derive their
  /// locale from `localeName`, because [intl_datetime.DateTimeFormatter] does
  /// not expose its configured locale.
  @Deprecated(
    'Use GlobalMaterialLocalizations from package:material_ui/material_ui.dart instead. '
    'This feature was deprecated after v3.47.0-0.0.pre.',
  )
  const GlobalMaterialLocalizations({
    required this._localeName,
    required this._fullYearFormat,
    required this._compactDateFormat,
    required this._shortDateFormat,
    required this._mediumDateFormat,
    required this._longDateFormat,
    required this._yearMonthFormat,
    required this._shortMonthDayFormat,
    required this._decimalFormat,
    required this._twoDigitZeroPaddedFormat,
  });

  final String _localeName;
  final intl_datetime.DateTimeFormatterStandalone _fullYearFormat;
  final intl_datetime.DateTimeFormatter _compactDateFormat;
  final intl_datetime.DateTimeFormatter _shortDateFormat;
  final intl_datetime.DateTimeFormatter _mediumDateFormat;
  final intl_datetime.DateTimeFormatter _longDateFormat;
  final intl_datetime.DateTimeFormatter _yearMonthFormat;
  final intl_datetime.DateTimeFormatter _shortMonthDayFormat;
  final intl_number.NumberFormat _decimalFormat;
  final intl_number.NumberFormat _twoDigitZeroPaddedFormat;

  @override
  String formatHour(TimeOfDay timeOfDay, {bool alwaysUse24HourFormat = false}) {
    switch (hourFormat(of: timeOfDayFormat(alwaysUse24HourFormat: alwaysUse24HourFormat))) {
      case HourFormat.HH:
        return _twoDigitZeroPaddedFormat.format(timeOfDay.hour);
      case HourFormat.H:
        return formatDecimal(timeOfDay.hour);
      case HourFormat.h:
        final int hour = timeOfDay.hourOfPeriod;
        return formatDecimal(hour == 0 ? 12 : hour);
    }
  }

  @override
  String formatMinute(TimeOfDay timeOfDay) {
    return _twoDigitZeroPaddedFormat.format(timeOfDay.minute);
  }

  @override
  String formatYear(DateTime date) {
    return _fullYearFormat.format(date);
  }

  @override
  String formatCompactDate(DateTime date) {
    return _compactDateFormat.format(date);
  }

  @override
  String formatShortDate(DateTime date) {
    return _shortDateFormat.format(date);
  }

  @override
  String formatMediumDate(DateTime date) {
    return _mediumDateFormat.format(date);
  }

  @override
  String formatFullDate(DateTime date) {
    return _longDateFormat.format(date);
  }

  @override
  String formatMonthYear(DateTime date) {
    return _yearMonthFormat.format(date);
  }

  @override
  String formatShortMonthDay(DateTime date) {
    return _shortMonthDayFormat.format(date);
  }

  @override
  DateTime? parseCompactDate(String? inputString) {
    return DateParser.parse(inputString, _compactDateFormat);
  }

  static final Map<String, List<String>> _narrowWeekdaysCache = <String, List<String>>{};
  static final Map<String, int> _firstDayOfWeekCache = <String, int>{};

  @override
  List<String> get narrowWeekdays {
    // TODO(mosuem): Replace with standalone narrow weekday formatting once
    // supported in package:intl4x and icu4x (DateTimeLength currently lacks
    // `narrow`, and DateTimeFormat.weekday uses format width rather than
    // standalone `ccccc`). Remaining known gaps when taking the first grapheme
    // cluster:
    //  * All 7 days collapse to one glyph in `ar`, `ca`, `zh`, `zh-HK`, `zh-TW`.
    //  * Near-identical glyphs in `he`, `vi`, `sw`.
    //  * Missing distinct or multi-character narrow forms in `es` ('X'), `az`,
    //    `cy`, `hu`, `mn`, `sq`, `fil`, `en-AU`, `gl`.
    //  * Lowercase standalone headers in locales such as `ru` and `ro`.
    //  * Leading visual-order vowels in `th` ('เ') and `lo` ('ເ'), and
    //    conjunct clusters in `km` and `si`.
    //  * ICU4X root fallback in `bo`, `gsw`, and `tl`.
    // TODO(mosuem): Derive the locale from `_longDateFormat` once
    // DateTimeFormatter exposes its configured locale.
    if (isIntl4xFormattingStubbed) {
      return _computeNarrowWeekdays();
    }
    final List<String>? cached = _narrowWeekdaysCache[_localeName];
    if (cached != null) {
      return cached;
    }
    final List<String> computed = _computeNarrowWeekdays();
    putBoundedCacheEntry(_narrowWeekdaysCache, _localeName, computed);
    return computed;
  }

  List<String> _computeNarrowWeekdays() {
    final intl_locale.Locale intlLocale = intl_locale.Locale.parse(_localeName)
        .withCalendar(intl_calendar.Calendar.gregorian);
    final intl_datetime.DateTimeFormatter formatter = intl_datetime.DateTimeFormat.weekday(
      locale: intlLocale,
      length: intl_datetime.DateTimeLength.short,
    );
    return List<String>.unmodifiable(
      List<String>.generate(7, (int index) {
        // 2026-07-12 is a Sunday.
        final String formatted = formatter.format(DateTime.utc(2026, 7, 12 + index));
        return formatted.isEmpty ? formatted : formatted.characters.first;
      }),
    );
  }

  @override
  int get firstDayOfWeekIndex {
    final int? cached = _firstDayOfWeekCache[_localeName];
    if (cached != null) {
      return cached;
    }
    final intl_locale.Locale intlLocale = intl_locale.Locale.parse(_localeName);
    final int index = intl_calendar.Weekday.firstDayOfWeek(intlLocale).isoIndex % 7;
    putBoundedCacheEntry(_firstDayOfWeekCache, _localeName, index);
    return index;
  }

  @override
  String formatDecimal(int number) {
    return _decimalFormat.format(number);
  }

  @override
  String formatTimeOfDay(TimeOfDay timeOfDay, {bool alwaysUse24HourFormat = false}) {
    // Not using intl4x's DateTimeFormat for two reasons:
    //
    // - DateTimeFormat supports more formats than our material time picker
    //   does, and we want to be consistent across time picker format and the
    //   string formatting of the time of day.
    // - DateTimeFormat operates on DateTime, which is sensitive to time eras
    //   and time zones, while here we want to format hour and minute within one
    //   day no matter what date the day falls on.
    final String hour = formatHour(timeOfDay, alwaysUse24HourFormat: alwaysUse24HourFormat);
    final String minute = formatMinute(timeOfDay);
    switch (timeOfDayFormat(alwaysUse24HourFormat: alwaysUse24HourFormat)) {
      case TimeOfDayFormat.h_colon_mm_space_a:
        return '$hour:$minute ${_formatDayPeriod(timeOfDay)!}';
      case TimeOfDayFormat.H_colon_mm:
      case TimeOfDayFormat.HH_colon_mm:
        return '$hour:$minute';
      case TimeOfDayFormat.HH_dot_mm:
        return '$hour.$minute';
      case TimeOfDayFormat.a_space_h_colon_mm:
        return '${_formatDayPeriod(timeOfDay)!} $hour:$minute';
      case TimeOfDayFormat.frenchCanadian:
        return '$hour h $minute';
    }
  }

  String? _formatDayPeriod(TimeOfDay timeOfDay) {
    return switch (timeOfDay.period) {
      DayPeriod.am => anteMeridiemAbbreviation,
      DayPeriod.pm => postMeridiemAbbreviation,
    };
  }

  /// The raw version of [dateRangeStartDateSemanticLabel], with `$formattedDate` verbatim
  /// in the string.
  @protected
  String get dateRangeStartDateSemanticLabelRaw;

  @override
  String dateRangeStartDateSemanticLabel(String formattedDate) {
    return dateRangeStartDateSemanticLabelRaw.replaceFirst(r'$fullDate', formattedDate);
  }

  /// The raw version of [dateRangeEndDateSemanticLabel], with `$fullDate` verbatim
  /// in the string.
  @protected
  String get dateRangeEndDateSemanticLabelRaw;

  @override
  String dateRangeEndDateSemanticLabel(String formattedDate) {
    return dateRangeEndDateSemanticLabelRaw.replaceFirst(r'$fullDate', formattedDate);
  }

  /// The raw version of [scrimOnTapHint], with `$modalRouteContentName` verbatim
  /// in the string.
  @protected
  String get scrimOnTapHintRaw;

  @override
  String scrimOnTapHint(String modalRouteContentName) {
    final String text = scrimOnTapHintRaw;
    return text.replaceFirst(r'$modalRouteContentName', modalRouteContentName);
  }

  /// The raw version of [aboutListTileTitle], with `$applicationName` verbatim
  /// in the string.
  @protected
  String get aboutListTileTitleRaw;

  @override
  String aboutListTileTitle(String applicationName) {
    final String text = aboutListTileTitleRaw;
    return text.replaceFirst(r'$applicationName', applicationName);
  }

  /// The raw version of [pageRowsInfoTitle], with `$firstRow`, `$lastRow`' and
  /// `$rowCount` verbatim in the string, for the case where the value is
  /// approximate.
  @protected
  String get pageRowsInfoTitleApproximateRaw;

  /// The raw version of [pageRowsInfoTitle], with `$firstRow`, `$lastRow`' and
  /// `$rowCount` verbatim in the string, for the case where the value is
  /// precise.
  @protected
  String get pageRowsInfoTitleRaw;

  @override
  String pageRowsInfoTitle(int firstRow, int lastRow, int rowCount, bool rowCountIsApproximate) {
    String? text = rowCountIsApproximate ? pageRowsInfoTitleApproximateRaw : null;
    text ??= pageRowsInfoTitleRaw;
    return text
        .replaceFirst(r'$firstRow', formatDecimal(firstRow))
        .replaceFirst(r'$lastRow', formatDecimal(lastRow))
        .replaceFirst(r'$rowCount', formatDecimal(rowCount));
  }

  /// The raw version of [tabLabel], with `$tabIndex` and `$tabCount` verbatim
  /// in the string.
  @protected
  String get tabLabelRaw;

  @override
  String tabLabel({required int tabIndex, required int tabCount}) {
    assert(tabIndex >= 1);
    assert(tabCount >= 1);
    final String template = tabLabelRaw;
    return template
        .replaceFirst(r'$tabIndex', formatDecimal(tabIndex))
        .replaceFirst(r'$tabCount', formatDecimal(tabCount));
  }

  /// The "zero" form of [selectedRowCountTitle].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [selectedRowCountTitleOne], the "one" form
  ///  * [selectedRowCountTitleTwo], the "two" form
  ///  * [selectedRowCountTitleFew], the "few" form
  ///  * [selectedRowCountTitleMany], the "many" form
  ///  * [selectedRowCountTitleOther], the "other" form
  @protected
  String? get selectedRowCountTitleZero => null;

  /// The "one" form of [selectedRowCountTitle].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [selectedRowCountTitleZero], the "zero" form
  ///  * [selectedRowCountTitleTwo], the "two" form
  ///  * [selectedRowCountTitleFew], the "few" form
  ///  * [selectedRowCountTitleMany], the "many" form
  ///  * [selectedRowCountTitleOther], the "other" form
  @protected
  String? get selectedRowCountTitleOne => null;

  /// The "two" form of [selectedRowCountTitle].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [selectedRowCountTitleZero], the "zero" form
  ///  * [selectedRowCountTitleOne], the "one" form
  ///  * [selectedRowCountTitleFew], the "few" form
  ///  * [selectedRowCountTitleMany], the "many" form
  ///  * [selectedRowCountTitleOther], the "other" form
  @protected
  String? get selectedRowCountTitleTwo => null;

  /// The "few" form of [selectedRowCountTitle].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [selectedRowCountTitleZero], the "zero" form
  ///  * [selectedRowCountTitleOne], the "one" form
  ///  * [selectedRowCountTitleTwo], the "two" form
  ///  * [selectedRowCountTitleMany], the "many" form
  ///  * [selectedRowCountTitleOther], the "other" form
  @protected
  String? get selectedRowCountTitleFew => null;

  /// The "many" form of [selectedRowCountTitle].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [selectedRowCountTitleZero], the "zero" form
  ///  * [selectedRowCountTitleOne], the "one" form
  ///  * [selectedRowCountTitleTwo], the "two" form
  ///  * [selectedRowCountTitleFew], the "few" form
  ///  * [selectedRowCountTitleOther], the "other" form
  @protected
  String? get selectedRowCountTitleMany => null;

  /// The "other" form of [selectedRowCountTitle].
  ///
  /// This form is required.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [selectedRowCountTitleZero], the "zero" form
  ///  * [selectedRowCountTitleOne], the "one" form
  ///  * [selectedRowCountTitleTwo], the "two" form
  ///  * [selectedRowCountTitleFew], the "few" form
  ///  * [selectedRowCountTitleMany], the "many" form
  @protected
  String get selectedRowCountTitleOther;

  @override
  String selectedRowCountTitle(int selectedRowCount) {
    return plural_rules
        .pluralLogic(
          selectedRowCount,
          zero: selectedRowCountTitleZero,
          one: selectedRowCountTitleOne,
          two: selectedRowCountTitleTwo,
          few: selectedRowCountTitleFew,
          many: selectedRowCountTitleMany,
          other: selectedRowCountTitleOther,
          locale: _localeName,
        )
        .replaceFirst(r'$selectedRowCount', formatDecimal(selectedRowCount));
  }

  /// The format to use for [timeOfDayFormat].
  @protected
  TimeOfDayFormat get timeOfDayFormatRaw;

  /// The [TimeOfDayFormat] corresponding to one of the following supported
  /// patterns:
  ///
  ///  * `HH:mm`
  ///  * `HH.mm`
  ///  * `HH 'h' mm`
  ///  * `HH:mm น.`
  ///  * `H:mm`
  ///  * `h:mm a`
  ///  * `a h:mm`
  ///  * `ah:mm`
  ///
  /// See also:
  ///
  ///  * <http://demo.icu-project.org/icu-bin/locexp?d_=en&_=en_US>, which shows
  ///    the short time pattern used in the `en_US` locale.
  @override
  TimeOfDayFormat timeOfDayFormat({bool alwaysUse24HourFormat = false}) {
    if (alwaysUse24HourFormat) {
      return _get24HourVersionOf(timeOfDayFormatRaw);
    }
    return timeOfDayFormatRaw;
  }

  /// The "zero" form of [licensesPackageDetailText].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [licensesPackageDetailTextZero], the "zero" form
  ///  * [licensesPackageDetailTextOne], the "one" form
  ///  * [licensesPackageDetailTextTwo], the "two" form
  ///  * [licensesPackageDetailTextFew], the "few" form
  ///  * [licensesPackageDetailTextMany], the "many" form
  ///  * [licensesPackageDetailTextOther], the "other" form
  @protected
  String? get licensesPackageDetailTextZero => null;

  /// The "one" form of [licensesPackageDetailText].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * [licensesPackageDetailTextZero], the "zero" form
  ///  * [licensesPackageDetailTextOne], the "one" form
  ///  * [licensesPackageDetailTextTwo], the "two" form
  ///  * [licensesPackageDetailTextFew], the "few" form
  ///  * [licensesPackageDetailTextMany], the "many" form
  ///  * [licensesPackageDetailTextOther], the "other" form
  @protected
  String? get licensesPackageDetailTextOne => null;

  /// The "two" form of [licensesPackageDetailText].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [licensesPackageDetailTextZero], the "zero" form
  ///  * [licensesPackageDetailTextOne], the "one" form
  ///  * [licensesPackageDetailTextTwo], the "two" form
  ///  * [licensesPackageDetailTextFew], the "few" form
  ///  * [licensesPackageDetailTextMany], the "many" form
  ///  * [licensesPackageDetailTextOther], the "other" form
  @protected
  String? get licensesPackageDetailTextTwo => null;

  /// The "many" form of [licensesPackageDetailText].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [licensesPackageDetailTextZero], the "zero" form
  ///  * [licensesPackageDetailTextOne], the "one" form
  ///  * [licensesPackageDetailTextTwo], the "two" form
  ///  * [licensesPackageDetailTextFew], the "few" form
  ///  * [licensesPackageDetailTextMany], the "many" form
  ///  * [licensesPackageDetailTextOther], the "other" form
  @protected
  String? get licensesPackageDetailTextMany => null;

  /// The "few" form of [licensesPackageDetailText].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [licensesPackageDetailTextZero], the "zero" form
  ///  * [licensesPackageDetailTextOne], the "one" form
  ///  * [licensesPackageDetailTextTwo], the "two" form
  ///  * [licensesPackageDetailTextFew], the "few" form
  ///  * [licensesPackageDetailTextMany], the "many" form
  ///  * [licensesPackageDetailTextOther], the "other" form
  @protected
  String? get licensesPackageDetailTextFew => null;

  /// The "other" form of [licensesPackageDetailText].
  ///
  /// This form is required.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [licensesPackageDetailTextZero], the "zero" form
  ///  * [licensesPackageDetailTextOne], the "one" form
  ///  * [licensesPackageDetailTextTwo], the "two" form
  ///  * [licensesPackageDetailTextFew], the "few" form
  ///  * [licensesPackageDetailTextMany], the "many" form
  ///  * [licensesPackageDetailTextOther], the "other" form
  @protected
  String get licensesPackageDetailTextOther;

  @override
  String licensesPackageDetailText(int licenseCount) {
    return plural_rules
        .pluralLogic(
          licenseCount,
          zero: licensesPackageDetailTextZero,
          one: licensesPackageDetailTextOne,
          two: licensesPackageDetailTextTwo,
          many: licensesPackageDetailTextMany,
          few: licensesPackageDetailTextFew,
          other: licensesPackageDetailTextOther,
          locale: _localeName,
        )
        .replaceFirst(r'$licenseCount', formatDecimal(licenseCount));
  }

  /// The "zero" form of [remainingTextFieldCharacterCount].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [remainingTextFieldCharacterCountZero], the "zero" form
  ///  * [remainingTextFieldCharacterCountOne], the "one" form
  ///  * [remainingTextFieldCharacterCountTwo], the "two" form
  ///  * [remainingTextFieldCharacterCountFew], the "few" form
  ///  * [remainingTextFieldCharacterCountMany], the "many" form
  ///  * [remainingTextFieldCharacterCountOther], the "other" form
  @protected
  String? get remainingTextFieldCharacterCountZero => null;

  /// The "one" form of [remainingTextFieldCharacterCount].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * [remainingTextFieldCharacterCountZero], the "zero" form
  ///  * [remainingTextFieldCharacterCountOne], the "one" form
  ///  * [remainingTextFieldCharacterCountTwo], the "two" form
  ///  * [remainingTextFieldCharacterCountFew], the "few" form
  ///  * [remainingTextFieldCharacterCountMany], the "many" form
  ///  * [remainingTextFieldCharacterCountOther], the "other" form
  @protected
  String? get remainingTextFieldCharacterCountOne => null;

  /// The "two" form of [remainingTextFieldCharacterCount].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [remainingTextFieldCharacterCountZero], the "zero" form
  ///  * [remainingTextFieldCharacterCountOne], the "one" form
  ///  * [remainingTextFieldCharacterCountTwo], the "two" form
  ///  * [remainingTextFieldCharacterCountFew], the "few" form
  ///  * [remainingTextFieldCharacterCountMany], the "many" form
  ///  * [remainingTextFieldCharacterCountOther], the "other" form
  @protected
  String? get remainingTextFieldCharacterCountTwo => null;

  /// The "many" form of [remainingTextFieldCharacterCount].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [remainingTextFieldCharacterCountZero], the "zero" form
  ///  * [remainingTextFieldCharacterCountOne], the "one" form
  ///  * [remainingTextFieldCharacterCountTwo], the "two" form
  ///  * [remainingTextFieldCharacterCountFew], the "few" form
  ///  * [remainingTextFieldCharacterCountMany], the "many" form
  ///  * [remainingTextFieldCharacterCountOther], the "other" form
  @protected
  String? get remainingTextFieldCharacterCountMany => null;

  /// The "few" form of [remainingTextFieldCharacterCount].
  ///
  /// This form is optional.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [remainingTextFieldCharacterCountZero], the "zero" form
  ///  * [remainingTextFieldCharacterCountOne], the "one" form
  ///  * [remainingTextFieldCharacterCountTwo], the "two" form
  ///  * [remainingTextFieldCharacterCountFew], the "few" form
  ///  * [remainingTextFieldCharacterCountMany], the "many" form
  ///  * [remainingTextFieldCharacterCountOther], the "other" form
  @protected
  String? get remainingTextFieldCharacterCountFew => null;

  /// The "other" form of [remainingTextFieldCharacterCount].
  ///
  /// This form is required.
  ///
  /// See also:
  ///
  ///  * `PluralRules.select` from `package:intl4x`, which selects among these
  ///    forms when exact numeric matches do not apply.
  ///  * [remainingTextFieldCharacterCountZero], the "zero" form
  ///  * [remainingTextFieldCharacterCountOne], the "one" form
  ///  * [remainingTextFieldCharacterCountTwo], the "two" form
  ///  * [remainingTextFieldCharacterCountFew], the "few" form
  ///  * [remainingTextFieldCharacterCountMany], the "many" form
  ///  * [remainingTextFieldCharacterCountOther], the "other" form
  @protected
  String get remainingTextFieldCharacterCountOther;

  @override
  String remainingTextFieldCharacterCount(int remaining) {
    return plural_rules
        .pluralLogic(
          remaining,
          zero: remainingTextFieldCharacterCountZero,
          one: remainingTextFieldCharacterCountOne,
          two: remainingTextFieldCharacterCountTwo,
          many: remainingTextFieldCharacterCountMany,
          few: remainingTextFieldCharacterCountFew,
          other: remainingTextFieldCharacterCountOther,
          locale: _localeName,
        )
        .replaceFirst(r'$remainingCount', formatDecimal(remaining));
  }

  @override
  ScriptCategory get scriptCategory;

  /// A [LocalizationsDelegate] for [MaterialLocalizations].
  ///
  /// Most internationalized apps will use [GlobalMaterialLocalizations.delegates]
  /// as the value of [MaterialApp.localizationsDelegates] to include
  /// the localizations for both the material and widget libraries.
  static const LocalizationsDelegate<MaterialLocalizations> delegate =
      _MaterialLocalizationsDelegate();

  /// A value for [MaterialApp.localizationsDelegates] that's typically used by
  /// internationalized apps.
  ///
  /// ## Sample code
  ///
  /// To include the localizations provided by this class and by
  /// [GlobalWidgetsLocalizations] in a [MaterialApp],
  /// use [GlobalMaterialLocalizations.delegates] as the value of
  /// [MaterialApp.localizationsDelegates], and specify the locales your
  /// app supports with [MaterialApp.supportedLocales]:
  ///
  /// ```dart
  /// const MaterialApp(
  ///   localizationsDelegates: GlobalMaterialLocalizations.delegates,
  ///   supportedLocales: <Locale>[
  ///     Locale('en', 'US'), // English
  ///     Locale('he', 'IL'), // Hebrew
  ///   ],
  ///   // ...
  /// )
  /// ```
  static const List<LocalizationsDelegate<dynamic>> delegates = <LocalizationsDelegate<dynamic>>[
    GlobalCupertinoLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ];
}

/// Finds the [TimeOfDayFormat] to use instead of the `original` when the
/// `original` uses 12-hour format and [MediaQueryData.alwaysUse24HourFormat]
/// is true.
TimeOfDayFormat _get24HourVersionOf(TimeOfDayFormat original) {
  switch (original) {
    case TimeOfDayFormat.HH_colon_mm:
    case TimeOfDayFormat.HH_dot_mm:
    case TimeOfDayFormat.frenchCanadian:
    case TimeOfDayFormat.H_colon_mm:
      return original;
    case TimeOfDayFormat.h_colon_mm_space_a:
    case TimeOfDayFormat.a_space_h_colon_mm:
      return TimeOfDayFormat.HH_colon_mm;
  }
}

class _MaterialLocalizationsDelegate extends LocalizationsDelegate<MaterialLocalizations> {
  const _MaterialLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => kMaterialSupportedLanguages.contains(locale.languageCode);

  static final Map<Locale, Future<MaterialLocalizations>> _loadedTranslations =
      <Locale, Future<MaterialLocalizations>>{};

  @override
  Future<MaterialLocalizations> load(Locale locale) {
    assert(isSupported(locale));
    return _loadedTranslations.putIfAbsent(locale, () {
      // Pin the Gregorian calendar to match Flutter's Material pickers and the
      // prior package:intl behavior (otherwise `fa`/`ps` default to Persian and
      // `th` defaults to Buddhist).
      // Note: Locale.parse normalizes non-canonical casing (unlike the prior
      // Intl.canonicalizedLocale assert) and throws a FormatException
      // synchronously on syntactically invalid subtags.
      // TODO(mosuem): `bo`, `gsw`, and `tl` currently fall back to ICU4X root
      // data on native (`tl` is not canonicalized to `fil`, unlike web
      // Intl.Locale). Revisit once icu4x/intl4x adds data or canonicalization.
      final intl_locale.Locale intlLocale = intl_locale.Locale.parse(locale.toLanguageTag())
          .withCalendar(intl_calendar.Calendar.gregorian);

      final intl_datetime.DateTimeFormatterStandalone fullYearFormat = intl_datetime
          .DateTimeFormat.year(locale: intlLocale, yearStyle: intl_datetime.YearStyle.full);
      final intl_datetime.DateTimeFormatter compactDateFormat =
          intl_datetime.DateTimeFormat.yearMonthDay(
            locale: intlLocale,
            length: intl_datetime.DateTimeLength.short,
            yearStyle: intl_datetime.YearStyle.full,
          );
      final intl_datetime.DateTimeFormatter shortDateFormat =
          intl_datetime.DateTimeFormat.yearMonthDay(
            locale: intlLocale,
            length: intl_datetime.DateTimeLength.medium,
          );
      final intl_datetime.DateTimeFormatter mediumDateFormat =
          intl_datetime.DateTimeFormat.monthDayWeekday(
            locale: intlLocale,
            length: intl_datetime.DateTimeLength.medium,
          );
      final intl_datetime.DateTimeFormatter longDateFormat =
          intl_datetime.DateTimeFormat.yearMonthDayWeekday(
            locale: intlLocale,
            length: intl_datetime.DateTimeLength.long,
          );
      final intl_datetime.DateTimeFormatter yearMonthFormat = intl_datetime
          .DateTimeFormat.yearMonth(locale: intlLocale, length: intl_datetime.DateTimeLength.long);
      final intl_datetime.DateTimeFormatter shortMonthDayFormat = intl_datetime
          .DateTimeFormat.monthDay(locale: intlLocale, length: intl_datetime.DateTimeLength.medium);
      final decimalFormat = intl_number.NumberFormat(locale: intlLocale);
      final twoDigitZeroPaddedFormat = intl_number.NumberFormat(
        locale: intlLocale,
        minimumIntegerDigits: 2,
        useGrouping: intl_number.Grouping.never,
      );

      return SynchronousFuture<MaterialLocalizations>(
        getMaterialTranslation(
          locale,
          fullYearFormat,
          compactDateFormat,
          shortDateFormat,
          mediumDateFormat,
          longDateFormat,
          yearMonthFormat,
          shortMonthDayFormat,
          decimalFormat,
          twoDigitZeroPaddedFormat,
        )!,
      );
    });
  }

  @override
  bool shouldReload(_MaterialLocalizationsDelegate old) => false;

  @override
  String toString() =>
      'GlobalMaterialLocalizations.delegate(${kMaterialSupportedLanguages.length} locales)';
}
