// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/services.dart';

class MockClipboard {
  MockClipboard({this.hasStringsThrows = false});

  final bool hasStringsThrows;

  dynamic clipboardData = <String, dynamic>{'text': null};

  Future<Object?> handleMethodCall(MethodCall methodCall) async {
    switch (methodCall.method) {
      case 'Clipboard.getData':
        return clipboardData;
      case 'Clipboard.hasStrings':
        if (hasStringsThrows) {
          throw Exception();
        }
        final requestedFormat = methodCall.arguments as String?;
        final clipboardDataMap = clipboardData as Map<String, dynamic>?;
        final text = clipboardDataMap?['text'] as String?;
        if (requestedFormat == null || requestedFormat == Clipboard.kTextPlain) {
          return <String, bool>{'value': text != null && text.isNotEmpty};
        }
        final data = clipboardDataMap?['data'] as List<int>?;
        final storedFormat = clipboardDataMap?['format'] as String?;
        return <String, bool>{
          'value':
              data != null &&
              data.isNotEmpty &&
              (storedFormat == null || storedFormat == requestedFormat),
        };
      case 'Clipboard.setData':
        clipboardData = methodCall.arguments;
    }
    return null;
  }
}
