// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:fuchsia.builtin';
import 'dart:io';

String? OnEchoString(String? str) {
  print('Got echo string: $str');
  return str;
}

void main(List<String> args) {
  if (Platform.numberOfProcessors <= 0) {
    throw StateError(
      'Expected Platform.numberOfProcessors > 0, got ${Platform.numberOfProcessors}',
    );
  }
  receiveEchoStringCallback = OnEchoString;
}
