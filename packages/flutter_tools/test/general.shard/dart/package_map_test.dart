// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/dart/package_map.dart';
import 'package:package_config/package_config.dart';

import '../../src/common.dart';

void main() {
  group('findPackageConfigFile', () {
    late FileSystem fileSystem;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
    });

    test('should find an immediate .dart_tool/package_config.json', () {
      fileSystem.file('.dart_tool/package_config.json').createSync(recursive: true);
      expect(findPackageConfigFile(fileSystem.currentDirectory), isNotNull);
    });

    test('should find a parent .dart_tool/package_config.json', () {
      fileSystem.file('.dart_tool/package_config.json').createSync(recursive: true);
      fileSystem.currentDirectory.childDirectory('child').createSync(recursive: true);
      expect(findPackageConfigFile(fileSystem.currentDirectory.childDirectory('child')), isNotNull);
    });

    test('should not find a .dart_tool/package_config.json in an existing directory', () {
      fileSystem.currentDirectory.childDirectory('child').createSync(recursive: true);
      expect(findPackageConfigFile(fileSystem.currentDirectory.childDirectory('child')), isNull);
    });

    // Regression test: https://github.com/flutter/flutter/issues/163901.
    test('should not find a .dart_tool/package_config.json in a missing directory', () {
      expect(findPackageConfigFile(fileSystem.currentDirectory.childDirectory('missing')), isNull);
    });

    // Regression test: https://github.com/flutter/flutter/issues/163901.
    test('should find a .dart_tool/package_config.json in a parent of a missing directory', () {
      fileSystem.file('.dart_tool/package_config.json').createSync(recursive: true);
      expect(
        findPackageConfigFile(fileSystem.currentDirectory.childDirectory('missing')),
        isNotNull,
      );
    });

    test('Works with a relative directory', () {
      final Directory child = fileSystem.currentDirectory.childDirectory('child');

      child.createSync(recursive: true);
      fileSystem.file('.dart_tool/package_config.json').createSync(recursive: true);
      fileSystem.currentDirectory = child;
      expect(findPackageConfigFile(fileSystem.directory('.')), isNotNull);
    });
  });

  group('currentPackageConfig', () {
    late FileSystem fileSystem;
    late BufferLogger logger;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
    });

    tearDown(() {
      debugIgnorePackageConfigSync = false;
    });

    test('should load from CWD if Isolate.packageConfigSync is null', () async {
      debugIgnorePackageConfigSync = true;

      // Create a valid package config in CWD
      final File packageConfig = fileSystem.file('.dart_tool/package_config.json');
      packageConfig.createSync(recursive: true);
      packageConfig.writeAsStringSync('{"configVersion": 2, "packages": []}');

      final PackageConfig config = await currentPackageConfig(
        context: _TestPackageConfigContext(
          fs: fileSystem,
          logger: logger,
          platform: FakePlatform(script: Uri.parse('file:///ambient/bin/main.dart')),
        ),
      );
      expect(config.version, 2);
    });

    test('should load from script directory if CWD has no package config', () async {
      debugIgnorePackageConfigSync = true;

      // CWD = '/cwd_dir'
      // Script = '/script_dir/bin/flutter_tools.dart'
      // Package config = '/script_dir/.dart_tool/package_config.json'

      final Directory cwd = fileSystem.directory('/cwd_dir')..createSync();
      fileSystem.currentDirectory = cwd;

      final File packageConfig = fileSystem.file('/script_dir/.dart_tool/package_config.json');
      packageConfig.createSync(recursive: true);
      packageConfig.writeAsStringSync('{"configVersion": 2, "packages": []}');

      final PackageConfig config = await currentPackageConfig(
        context: _TestPackageConfigContext(
          fs: fileSystem,
          logger: logger,
          platform: FakePlatform(script: Uri.parse('file:///script_dir/bin/flutter_tools.dart')),
        ),
      );
      expect(config.version, 2);
    });

    test('should throw ToolExit if package config cannot be found', () async {
      debugIgnorePackageConfigSync = true;

      await expectLater(
        currentPackageConfig(
          context: _TestPackageConfigContext(
            fs: fileSystem,
            logger: logger,
            platform: FakePlatform(script: Uri.parse('file:///script_dir/bin/flutter_tools.dart')),
          ),
        ),
        throwsToolExit(message: 'Failed to resolve package configuration'),
      );
    });
  });

  group('PackageConfigWorkspaceExtension', () {
    test('toPackageUriForWorkspace finds most specific package in pub workspace', () {
      final packageConfig = PackageConfig(<Package>[
        Package(
          'root',
          Uri.parse('file:///workspace/'),
          packageUriRoot: Uri.parse('file:///workspace/lib/'),
        ),
        Package(
          'member',
          Uri.parse('file:///workspace/lib/member/'),
          packageUriRoot: Uri.parse('file:///workspace/lib/member/lib/'),
        ),
      ]);

      expect(
        packageConfig.toPackageUriForWorkspace(Uri.parse('file:///workspace/lib/foo.dart')),
        Uri.parse('package:root/foo.dart'),
      );
      expect(
        packageConfig.toPackageUriForWorkspace(
          Uri.parse('file:///workspace/lib/member/lib/bar.dart'),
        ),
        Uri.parse('package:member/bar.dart'),
      );
      expect(
        packageConfig.toPackageUriForWorkspace(Uri.parse('package:member/bar.dart')),
        Uri.parse('package:member/bar.dart'),
      );
    });
  });

  group('loadPackageConfigWithLogging', () {
    late FileSystem fileSystem;
    late BufferLogger logger;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
    });

    test('loads valid package_config.json', () async {
      final File packageConfigFile = fileSystem.file('.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"configVersion": 2, "packages": []}');

      final PackageConfig config = await loadPackageConfigWithLogging(
        packageConfigFile,
        logger: logger,
      );

      expect(config.version, 2);
      expect(config.packages, isEmpty);
      expect(logger.errorText, isEmpty);
    });

    test('throws ToolExit with pub get suggestion when file is invalid', () async {
      final File packageConfigFile = fileSystem.file('.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{invalid json}');

      await expectLater(
        () => loadPackageConfigWithLogging(packageConfigFile, logger: logger),
        throwsToolExit(message: ''),
      );

      expect(
        logger.errorText,
        contains('The package configuration file .dart_tool/package_config.json is invalid'),
      );
      expect(logger.errorText, contains('Try running "flutter pub get" to regenerate it.'));
    });

    test('returns empty PackageConfig when file missing and throwOnError is false', () async {
      final File packageConfigFile = fileSystem.file('.dart_tool/package_config.json');

      final PackageConfig config = await loadPackageConfigWithLogging(
        packageConfigFile,
        logger: logger,
        throwOnError: false,
      );

      expect(config, PackageConfig.empty);
      expect(logger.errorText, isEmpty);
    });

    test('returns empty PackageConfig when file is invalid and throwOnError is false', () async {
      final File packageConfigFile = fileSystem.file('.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{invalid json}');

      final PackageConfig config = await loadPackageConfigWithLogging(
        packageConfigFile,
        logger: logger,
        throwOnError: false,
      );

      expect(config, PackageConfig.empty);
      expect(logger.errorText, isEmpty);
    });
  });
}

class _TestPackageConfigContext implements PackageConfigContext {
  const _TestPackageConfigContext({required this.fs, required this.logger, required this.platform});

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final Platform platform;
}
