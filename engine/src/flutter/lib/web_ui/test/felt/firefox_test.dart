// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../dev/firefox.dart';

void main() {
  late Directory temp;
  late File preferences;
  const existing = 'user_pref("browser.aboutwelcome.enabled", false);\n';

  setUp(() {
    temp = Directory.systemTemp.createTempSync('felt_firefox_');
    preferences = File(path.join(temp.path, 'prefs.js'))..writeAsStringSync(existing);
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  test('macOS leaves a clean app bundle reached through a symlink untouched', () {
    final String contents = path.join(temp.path, 'Firefox.app', 'Contents');
    final executable = File(path.join(contents, 'MacOS', 'firefox'))..createSync(recursive: true);
    final link = Link(path.join(temp.path, 'firefox'))..createSync(executable.path);

    configureFirefoxUpdates(File(link.path), preferences, isMacOS: true);

    expect(Directory(path.join(temp.path, 'distribution')).existsSync(), isFalse);
    for (final folder in ['MacOS', 'Resources']) {
      expect(Directory(path.join(contents, folder, 'distribution')).existsSync(), isFalse);
    }
  });

  test('macOS disables automatic updates only in the test profile', () {
    final String contents = path.join(temp.path, 'Firefox.app', 'Contents');
    final executable = File(path.join(contents, 'MacOS', 'firefox'))..createSync(recursive: true);
    final policy = File(path.join(contents, 'Resources', 'distribution', 'policies.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('{"policies":{}}');

    configureFirefoxUpdates(executable, preferences, isMacOS: true);

    expect(preferences.readAsStringSync(), '${existing}user_pref("app.update.auto", false);\n');
    expect(Directory(path.join(executable.parent.path, 'distribution')).existsSync(), isFalse);
    expect(policy.readAsStringSync(), '{"policies":{}}');
  });

  test('Linux installs the policy beside the resolved CIPD executable', () {
    final binary = File(path.join(temp.path, 'cipd', 'firefox'))..createSync(recursive: true);
    final link = Link(path.join(temp.path, 'firefox'))..createSync(binary.path);

    configureFirefoxUpdates(File(link.path), preferences, isMacOS: false);

    final policy = File(path.join(binary.parent.path, 'distribution', 'policies.json'));
    expect(jsonDecode(policy.readAsStringSync()), {
      'policies': {'DisableAppUpdate': true},
    });
    expect(preferences.readAsStringSync(), existing);
  });
}
