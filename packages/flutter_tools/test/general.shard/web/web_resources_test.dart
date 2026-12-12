// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/web/web_resources.dart';

import '../../src/common.dart';

void main() {
  late MemoryFileSystem fileSystem;
  late Directory webDirectory;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    webDirectory = fileSystem.directory('/app/web')..createSync(recursive: true);
  });

  File writeFile(String relativePath, {String? inDirectory}) {
    final File file = fileSystem.file(
      fileSystem.path.joinAll(<String>[
        inDirectory ?? webDirectory.path,
        ...relativePath.split('/'),
      ]),
    );
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(relativePath);
    return file;
  }

  List<String> getResourcePaths(List<WebResource> resources) => <String>[
    for (final WebResource resource in resources) resource.relativePath,
  ];

  test('returns shared resources when no flavor is given', () {
    writeFile('index.html');
    writeFile('manifest.json');
    writeFile('icons/icon.png');

    final List<WebResource> resources = resolveWebResources(webDirectory: webDirectory);

    expect(getResourcePaths(resources), <String>['icons/icon.png', 'index.html', 'manifest.json']);
  });

  test('does not expose the flavors directory as a resource path', () {
    writeFile('index.html');
    writeFile('flavors/staging/manifest.json');

    final List<WebResource> resources = resolveWebResources(
      webDirectory: webDirectory,
      flavor: 'staging',
    );

    expect(getResourcePaths(resources), <String>['index.html', 'manifest.json']);
    expect(
      getResourcePaths(resources).where((String path) => path.startsWith('flavors/')),
      isEmpty,
    );
  });

  test('a flavor file replaces the shared file', () {
    writeFile('index.html');
    writeFile('manifest.json');
    final File flavorManifest = writeFile('flavors/staging/manifest.json');

    final List<WebResource> resources = resolveWebResources(
      webDirectory: webDirectory,
      flavor: 'staging',
    );

    expect(getResourcePaths(resources), <String>['index.html', 'manifest.json']);
    final WebResource manifest = resources.firstWhere(
      (WebResource resource) => resource.relativePath == 'manifest.json',
    );
    expect(manifest.file.path, flavorManifest.path);
  });

  test('keeps differently cased resources distinct on a case-sensitive filesystem', () {
    final File shared = writeFile('robots.txt');
    final File override = writeFile('flavors/staging/ROBOTS.txt');
    final List<WebResource> resources = resolveWebResources(
      webDirectory: webDirectory,
      flavor: 'staging',
    );
    expect(getResourcePaths(resources), <String>['ROBOTS.txt', 'robots.txt']);
    expect(resources.first.file.path, override.path);
    expect(resources.last.file.path, shared.path);
  });

  test('files that only exist in the flavor directory are added', () {
    writeFile('index.html');
    writeFile('flavors/staging/robots.txt');

    final List<WebResource> resources = resolveWebResources(
      webDirectory: webDirectory,
      flavor: 'staging',
    );

    expect(getResourcePaths(resources), <String>['index.html', 'robots.txt']);
  });

  test('nested directories are merged rather than replaced', () {
    writeFile('.well-known/assetlinks.json');
    writeFile('flavors/staging/.well-known/apple-app-site-association');

    final List<WebResource> resources = resolveWebResources(
      webDirectory: webDirectory,
      flavor: 'staging',
    );

    expect(getResourcePaths(resources), <String>[
      '.well-known/apple-app-site-association',
      '.well-known/assetlinks.json',
    ]);
  });

  test('other flavor directories are never included', () {
    writeFile('index.html');
    writeFile('flavors/development/index.html');
    writeFile('flavors/staging/manifest.json');

    final List<WebResource> resources = resolveWebResources(
      webDirectory: webDirectory,
      flavor: 'development',
    );

    expect(getResourcePaths(resources), <String>['index.html']);
  });

  test('a missing flavor directory falls back to shared resources', () {
    writeFile('index.html');
    writeFile('manifest.json');

    final List<WebResource> resources = resolveWebResources(
      webDirectory: webDirectory,
      flavor: 'production',
    );

    expect(getResourcePaths(resources), <String>['index.html', 'manifest.json']);
  });

  for (final style in <FileSystemStyle>[FileSystemStyle.posix, FileSystemStyle.windows]) {
    group('$style', () {
      setUp(() {
        fileSystem = MemoryFileSystem.test(style: style);
        webDirectory = fileSystem.directory(
          style == FileSystemStyle.windows ? r'C:\app\web' : '/app/web',
        )..createSync(recursive: true);
      });

      for (final flavor in <String>[
        '..',
        '.',
        '../app',
        'a/b',
        r'a\b',
        '',
        'C:foo',
        'bad\nname',
        'bad\u007fname',
      ]) {
        test('rejects invalid flavor ${flavor.codeUnits}', () {
          expect(
            () => resolveWebResources(webDirectory: webDirectory, flavor: flavor),
            throwsToolExit(message: 'Invalid web flavor'),
          );
          expect(
            () => resolveWebResourceFile(
              webDirectory: webDirectory,
              relativePath: 'index.html',
              flavor: flavor,
            ),
            throwsToolExit(message: 'Invalid web flavor'),
          );
        });
      }

      test('resolves overrides with portable resource paths', () {
        writeFile('icons/shared.png');
        final File override = writeFile('flavors/staging/icons/shared.png');
        writeFile('flavors/staging/icons/extra.png');
        final List<WebResource> resources = resolveWebResources(
          webDirectory: webDirectory,
          flavor: 'staging',
        );
        expect(getResourcePaths(resources), <String>['icons/extra.png', 'icons/shared.png']);
        expect(resources.last.file.path, override.path);
      });
    });
  }

  test('follows working top-level symlinks', () {
    final File target = writeFile('target.txt', inDirectory: '/app');
    fileSystem.link('/app/web/linked.txt').createSync(target.path);
    expect(getResourcePaths(resolveWebResources(webDirectory: webDirectory)), <String>[
      'linked.txt',
    ]);
  });

  test('a missing web directory resolves to no resources', () {
    expect(
      resolveWebResources(webDirectory: fileSystem.directory('/app/missing'), flavor: 'staging'),
      isEmpty,
    );
  });

  test('resolveWebResourceFile prefers the flavor file', () {
    writeFile('index.html');
    final File flavorIndex = writeFile('flavors/staging/index.html');

    final File? resolved = resolveWebResourceFile(
      webDirectory: webDirectory,
      relativePath: 'index.html',
      flavor: 'staging',
    );

    expect(resolved?.path, flavorIndex.path);
  });

  test('resolveWebResourceFile falls back to the shared file', () {
    final File sharedIndex = writeFile('index.html');

    final File? resolved = resolveWebResourceFile(
      webDirectory: webDirectory,
      relativePath: 'index.html',
      flavor: 'staging',
    );

    expect(resolved?.path, sharedIndex.path);
  });

  test('resolveWebResourceFile returns null when neither file exists', () {
    expect(
      resolveWebResourceFile(
        webDirectory: webDirectory,
        relativePath: 'index.html',
        flavor: 'staging',
      ),
      isNull,
    );
  });
}
