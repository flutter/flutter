// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:intl4x/datetime_format.dart' hide Locale;
import 'package:intl4x/locale.dart' as intl_locale;
import 'package:intl4x/number_format.dart' hide Locale;

import '../../data/gallery_options.dart';

/// Get the locale for the context.
intl_locale.Locale locale(BuildContext context) {
  final Locale currentLocale = GalleryOptions.of(context).locale ?? Localizations.localeOf(context);
  return intl_locale.Locale.parse(currentLocale.toLanguageTag());
}

/// Currency formatter for USD.
// TODO(mosuem): NumberFormat.currency is not implemented on native yet.
NumberFormat usdWithSignFormat(BuildContext context, {int decimalDigits = 2}) {
  return NumberFormat.currency(
    locale: locale(context),
    currency: 'USD',
    currencyDisplay: CurrencyDisplay.narrowSymbol,
    digits: Digits.withFractionDigits(minimum: decimalDigits, maximum: decimalDigits),
  );
}

/// Percent formatter with two decimal points.
// TODO(mosuem): NumberFormat.percent is not implemented on native yet.
NumberFormat percentFormat(BuildContext context, {int decimalDigits = 2}) {
  return NumberFormat.percent(
    locale: locale(context),
    digits: Digits.withFractionDigits(minimum: decimalDigits, maximum: decimalDigits),
  );
}

/// Date formatter with year / number month / day.
DateTimeFormatter shortDateFormat(BuildContext context) =>
    DateTimeFormat.yearMonthDay(locale: locale(context), length: DateTimeLength.short);

/// Date formatter with year / month / day.
DateTimeFormatter longDateFormat(BuildContext context) =>
    DateTimeFormat.yearMonthDay(locale: locale(context), length: DateTimeLength.long);

/// Date formatter with abbreviated month and day.
DateTimeFormatter dateFormatAbbreviatedMonthDay(BuildContext context) =>
    DateTimeFormat.monthDay(locale: locale(context), length: DateTimeLength.medium);

/// Date formatter with year and abbreviated month.
DateTimeFormatter dateFormatMonthYear(BuildContext context) =>
    DateTimeFormat.yearMonth(locale: locale(context), length: DateTimeLength.medium);
