// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:intl4x/locale.dart' as intl_locale;
import 'package:intl4x/plural_rules.dart';

import 'intl4x_utils.dart';

final Map<String, PluralRules?> _pluralRulesCache = <String, PluralRules?>{};

/// Selects the plural form for [howMany] in [locale].
///
/// Mirrors `package:intl`'s `Intl.pluralLogic`, delegating exact numeric
/// matches (`=0`, `=1`, `=2`) and CLDR plural categories to
/// `package:intl4x`'s [PluralRules.select] (with `two -> few -> other`
/// fallback, integer truncation for whole-number doubles, `other` for negative
/// inputs, `ArgumentError` when [other] is `null`, and fallback to exact
/// matches then [other] on malformed [locale] strings).
T pluralLogic<T extends Object?>(
  num howMany, {
  T? zero,
  T? one,
  T? two,
  T? few,
  T? many,
  required T other,
  required String locale,
}) {
  ArgumentError.checkNotNull(other, 'other');
  // Truncate whole-number doubles because intl4x's PluralRules4X still treats
  // them as fractional (https://github.com/dart-lang/i18n/issues/1170).
  final int truncated = howMany.truncate();
  if (truncated == howMany) {
    howMany = truncated;
  }
  if (isIntl4xFormattingStubbed) {
    return other;
  }
  // Match Intl.pluralLogic, which did not take abs() for negative values.
  if (howMany < 0) {
    return other;
  }
  final Map<num, T>? exact = (zero != null || one != null || two != null)
      ? <num, T>{if (zero != null) 0: zero, if (one != null) 1: one, if (two != null) 2: two}
      : null;

  final PluralRules? rules = _getPluralRules(locale);
  if (rules == null) {
    return exact?[howMany] ?? other;
  }
  return rules.select(
    howMany,
    zero: zero,
    one: one,
    // Preserve Intl.pluralLogic's `two ?? few ?? other` fallback chain.
    two: two ?? few,
    few: few,
    many: many,
    other: other,
    exact: exact,
  );
}

PluralRules? _getPluralRules(String locale) {
  final String normalized = locale.replaceAll('_', '-');
  if (_pluralRulesCache.containsKey(normalized)) {
    return _pluralRulesCache[normalized];
  }
  // Fall back to `null` on malformed locale tags (matching Intl.pluralLogic's
  // 'default' fallback).
  final intl_locale.Locale? intlLocale = intl_locale.Locale.tryParse(normalized);
  final PluralRules? rules = intlLocale == null ? null : PluralRules(locale: intlLocale);
  putBoundedCacheEntry(_pluralRulesCache, normalized, rules);
  return rules;
}
