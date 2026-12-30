// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../dev/common.dart';
import '../../dev/firefox.dart';
import '../../dev/firefox_installer.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('web_ui_firefox_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('resolveFirefoxInstallationDir', () {
    test('uses ~/Library/Caches outside .dart_tool on macOS when HOME is set', () {
      final dartToolDir = Directory(p.join(tempDir.path, 'web_ui', '.dart_tool'));
      final String homeDir = p.join(tempDir.path, 'home');

      final Directory resolved = resolveFirefoxInstallationDir(
        isMacOS: true,
        platformEnvironment: <String, String>{'HOME': homeDir},
        webUiDartToolDir: dartToolDir,
        systemTemp: tempDir,
      );

      expect(resolved.path, p.join(homeDir, 'Library', 'Caches', 'flutter_web_ui', 'firefox'));
      expect(p.isWithin(dartToolDir.path, resolved.path), isFalse);
    });

    test('falls back to systemTemp outside .dart_tool on macOS when HOME is unset', () {
      final dartToolDir = Directory(p.join(tempDir.path, 'web_ui', '.dart_tool'));

      final Directory resolved = resolveFirefoxInstallationDir(
        isMacOS: true,
        platformEnvironment: const <String, String>{},
        webUiDartToolDir: dartToolDir,
        systemTemp: tempDir,
      );

      expect(resolved.path, p.join(tempDir.path, 'flutter_web_ui_firefox'));
      expect(p.isWithin(dartToolDir.path, resolved.path), isFalse);
    });

    test('keeps web_ui/.dart_tool/firefox on non-macOS platforms', () {
      final dartToolDir = Directory(p.join(tempDir.path, 'web_ui', '.dart_tool'));

      final Directory resolved = resolveFirefoxInstallationDir(
        isMacOS: false,
        platformEnvironment: const <String, String>{'HOME': '/unused'},
        webUiDartToolDir: dartToolDir,
        systemTemp: tempDir,
      );

      expect(resolved.path, p.join(dartToolDir.path, 'firefox'));
    });
  });

  group('LUCI guard', () {
    test('FirefoxInstaller.install rejects downloading Firefox on LUCI', () async {
      final installer = FirefoxInstaller(
        version: '148.0',
        installationDir: tempDir,
        isLuciOverride: true,
      );
      addTearDown(installer.close);

      await expectLater(
        installer.install(),
        throwsA(isA<StateError>().having((StateError e) => e.message, 'message', contains('LUCI'))),
      );
      expect(installer.versionDir.existsSync(), isFalse);
    });

    test('getOrInstallFirefox rejects missing FIREFOX_EXECUTABLE on LUCI', () async {
      await expectLater(
        getOrInstallFirefox(
          '148.0',
          infoLog: DevNull(),
          platformEnvironment: const <String, String>{},
          isLuciOverride: true,
          installationDir: tempDir,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('FIREFOX_EXECUTABLE'),
          ),
        ),
      );
    });

    test('getOrInstallFirefox uses FIREFOX_EXECUTABLE on LUCI when set', () async {
      final BrowserInstallation installation = await getOrInstallFirefox(
        '148.0',
        infoLog: DevNull(),
        platformEnvironment: const <String, String>{'FIREFOX_EXECUTABLE': '/cipd/firefox/firefox'},
        isLuciOverride: true,
        installationDir: tempDir,
      );

      expect(installation.version, 'cipd');
      expect(installation.executable, '/cipd/firefox/firefox');
    });
  });

  group('Firefox update policy and profile prefs', () {
    test('disables auto-update in prefs.js and skips bundle policy on macOS', () {
      final String prefs = buildFirefoxProfilePrefs(isCi: false, isMacOS: true);
      expect(prefs, contains('user_pref("app.update.auto", false);'));

      final appBinDir = Directory(p.join(tempDir.path, 'Firefox.app', 'Contents', 'MacOS'))
        ..createSync(recursive: true);
      final executable = File(p.join(appBinDir.path, 'firefox'))..createSync();

      writeFirefoxUpdatePolicy(executable.path, isMacOS: true);

      expect(Directory(p.join(appBinDir.path, 'distribution')).existsSync(), isFalse);
    });

    test('writes distribution/policies.json next to resolved binary on Linux', () {
      final String prefs = buildFirefoxProfilePrefs(isCi: true, isMacOS: false);
      expect(prefs, isNot(contains('app.update.auto')));
      expect(prefs, contains('user_pref("gfx.webrender.software", true);'));

      final realDir = Directory(p.join(tempDir.path, 'cipd_firefox'))..createSync(recursive: true);
      final realExecutable = File(p.join(realDir.path, 'firefox'))..createSync();
      final symlinkDir = Directory(p.join(tempDir.path, 'bin'))..createSync(recursive: true);
      final symlink = Link(p.join(symlinkDir.path, 'firefox'))..createSync(realExecutable.path);

      writeFirefoxUpdatePolicy(symlink.path, isMacOS: false);

      final policiesFile = File(p.join(realDir.path, 'distribution', 'policies.json'));
      expect(policiesFile.existsSync(), isTrue);
      final decoded = jsonDecode(policiesFile.readAsStringSync()) as Map<String, Object?>;
      expect(decoded, <String, Object?>{
        'policies': <String, Object?>{'DisableAppUpdate': true},
      });
    });
  });
}
