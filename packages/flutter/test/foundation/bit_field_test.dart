// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

enum _TestEnum { a, b, c, d, e, f, g, h }

void main() {
  test('BitField control test', () {
    final field = BitField<_TestEnum>(8);

    for (final _TestEnum enumInstance in _TestEnum.values) {
      expect(field[enumInstance], isFalse);
    }

    field[_TestEnum.d] = true;
    field[_TestEnum.e] = true;

    expect(field[_TestEnum.c], isFalse);
    expect(field[_TestEnum.d], isTrue);
    expect(field[_TestEnum.e], isTrue);

    field[_TestEnum.e] = false;

    expect(field[_TestEnum.c], isFalse);
    expect(field[_TestEnum.d], isTrue);
    expect(field[_TestEnum.e], isFalse);

    field.reset();

    expect(field[_TestEnum.c], isFalse);
    expect(field[_TestEnum.d], isFalse);
    expect(field[_TestEnum.e], isFalse);

    field.reset(true);

    expect(field[_TestEnum.c], isTrue);
    expect(field[_TestEnum.d], isTrue);
    expect(field[_TestEnum.e], isTrue);
  }, skip: isBrowser); // [intended] BitField is not supported when compiled to Javascript.

  test('BitField.filed control test', () {
    final field1 = BitField<_TestEnum>.filled(8, true);

    for (final _TestEnum enumInstance in _TestEnum.values) {
      expect(field1[enumInstance], isTrue);
    }

    final field2 = BitField<_TestEnum>.filled(8, false);

    for (final _TestEnum enumInstance in _TestEnum.values) {
      expect(field2[enumInstance], isFalse);
    }
  }, skip: isBrowser); // [intended] BitField is not supported when compiled to Javascript.
}
