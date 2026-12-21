// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:intl4x/calendar.dart' as intl_calendar;
import 'package:intl4x/locale.dart' as intl_locale;

const bool _allowBrittleI18nTesting = bool.fromEnvironment('intl4x.brittle_i18n_testing');

/// Maximum number of entries retained in per-locale `intl4x` lookup caches.
///
/// Larger than the built-in Material and Cupertino locale sets while preventing
/// unbounded growth when custom subclasses supply arbitrary locale names.
const int maxLocaleCacheEntries = 256;

/// Whether `package:intl4x` is currently returning deterministic test stubs
/// instead of localized formatting output.
///
/// Mirrors `intl4x`'s `isInTest` check (`#test.declarer` set without
/// `#test.allowFormatting: true` or `-Dintl4x.brittle_i18n_testing=true`) so
/// static caches do not persist stub values or leak real values across zones.
// TODO(mosuem): Use a public helper from package:intl4x once exposed instead
// of mirroring its internal zone-key check.
bool get isIntl4xFormattingStubbed =>
    !_allowBrittleI18nTesting &&
    Zone.current[#test.declarer] != null &&
    Zone.current[#test.allowFormatting] != true;

/// Stores [value] under [key] in [cache], evicting the oldest entry when
/// [maxLocaleCacheEntries] is reached.
void putBoundedCacheEntry<K, V>(Map<K, V> cache, K key, V value) {
  if (!cache.containsKey(key) && cache.length >= maxLocaleCacheEntries) {
    cache.remove(cache.keys.first);
  }
  cache[key] = value;
}

const Set<String> _nonGregorianDefaultLanguages = <String>{'fa', 'ps', 'th'};

/// Returns [locale] pinned to the Gregorian calendar for languages whose
/// default ICU4X calendar is non-Gregorian (`fa`, `ps` -> Persian; `th` ->
/// Buddhist), leaving other locales untouched.
///
/// Only use this for date/time formatters so `NumberFormat` locales remain free
/// of unnecessary `-u-ca-gregory` extensions.
intl_locale.Locale gregorianDateLocale(intl_locale.Locale locale) {
  return _nonGregorianDefaultLanguages.contains(locale.language)
      ? locale.withCalendar(intl_calendar.Calendar.gregorian)
      : locale;
}
