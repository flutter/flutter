// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('vm')
library;

import 'package:test/test.dart';

import '../../dev/firefox.dart';

void main() {
  Iterable<String> firstRunSettings({required bool isMacOS, required bool headless}) {
    final String profile = firefoxPreferences(isMacOS: isMacOS, headless: headless);
    return profile
        .split('\n')
        .where(
          (String line) =>
              line.startsWith('user_pref("termsofuse.') ||
              line.startsWith('user_pref("datareporting.') ||
              line.startsWith('user_pref("telemetry.fog.'),
        );
  }

  test('headless macOS skips the first-run dialog without recording acceptance', () {
    expect(
      firstRunSettings(isMacOS: true, headless: true),
      unorderedEquals(<String>[
        'user_pref("datareporting.policy.dataSubmissionEnabled", false);',
        'user_pref("datareporting.healthreport.uploadEnabled", false);',
        'user_pref("datareporting.usage.uploadEnabled", false);',
        'user_pref("telemetry.fog.test.localhost_port", -1);',
        'user_pref("termsofuse.bypassNotification", true);',
      ]),
    );
  });

  test('interactive macOS and other platforms keep their default first-run settings', () {
    expect(firstRunSettings(isMacOS: true, headless: false), isEmpty);
    expect(firstRunSettings(isMacOS: false, headless: true), isEmpty);
    expect(firstRunSettings(isMacOS: false, headless: false), isEmpty);
  });
}
