// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:intl4x/datetime_format.dart' as intl_datetime;

import 'intl4x_utils.dart';

/// A sentinel-based date parser for compact date strings.
///
/// Replaces `package:intl`'s `DateFormat.parseStrict` until `package:intl4x`
/// provides localized parsing or `formatToParts()`.
// TODO(mosuem): Replace with localized date parsing or formatToParts() once
// available in package:intl4x. Sentinel parsing returns null for non-Gregorian
// calendars (for example `th` Buddhist, `fa`/`ps` Persian, or
// `ja-u-ca-japanese` when the formatter does not use the Gregorian calendar)
// and numbering systems outside `_decimalZeroCodeUnits`, and requires exact
// literal separators (for example U+200F in `ar` and U+202F in `bg`/`mk`).
abstract final class DateParser {
  static final DateTime _sentinel = DateTime.utc(2026, 12, 17);
  static final Expando<Object> _patternCache = Expando<Object>('DateParser._patternCache');
  static final Object _invalidPattern = Object();

  // Zero code units (in strictly ascending order) for contiguous BMP Unicode
  // decimal digit blocks matching package:intl4x's NumberingSystem, covering
  // built-in locales such as `as`, `bn`, `fa`, `mr`, `my`, `ne`, `ps`, `ar-EG`,
  // and `ar-SA`.
  static const List<int> _decimalZeroCodeUnits = <int>[
    0x0660, // Arabic-Indic
    0x06F0, // Extended Arabic-Indic
    0x0966, // Devanagari
    0x09E6, // Bengali
    0x0A66, // Gurmukhi
    0x0AE6, // Gujarati
    0x0B66, // Odia
    0x0BE6, // Tamil
    0x0C66, // Telugu
    0x0CE6, // Kannada
    0x0D66, // Malayalam
    0x0E50, // Thai
    0x0ED0, // Lao
    0x0F20, // Tibetan
    0x1040, // Myanmar
    0x17E0, // Khmer
    0x1810, // Mongolian
    0x1946, // Limbu
    0x1B50, // Balinese
    0xFF10, // Fullwidth
  ];

  /// Parses [input] strictly against the compact date layout produced by
  /// [formatter], returning a local [DateTime] or `null` if invalid.
  ///
  /// When [formatter] uses a two-digit year, two-digit year inputs are expanded
  /// relative to [currentYear] (defaulting to `DateTime.now().year`) within a
  /// `-80..+20` year window matching `package:intl`.
  static DateTime? parse(
    String? input,
    intl_datetime.DateTimeFormatter formatter, {
    int? currentYear,
  }) {
    if (input == null || input.isEmpty) {
      return null;
    }

    final _DatePattern? pattern = _getPattern(formatter);
    if (pattern == null) {
      return null;
    }

    final String normalizedInput = _normalizeDigits(input);
    final RegExpMatch? match = pattern.regex.firstMatch(normalizedInput);
    if (match == null) {
      return null;
    }

    final String yearStr = match.group(pattern.yearGroup)!;
    final String monthStr = match.group(pattern.monthGroup)!;
    final String dayStr = match.group(pattern.dayGroup)!;

    final int? parsedYear = int.tryParse(yearStr, radix: 10);
    final int? month = int.tryParse(monthStr, radix: 10);
    final int? day = int.tryParse(dayStr, radix: 10);
    if (parsedYear == null || month == null || day == null) {
      return null;
    }

    final int year = _parseYear(
      parsedYear,
      yearStr.length,
      hasTwoDigitYear: pattern.hasTwoDigitYear,
      currentYear: currentYear,
    );

    if (year < 1 || month < 1 || month > 12 || day < 1 || day > 31) {
      return null;
    }

    try {
      final result = DateTime(year, month, day);
      if (result.year != year || result.month != month || result.day != day) {
        return null;
      }
      return result;
    } on ArgumentError {
      return null;
    }
  }

  static _DatePattern? _getPattern(intl_datetime.DateTimeFormatter formatter) {
    if (isIntl4xFormattingStubbed) {
      return _compilePattern(formatter);
    }
    final Object? cached = _patternCache[formatter];
    if (cached != null) {
      return cached is _DatePattern ? cached : null;
    }
    final _DatePattern? compiled = _compilePattern(formatter);
    _patternCache[formatter] = compiled ?? _invalidPattern;
    return compiled;
  }

  static _DatePattern? _compilePattern(intl_datetime.DateTimeFormatter formatter) {
    final String formattedSentinel = _normalizeDigits(formatter.format(_sentinel));

    final int mIndex = formattedSentinel.indexOf('12');
    final int dIndex = formattedSentinel.indexOf('17');
    int yIndex = formattedSentinel.indexOf('2026');
    var hasTwoDigitYear = false;
    var yLength = 4;
    if (yIndex == -1) {
      yIndex = formattedSentinel.indexOf('26');
      hasTwoDigitYear = true;
      yLength = 2;
    }

    if (yIndex == -1 || mIndex == -1 || dIndex == -1) {
      return null;
    }

    final fields =
        <({String type, int start, int end})>[
          (type: 'y', start: yIndex, end: yIndex + yLength),
          (type: 'M', start: mIndex, end: mIndex + 2),
          (type: 'd', start: dIndex, end: dIndex + 2),
        ]..sort(
          (({String type, int start, int end}) a, ({String type, int start, int end}) b) =>
              a.start.compareTo(b.start),
        );

    if (fields[0].end > fields[1].start || fields[1].end > fields[2].start) {
      return null;
    }

    final String prefix = formattedSentinel.substring(0, fields[0].start);
    final String sep0 = formattedSentinel.substring(fields[0].end, fields[1].start);
    final String sep1 = formattedSentinel.substring(fields[1].end, fields[2].start);
    final String suffix = formattedSentinel.substring(fields[2].end);

    final regex = RegExp(
      '^${RegExp.escape(prefix)}([0-9]+)${RegExp.escape(sep0)}'
      '([0-9]+)${RegExp.escape(sep1)}([0-9]+)${RegExp.escape(suffix)}\$',
    );

    late int yearGroup;
    late int monthGroup;
    late int dayGroup;
    for (var i = 0; i < 3; i++) {
      switch (fields[i].type) {
        case 'y':
          yearGroup = i + 1;
        case 'M':
          monthGroup = i + 1;
        case 'd':
          dayGroup = i + 1;
      }
    }

    return _DatePattern(
      regex: regex,
      yearGroup: yearGroup,
      monthGroup: monthGroup,
      dayGroup: dayGroup,
      hasTwoDigitYear: hasTwoDigitYear,
    );
  }

  static String _normalizeDigits(String input) {
    List<int>? buffer;
    for (var i = 0; i < input.length; i++) {
      final int unit = input.codeUnitAt(i);
      if (unit >= 0x0660) {
        for (final int zero in _decimalZeroCodeUnits) {
          if (unit >= zero && unit <= zero + 9) {
            buffer ??= List<int>.of(input.codeUnits);
            buffer[i] = 0x30 + (unit - zero);
            break;
          }
          if (unit < zero) {
            break;
          }
        }
      }
    }
    return buffer == null ? input : String.fromCharCodes(buffer);
  }

  static int _parseYear(
    int year,
    int digitCount, {
    required bool hasTwoDigitYear,
    int? currentYear,
  }) {
    if (hasTwoDigitYear && digitCount == 2) {
      // package:clock is not a direct dependency of flutter_localizations; use
      // DateTime.now() unless a caller provides [currentYear].
      final int referenceYear = currentYear ?? DateTime.now().year;
      final int century = (referenceYear ~/ 100) * 100;
      int expanded = century + year;
      if (expanded - referenceYear > 20) {
        expanded -= 100;
      } else if (expanded - referenceYear <= -80) {
        expanded += 100;
      }
      return expanded;
    }
    return year;
  }
}

final class _DatePattern {
  const _DatePattern({
    required this.regex,
    required this.yearGroup,
    required this.monthGroup,
    required this.dayGroup,
    required this.hasTwoDigitYear,
  });

  final RegExp regex;
  final int yearGroup;
  final int monthGroup;
  final int dayGroup;
  final bool hasTwoDigitYear;
}
