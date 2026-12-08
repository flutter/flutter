// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:intl4x/locale.dart' as intl_locale;
import 'package:intl4x/plural_rules.dart';

/// Selects the plural form for [howMany] in [locale].
///
/// Mirrors `package:intl`'s `Intl.pluralLogic`, checking exact numeric matches
/// (`=0`, `=1`, `=2`) before falling back to CLDR plural categories via
/// `package:intl4x`.
// TODO(intl4x): Replace with built-in exact-match plural logic once available.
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
  if (howMany == 0 && zero != null) {
    return zero;
  }
  if (howMany == 1 && one != null) {
    return one;
  }
  if (howMany == 2 && two != null) {
    return two;
  }

  final intl_locale.Locale intlLocale = intl_locale.Locale.parse(locale.replaceAll('_', '-'));
  return PluralRules(locale: intlLocale).select(
    howMany,
    zero: zero,
    one: one,
    two: two,
    few: few,
    many: many,
    other: other,
  );
}
