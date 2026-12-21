// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_localizations/src/utils/plural_rules.dart';
import 'package:flutter_test/flutter_test.dart';

const bool _allowBrittleI18nTesting = bool.fromEnvironment('intl4x.brittle_i18n_testing');

T _withFormatting<T>(T Function() body) {
  return runZoned(body, zoneValues: const <Object?, Object?>{#test.allowFormatting: true});
}

void main() {
  test('matches exact 0, 1, 2 cases and CLDR categories', () {
    _withFormatting(() {
      expect(pluralLogic(0, zero: 'zero', one: 'one', other: 'other', locale: 'en'), 'zero');
      expect(pluralLogic(1, one: 'one', other: 'other', locale: 'en'), 'one');
      expect(pluralLogic(2, two: 'two', other: 'other', locale: 'en'), 'two');
      expect(pluralLogic(5, one: 'one', two: 'two', other: 'other', locale: 'en'), 'other');
    });
  });

  test('falls back from two to few to other', () {
    _withFormatting(() {
      expect(pluralLogic(2, one: 'one', few: 'few', other: 'other', locale: 'ar'), 'few');
      expect(pluralLogic(102, one: 'one', few: 'few', other: 'other', locale: 'sl'), 'few');
      expect(pluralLogic(2, one: 'one', few: 'few', other: 'other', locale: 'en'), 'other');
    });
  });

  test('truncates integer-valued doubles and rejects non-finite numbers', () {
    _withFormatting(() {
      expect(
        pluralLogic(21.0, one: 'one', few: 'few', many: 'many', other: 'other', locale: 'ru'),
        'one',
      );
      expect(
        pluralLogic(21.0, one: 'one', few: 'few', many: 'many', other: 'other', locale: 'pl'),
        'many',
      );
      expect(pluralLogic(1.0, one: 'one', other: 'other', locale: 'en'), 'one');
      expect(pluralLogic(-0.0, zero: 'zero', other: 'other', locale: 'en'), 'zero');
      expect(pluralLogic(1.5, one: 'one', other: 'other', locale: 'en'), 'other');
      expect(() => pluralLogic(double.nan, other: 'other', locale: 'en'), throwsUnsupportedError);
      expect(
        () => pluralLogic(double.infinity, other: 'other', locale: 'en'),
        throwsUnsupportedError,
      );
    });
  });

  test('returns other for negative numbers and rejects null other', () {
    _withFormatting(() {
      expect(pluralLogic(-1, one: 'one', other: 'other', locale: 'en'), 'other');
      expect(pluralLogic(-1, one: 'one', few: 'few', other: 'other', locale: 'ru'), 'other');
      expect(
        () => pluralLogic<String?>(1, one: 'one', other: null, locale: 'en'),
        throwsArgumentError,
      );
    });
  });

  test('falls back to other on malformed locale tags', () {
    _withFormatting(() {
      expect(pluralLogic(5, one: 'one', other: 'other', locale: 'not_a_valid_locale!'), 'other');
      expect(pluralLogic(5, one: 'one', other: 'other', locale: ''), 'other');
      expect(pluralLogic(5, one: 'one', other: 'other', locale: 'C'), 'other');
    });
  });

  test('returns other consistently when intl4x is in stub mode', () {
    if (_allowBrittleI18nTesting) {
      return;
    }
    expect(pluralLogic(0, zero: 'zero', other: 'other', locale: 'en'), 'other');
    expect(pluralLogic(1, one: 'one', other: 'other', locale: 'en'), 'other');
    expect(pluralLogic(2, two: 'two', other: 'other', locale: 'en'), 'other');
    expect(pluralLogic(21, one: 'one', other: 'other', locale: 'ru'), 'other');
  });
}
