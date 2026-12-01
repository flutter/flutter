// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/gradle_properties.dart';

import '../../src/common.dart';

void main() {
  group('parseGradlePropertyLine', () {
    test('reads the key and value with any separator', () {
      for (final line in <String>[
        'android.newDsl=false',
        'android.newDsl = false',
        'android.newDsl:false',
        '  android.newDsl  :  false',
        'android.newDsl false',
        'android.newDsl\tfalse\r',
        'android.newDsl\ffalse',
      ]) {
        expect(parseGradlePropertyLine(line), (
          key: 'android.newDsl',
          value: 'false',
        ), reason: line);
      }
    });

    test('keeps trailing whitespace in the value, as java.util.Properties does', () {
      expect(parseGradlePropertyLine('android.builtInKotlin=true '), (
        key: 'android.builtInKotlin',
        value: 'true ',
      ));
    });

    test('reads a bare key as an empty value', () {
      expect(parseGradlePropertyLine('android.newDsl'), (key: 'android.newDsl', value: ''));
      expect(parseGradlePropertyLine('android.newDsl='), (key: 'android.newDsl', value: ''));
    });

    test('skips blank and comment lines', () {
      for (final line in <String>[
        '',
        '   ',
        '# android.newDsl=false',
        '  ! android.newDsl=false',
      ]) {
        expect(parseGradlePropertyLine(line), isNull, reason: line);
      }
    });
  });

  group('lastGradlePropertyValue', () {
    test('returns the value of the last entry for the key', () {
      expect(
        lastGradlePropertyValue(
          'android.newDsl=false\nandroid.useAndroidX=true\nandroid.newDsl=true\n',
          'android.newDsl',
        ),
        'true',
      );
    });

    test('lets a later bare key replace an earlier value', () {
      expect(
        lastGradlePropertyValue('android.newDsl=false\nandroid.newDsl\n', 'android.newDsl'),
        '',
      );
    });

    test('returns null when the key has no entry', () {
      expect(
        lastGradlePropertyValue(
          '# android.newDsl=false\nandroid.newDslExtra=true\n',
          'android.newDsl',
        ),
        isNull,
      );
    });
  });

  group('parseGradlePropertyBool', () {
    test('reads true and false in any case', () {
      expect(parseGradlePropertyBool('true'), isTrue);
      expect(parseGradlePropertyBool('TRUE'), isTrue);
      expect(parseGradlePropertyBool('false'), isFalse);
      expect(parseGradlePropertyBool('False'), isFalse);
    });

    test('returns null for other values, including trailing whitespace', () {
      for (final value in <String>['', 'yes', 'true ', 'false ', '0']) {
        expect(parseGradlePropertyBool(value), isNull, reason: '"$value"');
      }
    });
  });
}
