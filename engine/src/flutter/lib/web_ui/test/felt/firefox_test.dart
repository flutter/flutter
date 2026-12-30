// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../../dev/common.dart';
import '../../dev/firefox_installer.dart';

const Map<String, String> _luciEnvWithoutFirefox = <String, String>{
  'LUCI_CONTEXT': '/tmp/luci_context.json',
};

void main() {
  group('FirefoxInstaller LUCI guard', () {
    test('getOrInstallFirefox rejects missing FIREFOX_EXECUTABLE on LUCI', () async {
      for (final version in const <String>['148.0', 'latest']) {
        await expectLater(
          getOrInstallFirefox(
            version,
            infoLog: DevNull(),
            platformEnvironment: _luciEnvWithoutFirefox,
          ),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              contains('FIREFOX_EXECUTABLE'),
            ),
          ),
        );
      }
    });

    test('getOrInstallFirefox rejects blank FIREFOX_EXECUTABLE on LUCI', () async {
      await expectLater(
        getOrInstallFirefox(
          '148.0',
          infoLog: DevNull(),
          platformEnvironment: const <String, String>{
            'LUCI_CONTEXT': '/tmp/luci_context.json',
            'FIREFOX_EXECUTABLE': '   ',
          },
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
        platformEnvironment: const <String, String>{
          'LUCI_CONTEXT': '/tmp/luci_context.json',
          'FIREFOX_EXECUTABLE': '/cipd/firefox/firefox',
        },
      );

      expect(installation.version, 'cipd');
      expect(installation.executable, '/cipd/firefox/firefox');
    });

    test('FirefoxInstaller.install rejects downloading Firefox on LUCI', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync('web_ui_firefox_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final installer = FirefoxInstaller(
        version: '0.0.0-test',
        installationDir: tempDir,
        platformEnvironment: _luciEnvWithoutFirefox,
      );
      addTearDown(installer.close);

      await expectLater(
        installer.install(),
        throwsA(isA<StateError>().having((StateError e) => e.message, 'message', contains('LUCI'))),
      );
      expect(installer.versionDir.existsSync(), isFalse);
    });

    test('FirefoxInstaller.latest rejects before network fetch on LUCI', () async {
      await expectLater(
        FirefoxInstaller.latest(platformEnvironment: _luciEnvWithoutFirefox),
        throwsA(isA<StateError>().having((StateError e) => e.message, 'message', contains('LUCI'))),
      );
    });
  });
}
