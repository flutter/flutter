// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' as io; // flutter_ignore: dart_io_import;

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:process/process.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

final _FakeAnalytics fakeAnalytics = _FakeAnalytics();

class _FakeAnalytics extends Fake implements Analytics {
  @override
  bool get okToSend => false;
}

final Platform windowsPlatform = FakePlatform(
  operatingSystem: 'windows',
  environment: <String, String>{},
);

final Platform linuxPlatform = FakePlatform(environment: <String, String>{});

final Platform macOSPlatform = FakePlatform(
  operatingSystem: 'macos',
  environment: <String, String>{},
);

ProcessManager createProcessManager({
  required ProcessManager delegate,
  required Platform platform,
}) => ErrorHandlingProcessManager(
  delegate: delegate,
  platform: platform,
  analytics: () => fakeAnalytics,
);

void main() {
  setUpAll(() {
    overrideWindowsRetryBackoffs = const <Duration>[];
  });

  test('deleteIfExists does not delete if file does not exist', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File file = fileSystem.file('file');

    expect(ErrorHandlingFileSystem.deleteIfExists(file), false);
  });

  test('deleteIfExists deletes if file exists', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File file = fileSystem.file('file')..createSync();

    expect(ErrorHandlingFileSystem.deleteIfExists(file), true);
  });

  test('create accepts exclusive argument', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    expect(fileSystem.file('file').create(exclusive: true), isNotNull);
  });

  test('deleteIfExists handles separate program deleting file', () {
    late MemoryFileSystem memoryFileSystem;
    var inOpHandle = false;
    memoryFileSystem = MemoryFileSystem.test(
      opHandle: (String path, FileSystemOp op) {
        if (inOpHandle) {
          return;
        }
        if (path == '/file' && op == FileSystemOp.delete) {
          inOpHandle = true;
          try {
            memoryFileSystem.file(path).deleteSync();
          } finally {
            inOpHandle = false;
          }
          throw const FileSystemException('', '', OSError('', 2));
        }
      },
    );
    final fileSystem = ErrorHandlingFileSystem(delegate: memoryFileSystem, platform: linuxPlatform);
    final File file = fileSystem.file('/file')..createSync();

    expect(ErrorHandlingFileSystem.deleteIfExists(file), true);
  });

  test('deleteIfExists throws tool exit if file exists on read-only volume', () {
    final exceptionHandler = FileExceptionHandler();
    final fileSystem = ErrorHandlingFileSystem(
      delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
      platform: linuxPlatform,
    );
    final File file = fileSystem.file('file')..createSync();

    exceptionHandler.addError(
      file,
      FileSystemOp.delete,
      FileSystemException('', file.path, const OSError('', 2)),
    );

    expect(() => ErrorHandlingFileSystem.deleteIfExists(file), throwsToolExit());
  });

  test('deleteIfExists does not tool exit if file exists on read-only '
      'volume and it is run under noExitOnFailure', () {
    final exceptionHandler = FileExceptionHandler();
    final fileSystem = ErrorHandlingFileSystem(
      delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
      platform: linuxPlatform,
    );
    final File file = fileSystem.file('file')..createSync();

    exceptionHandler.addError(
      file,
      FileSystemOp.delete,
      FileSystemException('', file.path, const OSError('', 2)),
    );

    expect(() {
      ErrorHandlingFileSystem.noExitOnFailure(() {
        ErrorHandlingFileSystem.deleteIfExists(file);
      });
    }, throwsFileSystemException());
  });

  test('deleteIfExists throws tool exit if the path is not found on Windows', () {
    final exceptionHandler = FileExceptionHandler();
    final fileSystem = ErrorHandlingFileSystem(
      delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
      platform: windowsPlatform,
    );
    final File file = fileSystem.file(fileSystem.path.join('directory', 'file'))
      ..createSync(recursive: true);

    exceptionHandler.addError(
      file,
      FileSystemOp.delete,
      FileSystemException('', file.path, const OSError('', 2)),
    );

    expect(() => ErrorHandlingFileSystem.deleteIfExists(file), throwsToolExit());
  });

  group('throws ToolExit on Windows', () {
    const kDeviceFull = 112;
    const kFilenameExcedRange = 206;
    const kDirectoryNameInvalid = 267; // Win32 ERROR_DIRECTORY.
    const kUserMappedSectionOpened = 1224;
    const kUserPermissionDenied = 5;
    const kWriteProtect = 19;
    const kPrivilegeNotHeld = 1314;
    const kInsufficientSystemResources = 1450;
    const kPagingFileTooSmall = 1455;
    const kFatalDeviceHardwareError = 483;
    const kDeviceDoesNotExist = 433;
    const kReparseTagInvalid = 4393;

    late FileExceptionHandler exceptionHandler;

    setUp(() {
      exceptionHandler = FileExceptionHandler();
    });

    test('bypasses error handling when noExitOnFailure is used', () {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', kUserPermissionDenied)),
      );
      final Matcher throwsNonToolExit = throwsA(isNot(isA<ToolExit>()));
      expect(
        () => ErrorHandlingFileSystem.noExitOnFailure(() => file.writeAsStringSync('')),
        throwsNonToolExit,
      );

      // nesting does not unconditionally re-enable errors.
      expect(() {
        ErrorHandlingFileSystem.noExitOnFailure(() {
          ErrorHandlingFileSystem.noExitOnFailure(() {});
          file.writeAsStringSync('');
        });
      }, throwsNonToolExit);

      // Check that state does not leak.
      expect(() => file.writeAsStringSync(''), throwsToolExit());
    });

    test('when access is denied', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', kUserPermissionDenied)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.open,
        FileSystemException('', file.path, const OSError('', kUserPermissionDenied)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', kUserPermissionDenied)),
      );

      const expectedMessage = 'The flutter tool cannot access the file';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedMessage));
      expect(() => file.openSync(), throwsToolExit(message: expectedMessage));
      expect(() => file.createSync(), throwsToolExit(message: expectedMessage));
    });

    test('when write protected or privilege not held', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', kWriteProtect)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', kPrivilegeNotHeld)),
      );

      const expectedMessage = 'The flutter tool cannot access the file';
      expect(() async => file.writeAsString(''), throwsToolExit(message: expectedMessage));
      expect(() => file.createSync(), throwsToolExit(message: expectedMessage));
    });

    test('when writing to a full device', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', kDeviceFull)),
      );

      const expectedMessage = 'The target device is full';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedMessage));
    });

    test('when the file is being used by another program', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', kUserMappedSectionOpened)),
      );

      const expectedMessage = 'The file is being used by another program';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedMessage));
    });

    test('when the device driver has a fatal error', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', kFatalDeviceHardwareError)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.open,
        FileSystemException('', file.path, const OSError('', kFatalDeviceHardwareError)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', kFatalDeviceHardwareError)),
      );

      const expectedMessage =
          'There is a problem with the device driver '
          'that this file or directory is stored on';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedMessage));
      expect(() => file.openSync(), throwsToolExit(message: expectedMessage));
      expect(() => file.createSync(), throwsToolExit(message: expectedMessage));
    });

    test('when the device does not exist', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', kDeviceDoesNotExist)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.open,
        FileSystemException('', file.path, const OSError('', kDeviceDoesNotExist)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', kDeviceDoesNotExist)),
      );

      const expectedMessage = 'The device was not found.';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedMessage));
      expect(() => file.openSync(), throwsToolExit(message: expectedMessage));
      expect(() => file.createSync(), throwsToolExit(message: expectedMessage));
    });

    test('when directory name is invalid', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final Directory directory = fileSystem.directory('directory');
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        directory,
        FileSystemOp.exists,
        FileSystemException('', directory.path, const OSError('', kDirectoryNameInvalid)),
      );
      exceptionHandler.addError(
        directory,
        FileSystemOp.create,
        FileSystemException('', directory.path, const OSError('', kDirectoryNameInvalid)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        FileSystemException('', file.path, const OSError('', kDirectoryNameInvalid)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', kDirectoryNameInvalid)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.open,
        FileSystemException('', file.path, const OSError('', kDirectoryNameInvalid)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', kDirectoryNameInvalid)),
      );

      expect(directory.existsSync(), isFalse);
      // ignore: avoid_slow_async_io
      expect(await directory.exists(), isFalse);

      expect(
        () => directory.createSync(),
        throwsToolExit(
          message:
              'Flutter failed to create a directory at "directory". The directory name is invalid.',
        ),
      );
      await expectLater(
        () => directory.create(),
        throwsToolExit(
          message:
              'Flutter failed to create a directory at "directory". The directory name is invalid.',
        ),
      );

      final listingDirectory = ErrorHandlingDirectory(
        platform: windowsPlatform,
        fileSystem: fileSystem,
        delegate: _ThrowsOnListDirectory('directory', kDirectoryNameInvalid),
      );
      expect(
        () => listingDirectory.listSync(),
        throwsToolExit(
          message:
              'Flutter failed to list directory at "directory". The directory name is invalid.',
        ),
      );
      await expectLater(
        () => listingDirectory.list().toList(),
        throwsToolExit(
          message:
              'Flutter failed to list directory at "directory". The directory name is invalid.',
        ),
      );

      expect(
        () => file.readAsStringSync(),
        throwsToolExit(
          message: 'Flutter failed to read a file at "file". The directory name is invalid.',
        ),
      );
      await expectLater(
        () => file.readAsString(),
        throwsToolExit(
          message: 'Flutter failed to read file at "file". The directory name is invalid.',
        ),
      );
      expect(
        () => file.writeAsStringSync(''),
        throwsToolExit(
          message: 'Flutter failed to write to a file at "file". The directory name is invalid.',
        ),
      );
      await expectLater(
        () => file.writeAsString(''),
        throwsToolExit(
          message: 'Flutter failed to write to a file at "file". The directory name is invalid.',
        ),
      );
      expect(
        () => file.openSync(),
        throwsToolExit(
          message: 'Flutter failed to open a file at "file". The directory name is invalid.',
        ),
      );
      expect(
        () => file.createSync(),
        throwsToolExit(
          message: 'Flutter failed to create file at "file". The directory name is invalid.',
        ),
      );
    });

    test('when creating a temporary dir on a full device', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final Directory directory = fileSystem.directory('directory')..createSync();

      exceptionHandler.addTempError(
        FileSystemOp.create,
        FileSystemException('', directory.path, const OSError('', kDeviceFull)),
      );

      const expectedMessage = 'The target device is full';
      expect(() async => directory.createTemp('prefix'), throwsToolExit(message: expectedMessage));
      expect(() => directory.createTempSync('prefix'), throwsToolExit(message: expectedMessage));
    });

    test('when creating a directory with permission issues', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final Directory directory = fileSystem.directory('directory');

      exceptionHandler.addError(
        directory,
        FileSystemOp.create,
        FileSystemException('', directory.path, const OSError('', kUserPermissionDenied)),
      );

      const expectedMessage = 'Flutter failed to create a directory at';
      expect(() => directory.createSync(recursive: true), throwsToolExit(message: expectedMessage));
    });

    test('when checking for directory existence with permission issues', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );

      final Directory directory = fileSystem.directory('directory')..createSync();

      exceptionHandler.addError(
        directory,
        FileSystemOp.exists,
        FileSystemException('', directory.path, const OSError('', kDeviceFull)),
      );

      const expectedMessage = 'Flutter failed to check for directory existence at';
      expect(() => directory.existsSync(), throwsToolExit(message: expectedMessage));
    });

    test('When reading from a file without permission', () {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        FileSystemException('', file.path, const OSError('', kUserPermissionDenied)),
      );

      const expectedMessage = 'Flutter failed to read a file at';
      expect(() => file.readAsStringSync(), throwsToolExit(message: expectedMessage));
    });

    test('When reading from a file or directory without permission', () {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: ThrowsOnCurrentDirectoryFileSystem(kUserPermissionDenied),
        platform: windowsPlatform,
      );

      expect(
        () => fileSystem.currentDirectory,
        throwsToolExit(message: 'The flutter tool cannot access the file or directory'),
      );
    });

    test('when the filename or extension is too long', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', kFilenameExcedRange)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.open,
        FileSystemException('', file.path, const OSError('', kFilenameExcedRange)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', kFilenameExcedRange)),
      );

      const expectedMessage = 'The filename or extension is too long.';
      await expectLater(
        () => file.writeAsBytes(<int>[0]),
        throwsToolExit(message: expectedMessage),
      );
      await expectLater(() => file.writeAsString(''), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedMessage));
      expect(() => file.openSync(), throwsToolExit(message: expectedMessage));
      expect(() => file.createSync(), throwsToolExit(message: expectedMessage));
    });

    for (final (name, errorCode) in const <(String, int)>[
      ('insufficient system resources', kInsufficientSystemResources),
      ('paging file too small', kPagingFileTooSmall),
    ]) {
      test('when $name ($errorCode)', () async {
        final fileSystem = ErrorHandlingFileSystem(
          delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
          platform: windowsPlatform,
        );
        final File file = fileSystem.file('file');

        exceptionHandler.addError(
          file,
          FileSystemOp.write,
          FileSystemException('', file.path, OSError('', errorCode)),
        );
        exceptionHandler.addError(
          file,
          FileSystemOp.open,
          FileSystemException('', file.path, OSError('', errorCode)),
        );
        exceptionHandler.addError(
          file,
          FileSystemOp.create,
          FileSystemException('', file.path, OSError('', errorCode)),
        );

        const expectedMessage =
            'Your system is running low on available memory or paging file space.';
        await expectLater(
          () => file.writeAsBytes(<int>[0]),
          throwsToolExit(message: expectedMessage),
        );
        await expectLater(() => file.writeAsString(''), throwsToolExit(message: expectedMessage));
        expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: expectedMessage));
        expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedMessage));
        expect(() => file.openSync(), throwsToolExit(message: expectedMessage));
        expect(() => file.createSync(), throwsToolExit(message: expectedMessage));
      });
    }

    test('when a file or directory contains an invalid reparse point', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
      final Directory directory = fileSystem.directory('dir');
      final File file = fileSystem.file('file');

      exceptionHandler
        ..addError(
          directory,
          FileSystemOp.create,
          FileSystemException(
            'Creation failed',
            directory.path,
            const OSError(
              'The tag present in the reparse point buffer is invalid.',
              kReparseTagInvalid,
            ),
          ),
        )
        ..addError(
          file,
          FileSystemOp.write,
          FileSystemException(
            'Cannot open file',
            file.path,
            const OSError(
              'The tag present in the reparse point buffer is invalid.',
              kReparseTagInvalid,
            ),
          ),
        );

      const expectedDirectoryMessage =
          'Flutter failed to create a directory at "dir". '
          'The file or directory contains an invalid reparse point.';
      expect(
        () => directory.createSync(recursive: true),
        throwsToolExit(message: expectedDirectoryMessage),
      );
      await expectLater(
        () => directory.create(recursive: true),
        throwsToolExit(message: expectedDirectoryMessage),
      );
      expect(
        () => file.writeAsStringSync(''),
        throwsToolExit(message: 'The file or directory contains an invalid reparse point.'),
      );
      expect(
        () => ErrorHandlingFileSystem.noExitOnFailure(() => directory.createSync(recursive: true)),
        throwsFileSystemException(),
      );
    });
  });

  group('throws ToolExit on Linux', () {
    const eperm = 1;
    const enospc = 28;
    const eacces = 13;
    const exdev = 18;
    const erofs = 30;
    const macOSEnotsup = 45;
    const linuxEopnotsupp = 95;

    late FileExceptionHandler exceptionHandler;

    setUp(() {
      exceptionHandler = FileExceptionHandler();
    });

    test('when on a read-only file system (erofs)', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
      final Directory directory = fileSystem.directory('dir')..createSync();
      final File file = directory.childFile('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', erofs)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', erofs)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.delete,
        FileSystemException('', file.path, const OSError('', erofs)),
      );

      const writeMessage =
          'Flutter failed to write to a file at "dir/file".\n'
          'The file system is read-only. Please ensure that the SDK and/or project '
          'is installed in a location with write permissions.';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: writeMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: writeMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: writeMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: writeMessage));

      const createMessage =
          'Flutter failed to create file at "dir/file".\n'
          'The file system is read-only. Please ensure that the SDK and/or project '
          'is installed in a location with write permissions.';
      expect(() => file.createSync(), throwsToolExit(message: createMessage));
      expect(() async => file.createSync(recursive: true), throwsToolExit(message: createMessage));

      final Directory parent = fileSystem.directory('parent')..createSync();
      final Directory childDir = parent.childDirectory('childDir');

      exceptionHandler.addError(
        childDir,
        FileSystemOp.create,
        FileSystemException('', childDir.path, const OSError('', erofs)),
      );
      exceptionHandler.addError(
        childDir,
        FileSystemOp.delete,
        FileSystemException('', childDir.path, const OSError('', erofs)),
      );

      const dirCreateMessage =
          'Flutter failed to create a directory at "parent/childDir".\n'
          'The file system is read-only. Please ensure that the SDK and/or project '
          'is installed in a location with write permissions.';
      expect(() async => childDir.create(), throwsToolExit(message: dirCreateMessage));
      expect(() => childDir.createSync(), throwsToolExit(message: dirCreateMessage));
      expect(
        () async => childDir.createSync(recursive: true),
        throwsToolExit(message: dirCreateMessage),
      );
    });

    test('when access is denied', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
      final Directory directory = fileSystem.directory('dir')..createSync();
      final File file = directory.childFile('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', eacces)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', eacces)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        FileSystemException('', file.path, const OSError('', eacces)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.delete,
        FileSystemException('', file.path, const OSError('', eacces)),
      );
      const writeMessage =
          'Flutter failed to write to a file at "dir/file".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /dir/file';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: writeMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: writeMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: writeMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: writeMessage));

      const createMessage =
          'Flutter failed to create file at "dir/file".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /dir';
      expect(() => file.createSync(), throwsToolExit(message: createMessage));
      // Recursive does not contain the "sudo chown" suggestion.
      expect(
        () async => file.createSync(recursive: true),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            isNot(contains('sudo chown')),
          ),
        ),
      );

      const readMessage =
          'Flutter failed to read a file at "dir/file".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /dir/file';
      expect(() => file.readAsStringSync(), throwsToolExit(message: readMessage));
    });

    test('when access is denied for directories', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
      final Directory parent = fileSystem.directory('parent')..createSync();
      final Directory directory = parent.childDirectory('childDir');

      exceptionHandler.addError(
        directory,
        FileSystemOp.create,
        FileSystemException('', directory.path, const OSError('', eperm)),
      );
      exceptionHandler.addError(
        directory,
        FileSystemOp.delete,
        FileSystemException('', directory.path, const OSError('', eperm)),
      );

      const createMessage =
          'Flutter failed to create a directory at "parent/childDir".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /parent';
      expect(() async => directory.create(), throwsToolExit(message: createMessage));
      expect(() => directory.createSync(), throwsToolExit(message: createMessage));

      // Recursive does not contain the "sudo chown" suggestion.
      expect(
        () async => directory.createSync(recursive: true),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            isNot(contains('sudo chown')),
          ),
        ),
      );

      const deleteMessage =
          'Flutter failed to delete a directory at "parent/childDir".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /parent';
      expect(() => directory.deleteSync(), throwsToolExit(message: deleteMessage));
      expect(() async => directory.delete(), throwsToolExit(message: deleteMessage));

      // Recursive does not contain the "sudo chown" suggestion.
      expect(
        () async => directory.deleteSync(recursive: true),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            isNot(contains('sudo chown')),
          ),
        ),
      );
    });

    test('when writing to a full device', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', enospc)),
      );

      const expectedMessage = 'The target device is full';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedMessage));
    });

    test('when creating a temporary dir on a full device', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );

      final Directory directory = fileSystem.directory('directory')..createSync();

      exceptionHandler.addTempError(
        FileSystemOp.create,
        FileSystemException('', directory.path, const OSError('', enospc)),
      );

      const expectedMessage = 'The target device is full';
      expect(() async => directory.createTemp('prefix'), throwsToolExit(message: expectedMessage));
      expect(() => directory.createTempSync('prefix'), throwsToolExit(message: expectedMessage));
    });

    test('when checking for directory existence with permission issues', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );

      final Directory directory = fileSystem.directory('directory')..createSync();

      exceptionHandler.addError(
        directory,
        FileSystemOp.exists,
        FileSystemException('', directory.path, const OSError('', eacces)),
      );

      const expectedMessage = 'Flutter failed to check for directory existence at';
      expect(() => directory.existsSync(), throwsToolExit(message: expectedMessage));
    });

    test('When the current working directory disappears', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: ThrowsOnCurrentDirectoryFileSystem(kSystemCodeCannotFindFile),
        platform: linuxPlatform,
      );

      expect(
        () => fileSystem.currentDirectory,
        throwsToolExit(message: 'Unable to read current working directory'),
      );
    });

    test('throws ToolExit on os error $kSystemCodeCannotFindFile', () {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        FileSystemException('', file.path, const OSError('', kSystemCodeCannotFindFile)),
      );

      expect(
        () => fileSystem.file('foo').readAsStringSync(),
        throwsToolExit(message: 'The file or directory could not be found'),
      );
    });

    test('when a cross-device link error occurs (exdev)', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
      final Directory directory = fileSystem.directory('dir')..createSync();
      final File file = directory.childFile('file')..createSync();

      exceptionHandler
        ..addError(
          file,
          FileSystemOp.delete,
          FileSystemException(
            'Cannot delete file',
            file.path,
            const OSError('Cross-device link', exdev),
          ),
        )
        ..addError(
          file,
          FileSystemOp.write,
          FileSystemException(
            'Cannot write file',
            file.path,
            const OSError('Cross-device link', exdev),
          ),
        );

      const expectedCrossDeviceMessage =
          'A file system operation failed across different volumes or mount points.';
      await expectLater(() => file.delete(), throwsToolExit(message: expectedCrossDeviceMessage));
      expect(() => file.deleteSync(), throwsToolExit(message: expectedCrossDeviceMessage));
      expect(
        () => ErrorHandlingFileSystem.deleteIfExists(file, recursive: true),
        throwsToolExit(message: expectedCrossDeviceMessage),
      );
      await expectLater(
        () => file.writeAsString(''),
        throwsToolExit(message: expectedCrossDeviceMessage),
      );
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedCrossDeviceMessage));
      expect(
        () => ErrorHandlingFileSystem.noExitOnFailure(() => file.deleteSync()),
        throwsFileSystemException(),
      );
    });

    test('when an operation is not supported by the file system (eopnotsupp)', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
      final Directory directory = fileSystem.directory('dir')..createSync();
      final Link link = directory.childLink('plugin');
      final Link otherLink = directory.childLink('other');

      exceptionHandler
        ..addError(
          link,
          FileSystemOp.create,
          FileSystemException(
            'Cannot create link',
            link.path,
            const OSError('Operation not supported', linuxEopnotsupp),
          ),
        )
        ..addError(
          otherLink,
          FileSystemOp.create,
          FileSystemException(
            'Cannot create link',
            otherLink.path,
            const OSError('Level 2 not synchronized', macOSEnotsup),
          ),
        );

      const expectedMessage =
          'Flutter failed to create a link at "dir/plugin" to "/target".\n'
          'The operation is not supported by the file system.';
      expect(() => link.createSync('/target'), throwsToolExit(message: expectedMessage));
      await expectLater(() => link.create('/target'), throwsToolExit(message: expectedMessage));
      expect(
        () => ErrorHandlingFileSystem.noExitOnFailure(() => link.createSync('/target')),
        throwsFileSystemException(),
      );
      // macOS ENOTSUP (45) is EL2NSYNC on Linux and must not be caught as ToolExit.
      expect(() => otherLink.createSync('/target'), throwsFileSystemException());
    });
  });

  group('throws ToolExit on macOS', () {
    const eperm = 1;
    const enospc = 28;
    const eacces = 13;
    const exdev = 18;
    const erofs = 30;
    const macOSEnotsup = 45;
    const linuxEopnotsupp = 95;
    late FileExceptionHandler exceptionHandler;

    setUp(() {
      exceptionHandler = FileExceptionHandler();
    });

    test('when on a read-only file system (erofs)', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: macOSPlatform,
      );
      final Directory directory = fileSystem.directory('dir')..createSync();
      final File file = directory.childFile('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', erofs)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', erofs)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.delete,
        FileSystemException('', file.path, const OSError('', erofs)),
      );

      const writeMessage =
          'Flutter failed to write to a file at "dir/file".\n'
          'The file system is read-only. Please ensure that the SDK and/or project '
          'is installed in a location with write permissions.';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: writeMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: writeMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: writeMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: writeMessage));

      const createMessage =
          'Flutter failed to create file at "dir/file".\n'
          'The file system is read-only. Please ensure that the SDK and/or project '
          'is installed in a location with write permissions.';
      expect(() => file.createSync(), throwsToolExit(message: createMessage));
      expect(() async => file.createSync(recursive: true), throwsToolExit(message: createMessage));

      final Directory parent = fileSystem.directory('parent')..createSync();
      final Directory childDir = parent.childDirectory('childDir');

      exceptionHandler.addError(
        childDir,
        FileSystemOp.create,
        FileSystemException('', childDir.path, const OSError('', erofs)),
      );
      exceptionHandler.addError(
        childDir,
        FileSystemOp.delete,
        FileSystemException('', childDir.path, const OSError('', erofs)),
      );

      const dirCreateMessage =
          'Flutter failed to create a directory at "parent/childDir".\n'
          'The file system is read-only. Please ensure that the SDK and/or project '
          'is installed in a location with write permissions.';
      expect(() async => childDir.create(), throwsToolExit(message: dirCreateMessage));
      expect(() => childDir.createSync(), throwsToolExit(message: dirCreateMessage));
      expect(
        () async => childDir.createSync(recursive: true),
        throwsToolExit(message: dirCreateMessage),
      );
    });

    test('when access is denied', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: macOSPlatform,
      );
      final Directory directory = fileSystem.directory('dir')..createSync();
      final File file = directory.childFile('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.create,
        FileSystemException('', file.path, const OSError('', eacces)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', eacces)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        FileSystemException('', file.path, const OSError('', eacces)),
      );
      exceptionHandler.addError(
        file,
        FileSystemOp.delete,
        FileSystemException('', file.path, const OSError('', eacces)),
      );
      const writeMessage =
          'Flutter failed to write to a file at "dir/file".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /dir/file';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: writeMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: writeMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: writeMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: writeMessage));

      const createMessage =
          'Flutter failed to create file at "dir/file".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /dir';
      expect(() => file.createSync(), throwsToolExit(message: createMessage));

      // Recursive does not contain the "sudo chown" suggestion.
      expect(
        () async => file.createSync(recursive: true),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            isNot(contains('sudo chown')),
          ),
        ),
      );

      const readMessage =
          'Flutter failed to read a file at "dir/file".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /dir/file';
      expect(() => file.readAsStringSync(), throwsToolExit(message: readMessage));
    });

    test('when access is denied for directories', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: macOSPlatform,
      );
      final Directory parent = fileSystem.directory('parent')..createSync();
      final Directory directory = parent.childDirectory('childDir');

      exceptionHandler.addError(
        directory,
        FileSystemOp.create,
        FileSystemException('', directory.path, const OSError('', eperm)),
      );
      exceptionHandler.addError(
        directory,
        FileSystemOp.delete,
        FileSystemException('', directory.path, const OSError('', eperm)),
      );

      const createMessage =
          'Flutter failed to create a directory at "parent/childDir".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /parent';
      expect(() async => directory.create(), throwsToolExit(message: createMessage));
      expect(() => directory.createSync(), throwsToolExit(message: createMessage));

      // Recursive does not contain the "sudo chown" suggestion.
      expect(
        () async => directory.createSync(recursive: true),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            isNot(contains('sudo chown')),
          ),
        ),
      );

      const deleteMessage =
          'Flutter failed to delete a directory at "parent/childDir".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /parent';
      expect(() => directory.deleteSync(), throwsToolExit(message: deleteMessage));
      expect(() async => directory.delete(), throwsToolExit(message: deleteMessage));

      // Recursive does not contain the "sudo chown" suggestion.
      expect(
        () async => directory.deleteSync(recursive: true),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            isNot(contains('sudo chown')),
          ),
        ),
      );
    });

    test('when writing to a full device', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: macOSPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.write,
        FileSystemException('', file.path, const OSError('', enospc)),
      );

      const expectedMessage = 'The target device is full';
      expect(() async => file.writeAsBytes(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() async => file.writeAsString(''), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsBytesSync(<int>[0]), throwsToolExit(message: expectedMessage));
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedMessage));
    });

    test('when creating a temporary dir on a full device', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: macOSPlatform,
      );

      final Directory directory = fileSystem.directory('directory')..createSync();

      exceptionHandler.addTempError(
        FileSystemOp.create,
        FileSystemException('', directory.path, const OSError('', enospc)),
      );

      const expectedMessage = 'The target device is full';
      expect(() async => directory.createTemp('prefix'), throwsToolExit(message: expectedMessage));
      expect(() => directory.createTempSync('prefix'), throwsToolExit(message: expectedMessage));
    });

    test('when checking for directory existence with permission issues', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: macOSPlatform,
      );

      final Directory directory = fileSystem.directory('directory');

      exceptionHandler.addError(
        directory,
        FileSystemOp.exists,
        FileSystemException('', directory.path, const OSError('', eacces)),
      );

      const expectedMessage = 'Flutter failed to check for directory existence at';
      expect(() => directory.existsSync(), throwsToolExit(message: expectedMessage));
    });

    test('When reading from a file without permission', () {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: macOSPlatform,
      );
      final File file = fileSystem.file('file');

      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        FileSystemException('', file.path, const OSError('', eacces)),
      );

      const expectedMessage = 'Flutter failed to read a file at';
      expect(() => file.readAsStringSync(), throwsToolExit(message: expectedMessage));
    });

    test('When reading from current directory without permission', () {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: ThrowsOnCurrentDirectoryFileSystem(eacces),
        platform: linuxPlatform,
      );

      expect(
        () => fileSystem.currentDirectory,
        throwsToolExit(message: 'The flutter tool cannot access the file or directory'),
      );
    });

    test('when a cross-device link error occurs (exdev)', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: macOSPlatform,
      );
      final Directory directory = fileSystem.directory('dir')..createSync();
      final File file = directory.childFile('file')..createSync();

      exceptionHandler
        ..addError(
          file,
          FileSystemOp.delete,
          FileSystemException(
            'Cannot delete file',
            file.path,
            const OSError('Cross-device link', exdev),
          ),
        )
        ..addError(
          file,
          FileSystemOp.write,
          FileSystemException(
            'Cannot write file',
            file.path,
            const OSError('Cross-device link', exdev),
          ),
        );

      const expectedDeleteMessage =
          'Flutter failed to delete file at "dir/file".\n'
          'A file system operation failed across different volumes or mount points.';
      await expectLater(() => file.delete(), throwsToolExit(message: expectedDeleteMessage));
      expect(() => file.deleteSync(), throwsToolExit(message: expectedDeleteMessage));
      expect(
        () => ErrorHandlingFileSystem.deleteIfExists(file, recursive: true),
        throwsToolExit(message: expectedDeleteMessage),
      );

      const expectedWriteMessage =
          'Flutter failed to write to a file at "dir/file".\n'
          'A file system operation failed across different volumes or mount points.';
      await expectLater(
        () => file.writeAsString(''),
        throwsToolExit(message: expectedWriteMessage),
      );
      expect(() => file.writeAsStringSync(''), throwsToolExit(message: expectedWriteMessage));
    });

    test('when an operation is not supported by the file system (enotsup)', () async {
      final fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: macOSPlatform,
      );
      final Directory directory = fileSystem.directory('dir')..createSync();
      final Link link = directory.childLink('plugin');
      final Link otherLink = directory.childLink('other');

      exceptionHandler
        ..addError(
          link,
          FileSystemOp.create,
          FileSystemException(
            'Cannot create link',
            link.path,
            const OSError('Operation not supported', macOSEnotsup),
          ),
        )
        ..addError(
          otherLink,
          FileSystemOp.create,
          FileSystemException(
            'Cannot create link',
            otherLink.path,
            const OSError('Reserved', linuxEopnotsupp),
          ),
        );

      const expectedMessage =
          'Flutter failed to create a link at "dir/plugin" to "/target".\n'
          'The operation is not supported by the file system.';
      expect(() => link.createSync('/target'), throwsToolExit(message: expectedMessage));
      await expectLater(() => link.create('/target'), throwsToolExit(message: expectedMessage));
      expect(
        () => ErrorHandlingFileSystem.noExitOnFailure(() => link.createSync('/target')),
        throwsFileSystemException(),
      );
      // Linux EOPNOTSUPP (95) is EMULTIHOP on macOS and must not be caught as ToolExit.
      expect(() => otherLink.createSync('/target'), throwsFileSystemException());
    });
  });

  test('Caches path context correctly', () {
    final fileSystem = FakeFileSystem();
    final FileSystem fs = ErrorHandlingFileSystem(
      delegate: fileSystem,
      platform: const LocalPlatform(),
    );

    expect(identical(fs.path, fs.path), true);
  });

  test('Clears cache when CWD changes', () {
    final fileSystem = FakeFileSystem();
    final FileSystem fs = ErrorHandlingFileSystem(
      delegate: fileSystem,
      platform: const LocalPlatform(),
    );

    final Object firstPath = fs.path;
    expect(firstPath, isNotNull);

    fs.currentDirectory = null;
    expect(identical(firstPath, fs.path), false);
  });

  group('toString() gives toString() of delegate', () {
    test('ErrorHandlingFileSystem', () {
      final delegate = MemoryFileSystem.test();
      final FileSystem fs = ErrorHandlingFileSystem(
        delegate: delegate,
        platform: const LocalPlatform(),
      );

      expect(delegate.toString(), isNotNull);
      expect(fs.toString(), delegate.toString());
    });

    test('ErrorHandlingFile', () {
      final delegate = MemoryFileSystem.test();
      final FileSystem fs = ErrorHandlingFileSystem(
        delegate: delegate,
        platform: const LocalPlatform(),
      );
      final File file = delegate.file('file');

      expect(file.toString(), isNotNull);
      expect(fs.file('file').toString(), file.toString());
    });

    test('ErrorHandlingDirectory', () {
      final delegate = MemoryFileSystem.test();
      final FileSystem fs = ErrorHandlingFileSystem(
        delegate: delegate,
        platform: const LocalPlatform(),
      );
      final Directory directory = delegate.directory('directory')..createSync();
      expect(fs.directory('directory').toString(), directory.toString());
      delegate.currentDirectory = directory;

      expect(fs.currentDirectory.toString(), delegate.currentDirectory.toString());
      expect(fs.currentDirectory, isA<ErrorHandlingDirectory>());
    });
  });

  test(
    "ErrorHandlingFileSystem.systemTempDirectory wraps delegate filesystem's systemTempDirectory",
    () {
      final exceptionHandler = FileExceptionHandler();

      final delegate = MemoryFileSystem.test(
        style: FileSystemStyle.windows,
        opHandle: exceptionHandler.opHandle,
      );

      final FileSystem fs = ErrorHandlingFileSystem(
        delegate: delegate,
        platform: FakePlatform(operatingSystem: 'windows'),
      );

      expect(fs.systemTempDirectory, isA<ErrorHandlingDirectory>());
      expect(fs.systemTempDirectory.path, delegate.systemTempDirectory.path);

      final File tempFile = delegate.systemTempDirectory.childFile('hello')
        ..createSync(recursive: true);

      exceptionHandler.addError(
        tempFile,
        FileSystemOp.write,
        FileSystemException('Oh no!', tempFile.path, const OSError('Access denied ):', 5)),
      );

      expect(
        () => fs.file(tempFile.path).writeAsStringSync('world'),
        throwsToolExit(
          message: r'''
Flutter failed to write to a file at "C:\.tmp_rand0\hello". The flutter tool cannot access the file or directory.
Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.''',
        ),
      );
    },
  );

  test("ErrorHandlingFileSystem.systemTempDirectory handles any exception thrown by the delegate's systemTempDirectory implementation", () {
    final exceptionHandler = FileExceptionHandler();
    exceptionHandler.addTempError(
      FileSystemOp.create,
      const FileSystemException(
        'Creation of temporary directory failed',
        'some/temp/path',
        OSError('No space left on device', 28),
      ),
    );

    final delegate = MemoryFileSystem.test(opHandle: exceptionHandler.opHandle);

    final FileSystem fs = ErrorHandlingFileSystem(delegate: delegate, platform: FakePlatform());

    expect(() => fs.systemTempDirectory, throwsToolExit(message: 'Free up space and try again.'));
  });

  group('ProcessManager on windows throws tool exit', () {
    const kDeviceFull = 112;
    const kFilenameExcedRange = 206;
    const kDirectoryNameInvalid = 267; // Win32 ERROR_DIRECTORY.
    const kUserMappedSectionOpened = 1224;
    const kUserPermissionDenied = 5;
    const kApplicationControlPolicyBlocked = 4551;
    const kAccessDisabledByPolicy = 1260;
    const kInsufficientSystemResources = 1450;
    const kPagingFileTooSmall = 1455;
    const kSystemIntegrityPolicyViolation = 454;

    test('when PackageProcess throws an exception containing non-executable bits', () {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessPackageExecutableNotFoundException(
            '',
            candidates: <String>['not-empty'],
          ),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessPackageExecutableNotFoundException(
            '',
            candidates: <String>['not-empty'],
          ),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: windowsPlatform,
      );

      const expectedMessage =
          'The Flutter tool could not locate an executable with suitable permissions';

      expect(
        () async => processManager.start(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () async => processManager.runSync(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when PackageProcess throws an exception without containing non-executable bits', () {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessPackageExecutableNotFoundException(''),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessPackageExecutableNotFoundException(''),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: windowsPlatform,
      );

      // If there were no located executables treat this as a programming error and rethrow the original
      // exception.
      expect(() async => processManager.start(<String>['foo']), throwsProcessException());
      expect(() async => processManager.runSync(<String>['foo']), throwsProcessException());
    });

    test('when the device is full', () {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', kDeviceFull),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', kDeviceFull),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', kDeviceFull),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: windowsPlatform,
      );

      const expectedMessage = 'The target device is full';

      expect(
        () async => processManager.start(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () async => processManager.run(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () => processManager.runSync(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when the file is being used by another program', () {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', kUserMappedSectionOpened),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', kUserMappedSectionOpened),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', kUserMappedSectionOpened),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: windowsPlatform,
      );

      const expectedMessage = 'The file is being used by another program';
      expect(
        () async => processManager.start(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () async => processManager.run(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () => processManager.runSync(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when permissions are denied', () {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', kUserPermissionDenied),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', kUserPermissionDenied),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', kUserPermissionDenied),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: windowsPlatform,
      );

      const expectedMessage =
          'Flutter failed to run "foo". The flutter tool cannot access the file or directory.\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.';
      expect(
        () async => processManager.start(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () async => processManager.run(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () => processManager.runSync(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when cannot run executable', () {
      final throwingFakeProcessManager = ThrowingFakeProcessManager(
        const ProcessException('', <String>[], '', kUserPermissionDenied),
      );

      final ProcessManager processManager = createProcessManager(
        delegate: throwingFakeProcessManager,
        platform: windowsPlatform,
      );

      const expectedMessage =
          r'Flutter failed to run "C:\path\to\dart". The flutter tool cannot access the file or directory.';
      expect(
        () async => processManager.canRun(r'C:\path\to\dart'),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when the filename or extension is too long', () async {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException(
            'foo',
            <String>['--bar'],
            'The filename or extension is too long',
            kFilenameExcedRange,
          ),
        ),
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException(
            'foo',
            <String>['--bar'],
            'The filename or extension is too long',
            kFilenameExcedRange,
          ),
        ),
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException(
            'foo',
            <String>['--bar'],
            'The filename or extension is too long',
            kFilenameExcedRange,
          ),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: windowsPlatform,
      );

      const expectedMessage =
          'Flutter failed to run "foo --bar". The filename or extension is too long.\n'
          'ProcessException: The filename or extension is too long\n'
          '  Command: foo --bar\n'
          'Please consider moving the Flutter SDK and/or project to a shorter path, '
          'or enabling long paths on Windows.';
      await expectLater(
        () => processManager.start(<String>['foo', '--bar']),
        throwsToolExit(message: expectedMessage),
      );
      await expectLater(
        () => processManager.run(<String>['foo', '--bar']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () => processManager.runSync(<String>['foo', '--bar']),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when directory name is invalid', () async {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException(
            'foo',
            <String>['--bar'],
            'The directory name is invalid.',
            kDirectoryNameInvalid,
          ),
        ),
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException(
            'foo',
            <String>['--bar'],
            'The directory name is invalid.',
            kDirectoryNameInvalid,
          ),
        ),
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException(
            'foo',
            <String>['--bar'],
            'The directory name is invalid.',
            kDirectoryNameInvalid,
          ),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: windowsPlatform,
      );

      const expectedMessage =
          'Flutter failed to run "foo --bar". The directory name is invalid.\n'
          'ProcessException: The directory name is invalid.\n'
          '  Command: foo --bar\n'
          'Please ensure that the directory path is valid and refers to a directory.';
      await expectLater(
        () => processManager.start(<String>['foo', '--bar']),
        throwsToolExit(message: expectedMessage),
      );
      await expectLater(
        () => processManager.run(<String>['foo', '--bar']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () => processManager.runSync(<String>['foo', '--bar']),
        throwsToolExit(message: expectedMessage),
      );
    });

    for (final (name, errorCode) in const <(String, int)>[
      ('Windows Application Control policy', kApplicationControlPolicyBlocked),
      ('Windows group policy', kAccessDisabledByPolicy),
      ('Windows system integrity policy violation', kSystemIntegrityPolicyViolation),
    ]) {
      test('when blocked by $name', () {
        final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
          FakeCommand(
            command: const <String>['foo'],
            exception: ProcessException('foo', const <String>[], 'Blocked', errorCode),
          ),
          FakeCommand(
            command: const <String>['foo'],
            exception: ProcessException('foo', const <String>[], 'Blocked', errorCode),
          ),
          FakeCommand(
            command: const <String>['foo'],
            exception: ProcessException('foo', const <String>[], 'Blocked', errorCode),
          ),
        ]);

        final ProcessManager processManager = createProcessManager(
          delegate: fakeProcessManager,
          platform: windowsPlatform,
        );

        const expectedMessage =
            'An Application Control policy or security policy has blocked execution.';
        expect(
          () async => processManager.start(<String>['foo']),
          throwsToolExit(message: expectedMessage),
        );
        expect(
          () async => processManager.run(<String>['foo']),
          throwsToolExit(message: expectedMessage),
        );
        expect(
          () => processManager.runSync(<String>['foo']),
          throwsToolExit(message: expectedMessage),
        );
      });
    }

    for (final (name, errorCode) in const <(String, int)>[
      ('insufficient system resources', kInsufficientSystemResources),
      ('paging file too small', kPagingFileTooSmall),
    ]) {
      test('when $name ($errorCode)', () async {
        final fakeProcessManager = FakeProcessManager.list(
          List<FakeCommand>.filled(
            3,
            FakeCommand(
              command: const <String>['foo'],
              exception: ProcessException('foo', const <String>[], 'Low memory', errorCode),
            ),
            growable: true,
          ),
        );

        final ProcessManager processManager = createProcessManager(
          delegate: fakeProcessManager,
          platform: windowsPlatform,
        );

        const expectedMessage =
            'Your system is running low on available memory or paging file space.';
        await expectLater(
          () => processManager.start(<String>['foo']),
          throwsToolExit(message: expectedMessage),
        );
        await expectLater(
          () => processManager.run(<String>['foo']),
          throwsToolExit(message: expectedMessage),
        );
        expect(
          () => processManager.runSync(<String>['foo']),
          throwsToolExit(message: expectedMessage),
        );
      });
    }
  });

  group('ProcessManager on linux throws tool exit', () {
    const enospc = 28;
    const eacces = 13;

    test('when writing to a full device', () {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', enospc),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', enospc),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', enospc),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: linuxPlatform,
      );

      const expectedMessage = 'The target device is full';
      expect(
        () async => processManager.start(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () async => processManager.run(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () => processManager.runSync(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when permissions are denied', () {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', eacces),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', eacces),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', eacces),
        ),
      ]);
      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: linuxPlatform,
      );

      const expectedMessage =
          'Flutter failed to run "foo".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.';

      expect(
        () async => processManager.start(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () async => processManager.run(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () => processManager.runSync(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when cannot run executable', () {
      final throwingFakeProcessManager = ThrowingFakeProcessManager(
        const ProcessException('', <String>[], '', eacces),
      );

      final ProcessManager processManager = createProcessManager(
        delegate: throwingFakeProcessManager,
        platform: linuxPlatform,
      );

      const expectedMessage =
          'Flutter failed to run "/path/to/dart".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /path/to/dart && chmod u+rx /path/to/dart';

      expect(
        () async => processManager.canRun('/path/to/dart'),
        throwsToolExit(message: expectedMessage),
      );
    });
  });

  group('ProcessManager on macOS throws tool exit', () {
    const enospc = 28;
    const eacces = 13;
    const ebadarch = 86;
    const eagain = 35;

    test('when writing to a full device', () {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', enospc),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', enospc),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', enospc),
        ),
      ]);
      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: macOSPlatform,
      );

      const expectedMessage = 'The target device is full';

      expect(
        () async => processManager.start(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () async => processManager.run(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () => processManager.runSync(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when permissions are denied', () {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', eacces),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', eacces),
        ),
        const FakeCommand(
          command: <String>['foo'],
          exception: ProcessException('', <String>[], '', eacces),
        ),
      ]);
      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: macOSPlatform,
      );

      const expectedMessage =
          'Flutter failed to run "foo".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.';

      expect(
        () async => processManager.start(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () async => processManager.run(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
      expect(
        () => processManager.runSync(<String>['foo']),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when cannot run executable', () {
      final throwingFakeProcessManager = ThrowingFakeProcessManager(
        const ProcessException('', <String>[], '', eacces),
      );

      final ProcessManager processManager = createProcessManager(
        delegate: throwingFakeProcessManager,
        platform: macOSPlatform,
      );

      const expectedMessage =
          'Flutter failed to run "/path/to/dart".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /path/to/dart && chmod u+rx /path/to/dart';

      expect(
        () async => processManager.canRun('/path/to/dart'),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('when bad CPU type', () async {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException('', <String>[], '', ebadarch),
        ),
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException('', <String>[], '', ebadarch),
        ),
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException('', <String>[], '', ebadarch),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: macOSPlatform,
      );

      const expectedMessage =
          'Flutter failed to run "foo --bar".\n'
          'The binary was built with the incorrect architecture to run on this machine.';
      final Matcher throwsBadArchToolExit = throwsA(
        isA<ToolExit>().having(
          (ToolExit e) => e.message,
          'message',
          allOf(contains(expectedMessage), isNot(contains('Rosetta'))),
        ),
      );

      expect(() async => processManager.start(<String>['foo', '--bar']), throwsBadArchToolExit);
      expect(() async => processManager.run(<String>['foo', '--bar']), throwsBadArchToolExit);
      expect(() => processManager.runSync(<String>['foo', '--bar']), throwsBadArchToolExit);
    });

    test('when up against resource limits (EAGAIN)', () async {
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['foo', '--bar'],
          exception: ProcessException('', <String>[], '', eagain),
        ),
      ]);

      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: macOSPlatform,
      );

      const expectedMessage =
          'Flutter failed to run "foo --bar".\n'
          'Your system may be running into its process limits. '
          'Consider quitting unused apps and trying again.';

      expect(
        () async => processManager.start(<String>['foo', '--bar']),
        throwsToolExit(message: expectedMessage),
      );
    });
  });

  test('ErrorHandlingProcessManager delegates killPid correctly', () async {
    final fakeProcessManager = FakeSignalProcessManager();
    final ProcessManager processManager = createProcessManager(
      delegate: fakeProcessManager,
      platform: linuxPlatform,
    );

    expect(processManager.killPid(1), true);
    expect(processManager.killPid(3, io.ProcessSignal.sigkill), true);
    expect(fakeProcessManager.killedProcesses, <int, io.ProcessSignal>{
      1: io.ProcessSignal.sigterm,
      3: io.ProcessSignal.sigkill,
    });
  });

  group('ErrorHandlingProcessManager ProcessPackageException handling', () {
    const expectedMessage =
        'The Flutter tool could not locate an executable with suitable permissions';
    const command = <String>['foo'];

    test(
      'throws tool exit when ProcessPackageException reports insufficient permissions',
      () async {
        const exception = ProcessPackageException(
          'foo',
          message: 'Found candidates, but lacked sufficient permissions to execute "foo".',
        );
        final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
          const FakeCommand(command: command, exception: exception),
          const FakeCommand(command: command, exception: exception),
          const FakeCommand(command: command, exception: exception),
        ]);
        final ProcessManager processManager = createProcessManager(
          delegate: fakeProcessManager,
          platform: linuxPlatform,
        );

        await expectLater(processManager.start(command), throwsToolExit(message: expectedMessage));
        await expectLater(processManager.run(command), throwsToolExit(message: expectedMessage));
        expect(() => processManager.runSync(command), throwsToolExit(message: expectedMessage));
      },
    );

    test('rethrows ProcessPackageException when executable is not found', () async {
      const exception = ProcessPackageException(
        'foo',
        message: 'Failed to find "foo" in the search path.',
      );
      final fakeProcessManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(command: command, exception: exception),
        const FakeCommand(command: command, exception: exception),
        const FakeCommand(command: command, exception: exception),
      ]);
      final ProcessManager processManager = createProcessManager(
        delegate: fakeProcessManager,
        platform: linuxPlatform,
      );

      await expectLater(processManager.start(command), throwsA(isA<ProcessPackageException>()));
      await expectLater(processManager.run(command), throwsA(isA<ProcessPackageException>()));
      expect(() => processManager.runSync(command), throwsA(isA<ProcessPackageException>()));
    });
  });

  group('CopySync', () {
    const eaccess = 13;
    late FileExceptionHandler exceptionHandler;
    late ErrorHandlingFileSystem fileSystem;

    setUp(() {
      exceptionHandler = FileExceptionHandler();
      fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
    });

    test('copySync handles error if openSync on source file fails', () {
      final File source = fileSystem.file('source');

      exceptionHandler.addError(
        source,
        FileSystemOp.open,
        FileSystemException('', source.path, const OSError('', eaccess)),
      );

      const expectedMessage =
          'Flutter failed to copy source to dest due to source location error.\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /source';
      expect(
        () => fileSystem.file('source').copySync('dest'),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('copySync handles error if createSync on destination file fails', () {
      fileSystem.file('source').createSync();
      final File dest = fileSystem.file('dest');

      exceptionHandler.addError(
        dest,
        FileSystemOp.create,
        FileSystemException('', dest.path, const OSError('', eaccess)),
      );

      const expectedMessage =
          'Flutter failed to create file at "dest".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.';
      expect(
        () => fileSystem.file('source').copySync('dest'),
        throwsToolExit(message: expectedMessage),
      );
    });

    // dart:io is able to clobber read-only files.
    test('copySync will copySync even if the destination is not writable', () {
      fileSystem.file('source').createSync();
      final File dest = fileSystem.file('dest');

      exceptionHandler.addError(
        dest,
        FileSystemOp.open,
        FileSystemException('', dest.path, const OSError('', eaccess)),
      );

      expect(dest, isNot(exists));
      fileSystem.file('source').copySync('dest');
      expect(dest, exists);
    });

    test('copySync will copySync if there are no exceptions', () {
      fileSystem.file('source').createSync();
      final File dest = fileSystem.file('dest');

      expect(dest, isNot(exists));
      fileSystem.file('source').copySync('dest');
      expect(dest, exists);
    });

    test('copySync can directly copy bytes if both files can be opened but copySync fails', () {
      final expectedBytes = List<int>.generate(64 * 1024 + 3, (int i) => i.isEven ? 0 : 1);
      fileSystem.file('source').writeAsBytesSync(expectedBytes);
      final File dest = fileSystem.file('dest');

      exceptionHandler.addError(
        dest,
        FileSystemOp.copy,
        FileSystemException('', dest.path, const OSError('', eaccess)),
      );

      fileSystem.file('source').copySync('dest');
      expect(dest.readAsBytesSync(), expectedBytes);
    });
  });

  group('Copy', () {
    const eaccess = 13;
    late FileExceptionHandler exceptionHandler;
    late ErrorHandlingFileSystem fileSystem;

    setUp(() {
      exceptionHandler = FileExceptionHandler();
      fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
    });

    test('copy handles error if open on source file fails', () async {
      final File source = fileSystem.file('source');

      exceptionHandler.addError(
        source,
        FileSystemOp.open,
        FileSystemException('', source.path, const OSError('', eaccess)),
      );

      const expectedMessage =
          'Flutter failed to copy source to dest due to source location error.\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.\n'
          'Try running:\n'
          r'  sudo chown -R $(whoami) /source';
      await expectLater(
        () => fileSystem.file('source').copy('dest'),
        throwsToolExit(message: expectedMessage),
      );
    });

    test('copy handles error if create on destination file fails', () async {
      final File source = fileSystem.file('source')..createSync();
      final File dest = fileSystem.file('dest');

      exceptionHandler
        ..addError(
          source,
          FileSystemOp.copy,
          FileSystemException('', dest.path, const OSError('', eaccess)),
        )
        ..addError(
          dest,
          FileSystemOp.create,
          FileSystemException('', dest.path, const OSError('', eaccess)),
        );

      const expectedMessage =
          'Flutter failed to create file at "dest".\n'
          'Please ensure that the SDK and/or project is installed in a location that has read/write permissions for the current user.';
      await expectLater(() => source.copy('dest'), throwsToolExit(message: expectedMessage));
    });

    // dart:io is able to clobber read-only files.
    test('copy will copy even if the destination is not writable', () async {
      fileSystem.file('source').createSync();
      final File dest = fileSystem.file('dest');

      exceptionHandler.addError(
        dest,
        FileSystemOp.open,
        FileSystemException('', dest.path, const OSError('', eaccess)),
      );

      expect(dest, isNot(exists));
      await fileSystem.file('source').copy('dest');
      expect(dest, exists);
    });

    test('copy will copy if there are no exceptions', () async {
      fileSystem.file('source').createSync();
      final File dest = fileSystem.file('dest');

      expect(dest, isNot(exists));
      await fileSystem.file('source').copy('dest');
      expect(dest, exists);
    });

    test('copy avoids source open and destination create on the happy path', () async {
      final File source = fileSystem.file('source')..writeAsStringSync('contents');
      final File dest = fileSystem.file('dest');

      exceptionHandler
        ..addError(
          source,
          FileSystemOp.open,
          FileSystemException('', source.path, const OSError('', eaccess)),
        )
        ..addError(
          dest,
          FileSystemOp.create,
          FileSystemException('', dest.path, const OSError('', eaccess)),
        );

      await source.copy(dest.path);
      expect(dest, exists);
      expect(dest.readAsStringSync(), 'contents');
    });

    test('copy creates missing parent directories when initial copy fails', () async {
      final File source = fileSystem.file('source')..writeAsStringSync('contents');
      final File dest = fileSystem.file('nested/dir/dest');

      expect(dest, isNot(exists));
      await source.copy(dest.path);
      expect(dest, exists);
      expect(dest.readAsStringSync(), 'contents');
    });

    test('copy can directly copy bytes if both files can be opened but copy fails', () async {
      final expectedBytes = List<int>.generate(64 * 1024 + 3, (int i) => i.isEven ? 0 : 1);
      final File source = fileSystem.file('source')..writeAsBytesSync(expectedBytes);
      final File dest = fileSystem.file('dest');

      exceptionHandler.addError(
        source,
        FileSystemOp.copy,
        FileSystemException('', dest.path, const OSError('', eaccess)),
      );

      await source.copy('dest');
      expect(dest.readAsBytesSync(), expectedBytes);
    });

    test('copy reports a full disk when the fallback byte copy fails', () async {
      final memoryFileSystem = MemoryFileSystem.test();
      memoryFileSystem.file('source').writeAsStringSync('contents');
      final fileSystem = ErrorHandlingFileSystem(
        delegate: _DiskFullFileSystem(memoryFileSystem),
        platform: linuxPlatform,
      );

      await expectLater(
        () => fileSystem.file('source').copy('dest'),
        throwsToolExit(message: 'The target device is full.'),
      );
      expect(memoryFileSystem.file('dest'), isNot(exists));
    });
  });

  group('Async I/O wrapping', () {
    late FileExceptionHandler exceptionHandler;
    late ErrorHandlingFileSystem fileSystem;

    setUp(() {
      exceptionHandler = FileExceptionHandler();
      fileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
    });

    test('asynchronous exists is wrapped and throws ToolExit on eacces', () async {
      final File file = fileSystem.file('file');
      exceptionHandler.addError(
        file,
        FileSystemOp.exists,
        const FileSystemException('', '', OSError('', 13)), // eacces
      );
      // ignore: avoid_slow_async_io
      expect(() => file.exists(), throwsToolExit());
    });

    test('asynchronous readAsString is wrapped and throws ToolExit on eacces', () async {
      final File file = fileSystem.file('file')..createSync();
      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        const FileSystemException('', '', OSError('', 13)), // eacces
      );
      expect(() => file.readAsString(), throwsToolExit());
    });
  });

  group('Missing file mapping', () {
    late FileExceptionHandler exceptionHandler;
    late ErrorHandlingFileSystem linuxFileSystem;
    late ErrorHandlingFileSystem windowsFileSystem;

    setUp(() {
      exceptionHandler = FileExceptionHandler();
      linuxFileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: linuxPlatform,
      );
      windowsFileSystem = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windowsPlatform,
      );
    });

    test('POSIX enoent (2) throws clean ToolExit', () async {
      final File file = linuxFileSystem.file('file');
      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        const FileSystemException('', '', OSError('', 2)), // enoent
      );
      expect(
        () => file.readAsStringSync(),
        throwsToolExit(message: 'The file or directory could not be found'),
      );
    });

    test('Windows kFileNotFound (2) throws clean ToolExit', () async {
      final File file = windowsFileSystem.file('file');
      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        const FileSystemException('', '', OSError('', 2)), // kFileNotFound
      );
      expect(
        () => file.readAsStringSync(),
        throwsToolExit(message: 'The file or directory could not be found'),
      );
    });

    test('Windows kPathNotFound (3) throws clean ToolExit', () async {
      final File file = windowsFileSystem.file('file');
      exceptionHandler.addError(
        file,
        FileSystemOp.read,
        const FileSystemException('', '', OSError('', 3)), // kPathNotFound
      );
      expect(
        () => file.readAsStringSync(),
        throwsToolExit(message: 'The file or directory could not be found'),
      );
    });
  });

  group('Windows transient lock retry', () {
    late ErrorHandlingFileSystem fileSystem;
    late int attemptsLeft;
    late List<Duration>? originalBackoffs;

    setUp(() {
      originalBackoffs = overrideWindowsRetryBackoffs;
      overrideWindowsRetryBackoffs = const <Duration>[
        Duration.zero,
        Duration.zero,
        Duration.zero,
        Duration.zero,
        Duration.zero,
      ];
    });

    tearDown(() {
      overrideWindowsRetryBackoffs = originalBackoffs;
    });

    ErrorHandlingFileSystem createFileSystemWithTransientErrors({
      required int errorCode,
      required int failures,
      required FileSystemOp targetOp,
      required String targetPath,
    }) {
      attemptsLeft = failures;
      final memoryFileSystem = MemoryFileSystem.test(
        opHandle: (String path, FileSystemOp op) {
          if (path == targetPath && op == targetOp && attemptsLeft > 0) {
            attemptsLeft--;
            throw FileSystemException('', targetPath, OSError('', errorCode));
          }
        },
      );
      return ErrorHandlingFileSystem(delegate: memoryFileSystem, platform: windowsPlatform);
    }

    test('recovers from transient lock during retry loop (sync)', () {
      fileSystem = createFileSystemWithTransientErrors(
        errorCode: kSystemCodeSharingViolation,
        failures: 3,
        targetOp: .write,
        targetPath: '/file',
      );
      final File file = fileSystem.file('/file');

      // This should succeed because we succeed after 3 attempts (within the 5 attempts max)
      file.writeAsStringSync('content');
      expect(attemptsLeft, 0);
      expect(file.readAsStringSync(), 'content');
    });

    test('fails after 5 transient locks and throws ToolExit (sync)', () {
      fileSystem = createFileSystemWithTransientErrors(
        errorCode: kSystemCodeSharingViolation,
        failures: 6,
        targetOp: .write,
        targetPath: '/file',
      );
      final File file = fileSystem.file('/file');

      expect(
        () => file.writeAsStringSync('content'),
        throwsToolExit(message: 'The file is being used by another program'),
      );
    });

    test('recovers from transient lock during retry loop (async)', () async {
      fileSystem = createFileSystemWithTransientErrors(
        errorCode: kSystemCodeSharingViolation,
        failures: 3,
        targetOp: .write,
        targetPath: '/file',
      );
      final File file = fileSystem.file('/file');

      // This should succeed because we succeed after 3 attempts (within the 5 attempts max)
      await file.writeAsString('content');
      expect(attemptsLeft, 0);
      expect(file.readAsStringSync(), 'content');
    });

    test('recovers from ERROR_DIR_NOT_EMPTY on directory deletion during retry loop (sync)', () {
      fileSystem = createFileSystemWithTransientErrors(
        errorCode: kSystemCodeDirNotEmpty,
        failures: 3,
        targetOp: .delete,
        targetPath: '/dir',
      );
      final Directory directory = fileSystem.directory('/dir')..createSync();

      directory.deleteSync(recursive: true);
      expect(attemptsLeft, 0);
      expect(directory, isNot(exists));
    });

    test('fails after 5 ERROR_DIR_NOT_EMPTY attempts and throws ToolExit (sync)', () {
      fileSystem = createFileSystemWithTransientErrors(
        errorCode: kSystemCodeDirNotEmpty,
        failures: 6,
        targetOp: .delete,
        targetPath: '/dir',
      );
      final Directory directory = fileSystem.directory('/dir')..createSync();

      expect(
        () => directory.deleteSync(recursive: true),
        throwsToolExit(message: 'The file is being used by another program'),
      );
      expect(attemptsLeft, 0);
    });

    test(
      'recovers from ERROR_DIR_NOT_EMPTY on directory deletion during retry loop (async)',
      () async {
        fileSystem = createFileSystemWithTransientErrors(
          errorCode: kSystemCodeDirNotEmpty,
          failures: 3,
          targetOp: .delete,
          targetPath: '/dir',
        );
        final Directory directory = fileSystem.directory('/dir')..createSync();

        await directory.delete(recursive: true);
        expect(attemptsLeft, 0);
        expect(directory, isNot(exists));
      },
    );

    test('does not retry ERROR_DIR_NOT_EMPTY on non-recursive deletion', () {
      fileSystem = createFileSystemWithTransientErrors(
        errorCode: kSystemCodeDirNotEmpty,
        failures: 6,
        targetOp: .delete,
        targetPath: '/dir',
      );
      final Directory directory = fileSystem.directory('/dir')..createSync();

      expect(
        () => directory.deleteSync(),
        throwsA(
          isA<FileSystemException>().having(
            (FileSystemException e) => e.osError?.errorCode,
            'errorCode',
            kSystemCodeDirNotEmpty,
          ),
        ),
      );
      expect(attemptsLeft, 5); // Only executed once, no retries performed
    });
  });

  group('deleteIfExists with broken symlinks', () {
    test('successfully clears a broken symlink on disk', () {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final Link link = fileSystem.link('broken_link');
      link.createSync('non_existent_target');

      // Treat it as a File entity (which is what happens in the real crash)
      final File file = fileSystem.file('broken_link');

      // The link exists (as a link entity), but the file entity thinks it does not exist because the target is missing
      expect(fileSystem.typeSync(file.path, followLinks: false), FileSystemEntityType.link);
      expect(file.existsSync(), false); // follows links, target is missing

      // Calling deleteIfExists should return true and clear the link entity
      expect(ErrorHandlingFileSystem.deleteIfExists(file), true);
      expect(fileSystem.typeSync(file.path, followLinks: false), FileSystemEntityType.notFound);
    });
  });

  group('readAsStringSync', () {
    const invalidUtf8Bytes = <int>[0xFF, 0xFE, 0x41];

    for (final (String encodingName, Encoding encoding, String expected)
        in <(String, Encoding, String)>[
          ('AsciiCodec(allowInvalid: true)', const AsciiCodec(allowInvalid: true), '\uFFFD\uFFFDA'),
          ('latin1', latin1, '\u00FF\u00FEA'),
        ]) {
      test('forwards $encodingName to LocalFileSystem delegate', () {
        final localFileSystem = LocalFileSystem.test(signals: FakeSignals());
        addTearDown(localFileSystem.dispose);
        final Directory tempDir = localFileSystem.systemTempDirectory.createTempSync(
          'flutter_tools_read_as_string_sync_test.',
        );
        addTearDown(() => tryToDelete(tempDir));

        final fileSystem = ErrorHandlingFileSystem(
          delegate: localFileSystem,
          platform: linuxPlatform,
        );
        final File file = fileSystem.file(fileSystem.path.join(tempDir.path, 'binary.bin'))
          ..writeAsBytesSync(invalidUtf8Bytes);

        expect(file.readAsStringSync(encoding: encoding), expected);
      });
    }
  });
}

class FakeSignalProcessManager extends Fake implements ProcessManager {
  final killedProcesses = <int, io.ProcessSignal>{};

  @override
  bool killPid(int pid, [io.ProcessSignal signal = io.ProcessSignal.sigterm]) {
    killedProcesses[pid] = signal;
    return true;
  }
}

class ThrowingFakeProcessManager extends Fake implements ProcessManager {
  ThrowingFakeProcessManager(Exception exception) : _exception = exception;

  final Exception _exception;

  @override
  bool canRun(dynamic executable, {String? workingDirectory}) {
    throw _exception;
  }
}

class ThrowsOnCurrentDirectoryFileSystem extends Fake implements FileSystem {
  ThrowsOnCurrentDirectoryFileSystem(this.errorCode);

  final int errorCode;

  @override
  Directory get currentDirectory => throw FileSystemException('', '', OSError('', errorCode));
}

class _ThrowsOnListDirectory extends Fake implements io.Directory {
  _ThrowsOnListDirectory(this.path, this.errorCode);

  @override
  final String path;

  final int errorCode;

  @override
  List<io.FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) {
    throw FileSystemException('Directory listing failed', path, OSError('', errorCode));
  }

  @override
  Stream<io.FileSystemEntity> list({bool recursive = false, bool followLinks = true}) {
    return Stream<io.FileSystemEntity>.error(
      FileSystemException('Directory listing failed', path, OSError('', errorCode)),
    );
  }
}

class FakeFileSystem extends Fake implements FileSystem {
  @override
  Context get path => Context();

  @override
  Directory get currentDirectory {
    throw UnimplementedError();
  }

  @override
  set currentDirectory(dynamic path) {}
}

const _kEnospc = 28;

/// Mirrors `dart:io`'s `_FileStreamConsumer`: a failed write closes the file,
/// so a later `close()` fails with "File closed".
class _DiskFullConsumer implements StreamConsumer<List<int>> {
  var _closed = false;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final List<int> _ in stream) {
      _closed = true;
      throw const FileSystemException(
        'writeFrom failed',
        'dest',
        OSError('No space left on device', _kEnospc),
      );
    }
  }

  @override
  Future<void> close() async {
    if (_closed) {
      throw const FileSystemException('File closed', 'dest');
    }
  }
}

class _DiskFullFileSystem extends ForwardingFileSystem {
  _DiskFullFileSystem(super.delegate);

  @override
  File file(Object? path) => _DiskFullFile(this, delegate.file(path));
}

class _DiskFullFile extends ForwardingFileSystemEntity<File, io.File> with ForwardingFile {
  _DiskFullFile(this.fileSystem, this.delegate);

  @override
  final _DiskFullFileSystem fileSystem;

  @override
  final io.File delegate;

  @override
  File wrapFile(io.File delegate) => _DiskFullFile(fileSystem, delegate);

  @override
  Directory wrapDirectory(io.Directory delegate) => fileSystem.directory(delegate.path);

  @override
  Link wrapLink(io.Link delegate) => fileSystem.link(delegate.path);

  @override
  Future<File> copy(String newPath) async => throw const FileSystemException(
    'Cannot copy file',
    'source',
    OSError('No space left on device', _kEnospc),
  );

  @override
  IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) =>
      IOSink(_DiskFullConsumer());
}
