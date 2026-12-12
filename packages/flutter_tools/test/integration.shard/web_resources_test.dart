// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/web/web_resources.dart';

import '../src/common.dart';
import 'test_utils.dart';

void main() {
  late Directory tempDirectory;
  late Directory webDirectory;

  setUp(() {
    tempDirectory = createResolvedTempDirectorySync('web_resources.');
    webDirectory = tempDirectory.childDirectory('web')..createSync();
  });

  tearDown(() {
    tryToDelete(tempDirectory);
  });

  test('excludes a differently cased reserved directory on a case-insensitive filesystem', () {
    webDirectory.childFile('FLAVORS/staging/private.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('staging');
    webDirectory.childFile('FLAVORS/production/private.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('production');
    if (!webDirectory.childDirectory('flavors').existsSync()) {
      markTestSkipped('Requires a case-insensitive filesystem.');
      return;
    }
    expect(resolveWebResources(webDirectory: webDirectory), isEmpty);
    final List<WebResource> resources = resolveWebResources(
      webDirectory: webDirectory,
      flavor: 'staging',
    );
    expect(resources.map((WebResource resource) => resource.relativePath), <String>['private.txt']);
    expect(resources.single.file.readAsStringSync(), 'staging');
  });

  for (final (String sharedName, String flavorName) in <(String, String)>[
    ('robots.txt', 'ROBOTS.txt'),
    ('ROBOTS.txt', 'robots.txt'),
    ('icons/Logo.png', 'ICONS/logo.PNG'),
  ]) {
    test(
      'preserves override precedence for $sharedName and $flavorName on a case-insensitive filesystem',
      () {
        webDirectory.childFile(sharedName)
          ..createSync(recursive: true)
          ..writeAsStringSync('shared');
        if (!webDirectory.childFile(flavorName).existsSync()) {
          markTestSkipped('Requires a case-insensitive filesystem.');
          return;
        }
        webDirectory.childDirectory('flavors').childDirectory('staging').childFile(flavorName)
          ..createSync(recursive: true)
          ..writeAsStringSync('staging');
        final List<WebResource> resources = resolveWebResources(
          webDirectory: webDirectory,
          flavor: 'staging',
        );
        expect(resources.single.relativePath, sharedName);
        expect(resources.single.file.readAsStringSync(), 'staging');
      },
    );
  }
}
