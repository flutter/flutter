// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:intl4x/datetime_format.dart' as intl_datetime;

/// A sentinel-based date parser for compact date strings.
///
/// Replaces `package:intl`'s `DateFormat.parseStrict` until `package:intl4x`
/// provides localized parsing or `formatToParts()`.
// TODO(intl4x): Replace with localized date parsing or formatToParts() once
// available; sentinel parsing fails on non-Latin numerals (ar, fa, bn, hi, th)
// and non-Gregorian calendars.
abstract final class DateParser {
  static DateTime? parse(String? input, intl_datetime.DateTimeFormatter formatter) {
    if (input == null || input.isEmpty) {
      return null;
    }

    final DateTime sentinel = DateTime.utc(2026, 12, 17);
    final String formattedSentinel = formatter.format(sentinel);

    final int mIndex = formattedSentinel.indexOf('12');
    final int dIndex = formattedSentinel.indexOf('17');
    int yIndex = formattedSentinel.indexOf('2026');
    if (yIndex == -1) {
      yIndex = formattedSentinel.indexOf('26');
    }

    if (yIndex == -1 || mIndex == -1 || dIndex == -1) {
      return null;
    }

    final List<String> parts = input.split(RegExp(r'\D+')).where((String s) => s.isNotEmpty).toList();
    if (parts.length != 3) {
      return null;
    }

    final List<MapEntry<String, int>> positions = <MapEntry<String, int>>[
      MapEntry<String, int>('y', yIndex),
      MapEntry<String, int>('M', mIndex),
      MapEntry<String, int>('d', dIndex),
    ]..sort((MapEntry<String, int> a, MapEntry<String, int> b) => a.value.compareTo(b.value));

    int? year;
    int? month;
    int? day;

    for (var i = 0; i < 3; i++) {
      final String type = positions[i].key;
      final int? value = int.tryParse(parts[i]);
      if (value == null) {
        return null;
      }

      if (type == 'y') {
        year = _parseYear(parts[i]);
      } else if (type == 'M') {
        month = value;
      } else if (type == 'd') {
        day = value;
      }
    }

    if (year == null || month == null || day == null) {
      return null;
    }
    if (month < 1 || month > 12 || day < 1 || day > 31) {
      return null;
    }

    try {
      final DateTime result = DateTime.utc(year, month, day);
      if (result.year != year || result.month != month || result.day != day) {
        return null;
      }
      return result;
    } on Object {
      return null;
    }
  }

  static int _parseYear(String yearStr) {
    int year = int.parse(yearStr);
    if (yearStr.length == 2) {
      final int currentYear = DateTime.now().year;
      final int century = (currentYear ~/ 100) * 100;
      year += century;
      if (year - currentYear > 20) {
        year -= 100;
      }
    }
    return year;
  }
}
