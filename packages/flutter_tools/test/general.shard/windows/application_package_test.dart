// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/windows/application_package.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';

void main() {
  group('PrebuiltWindowsApp', () {
    late FakeOperatingSystemUtils os;
    late FileSystem fileSystem;
    late BufferLogger logger;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      os = FakeOperatingSystemUtils();
      logger = BufferLogger.test();
    });

    test('Error on non-existing exe file', () {
      final windowsApp = WindowsApp.fromPrebuiltApp(
        fileSystem.file('not_existing.exe'),
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: os,
      ) as PrebuiltWindowsApp?;

      expect(windowsApp, isNull);
      expect(logger.errorText, contains('File "not_existing.exe" does not exist.'));
    });

    test('Success on exe file', () {
      fileSystem.file('file.exe').createSync();
      final windowsApp =
          WindowsApp.fromPrebuiltApp(
                fileSystem.file('file.exe'),
                fileSystem: fileSystem,
                logger: logger,
                operatingSystemUtils: os,
              )!
              as PrebuiltWindowsApp;

      expect(windowsApp.name, 'file.exe');
    });

    test('Error on non-existing zip file', () {
      final windowsApp = WindowsApp.fromPrebuiltApp(
        fileSystem.file('not_existing.zip'),
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: os,
      ) as PrebuiltWindowsApp?;

      expect(windowsApp, isNull);
      expect(logger.errorText, contains('File "not_existing.zip" does not exist.'));
    });

    test('Bad zipped app, no payload dir', () {
      fileSystem.file('app.zip').createSync();
      final windowsApp = WindowsApp.fromPrebuiltApp(
        fileSystem.file('app.zip'),
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: os,
      ) as PrebuiltWindowsApp?;

      expect(windowsApp, isNull);
      expect(logger.errorText, contains('Cannot find .exe files in the zip archive.'));
    });

    test('Bad zipped app, unzip throws ProcessException', () {
      fileSystem.file('app.zip').createSync();
      os.unzipOverride = (File zipFile, Directory targetDirectory) {
        throw const ProcessException('tar.exe', <String>['-xf', 'app.zip'], 'Corrupt archive');
      };
      final WindowsApp? windowsApp = WindowsApp.fromPrebuiltApp(
        fileSystem.file('app.zip'),
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: os,
      );

      expect(windowsApp, isNull);
      expect(
        logger.errorText,
        contains('Invalid prebuilt Windows app. Unable to extract from archive.'),
      );
    });

    test('Bad zipped app, unzip throws ToolExit', () {
      fileSystem.file('app.zip').createSync();
      os.unzipOverride = (File zipFile, Directory targetDirectory) {
        throwToolExit(r'Unable to find "C:\Windows\System32\tar.exe". Unable to extract app.zip.');
      };

      expect(
        () => WindowsApp.fromPrebuiltApp(
          fileSystem.file('app.zip'),
          fileSystem: fileSystem,
          logger: logger,
          operatingSystemUtils: os,
        ),
        throwsToolExit(
          message: r'Unable to find "C:\Windows\System32\tar.exe". Unable to extract app.zip.',
        ),
      );
    });

    test('Bad zipped app, two .exe files', () {
      fileSystem.file('app.zip').createSync();
      os.unzipOverride = (File zipFile, Directory targetDirectory) {
        if (zipFile.path != 'app.zip') {
          return;
        }
        final String exePath1 = fileSystem.path.join(targetDirectory.path, 'app1.exe');
        final String exePath2 = fileSystem.path.join(targetDirectory.path, 'app2.exe');
        fileSystem.directory(exePath1).createSync(recursive: true);
        fileSystem.directory(exePath2).createSync(recursive: true);
      };
      final windowsApp = WindowsApp.fromPrebuiltApp(
        fileSystem.file('app.zip'),
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: os,
      ) as PrebuiltWindowsApp?;

      expect(windowsApp, isNull);
      expect(logger.errorText, contains('Archive "app.zip" contains more than one .exe files.'));
    });

    test('Success with zipped app', () {
      fileSystem.file('app.zip').createSync();
      String? exePath;
      os.unzipOverride = (File zipFile, Directory targetDirectory) {
        if (zipFile.path != 'app.zip') {
          return;
        }
        exePath = fileSystem.path.join(targetDirectory.path, 'app.exe');
        fileSystem.directory(exePath).createSync(recursive: true);
      };
      final windowsApp =
          WindowsApp.fromPrebuiltApp(
                fileSystem.file('app.zip'),
                fileSystem: fileSystem,
                logger: logger,
                operatingSystemUtils: os,
              )!
              as PrebuiltWindowsApp;

      expect(logger.errorText, isEmpty);
      expect(windowsApp.name, exePath);
      expect(windowsApp.applicationPackage.path, 'app.zip');
    });

    test('Error on unknown file type', () {
      fileSystem.file('not_existing.app').createSync();
      final windowsApp = WindowsApp.fromPrebuiltApp(
        fileSystem.file('not_existing.app'),
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: os,
      ) as PrebuiltWindowsApp?;

      expect(windowsApp, isNull);
      expect(logger.errorText, contains('Unknown windows application type.'));
    });
  });
}

class FakeOperatingSystemUtils extends Fake implements OperatingSystemUtils {
  FakeOperatingSystemUtils();

  void Function(File, Directory)? unzipOverride;

  @override
  void unzip(File file, Directory targetDirectory) {
    unzipOverride?.call(file, targetDirectory);
  }
}
