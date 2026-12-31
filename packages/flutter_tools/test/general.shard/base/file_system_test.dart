// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' as io;

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/signals.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';

class LocalFileSystemFake extends LocalFileSystem {
  LocalFileSystemFake.test({required super.signals}) : super.test();

  @override
  Directory get superSystemTempDirectory => directory('/does_not_exist');
}

void main() {
  group('fsUtils', () {
    late MemoryFileSystem fs;
    late FileSystemUtils fsUtils;

    setUp(() {
      fs = MemoryFileSystem.test();
      fsUtils = FileSystemUtils(fileSystem: fs, platform: FakePlatform());
    });

    test('getUniqueFile creates a unique file name', () async {
      final File fileA = fsUtils.getUniqueFile(fs.currentDirectory, 'foo', 'json')..createSync();
      final File fileB = fsUtils.getUniqueFile(fs.currentDirectory, 'foo', 'json');

      expect(fileA.path, '/foo_01.json');
      expect(fileB.path, '/foo_02.json');
    });

    test('getUniqueDirectory creates a unique directory name', () async {
      final Directory directoryA = fsUtils.getUniqueDirectory(fs.currentDirectory, 'foo')
        ..createSync();
      final Directory directoryB = fsUtils.getUniqueDirectory(fs.currentDirectory, 'foo');

      expect(directoryA.path, '/foo_01');
      expect(directoryB.path, '/foo_02');
    });
  });

  group('copyDirectorySync', () {
    /// Test file_systems.copyDirectorySync() using MemoryFileSystem.
    /// Copies between 2 instances of file systems which is also supported by copyDirectorySync().
    test('test directory copy', () async {
      final sourceMemoryFs = MemoryFileSystem.test();
      const sourcePath = '/some/origin';
      final Directory sourceDirectory = await sourceMemoryFs
          .directory(sourcePath)
          .create(recursive: true);
      sourceMemoryFs.currentDirectory = sourcePath;
      final File sourceFile1 = sourceMemoryFs.file('some_file.txt')..writeAsStringSync('bleh');
      final DateTime writeTime = sourceFile1.lastModifiedSync();
      sourceMemoryFs.file('sub_dir/another_file.txt').createSync(recursive: true);
      sourceMemoryFs.directory('empty_directory').createSync();

      // Copy to another memory file system instance.
      final targetMemoryFs = MemoryFileSystem.test();
      const targetPath = '/some/non-existent/target';
      final Directory targetDirectory = targetMemoryFs.directory(targetPath);

      copyDirectory(sourceDirectory, targetDirectory);

      expect(targetDirectory.existsSync(), true);
      targetMemoryFs.currentDirectory = targetPath;
      expect(targetMemoryFs.directory('empty_directory').existsSync(), true);
      expect(targetMemoryFs.file('sub_dir/another_file.txt').existsSync(), true);
      expect(targetMemoryFs.file('some_file.txt').readAsStringSync(), 'bleh');

      // Assert that the copy operation hasn't modified the original file in some way.
      expect(sourceMemoryFs.file('some_file.txt').lastModifiedSync(), writeTime);
      // There's still 3 things in the original directory as there were initially.
      expect(sourceMemoryFs.directory(sourcePath).listSync().length, 3);
    });

    test('test directory copy with followLinks: true', () async {
      final signals = Signals.test();
      final fileSystem = LocalFileSystem.test(signals: signals);
      final Directory tempDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_copy_directory.',
      );
      try {
        final sourcePath = io.Platform.isWindows ? r'some\origin' : 'some/origin';
        final Directory sourceDirectory = tempDir.childDirectory(sourcePath)
          ..createSync(recursive: true);
        final File sourceFile1 = sourceDirectory.childFile('some_file.txt')
          ..writeAsStringSync('file 1');
        sourceDirectory.childLink('absolute_linked.txt').createSync(sourceFile1.absolute.path);
        final DateTime writeTime = sourceFile1.lastModifiedSync();
        final Directory sourceSubDirectory =
            sourceDirectory.childDirectory('dir1').childDirectory('dir2')
              ..createSync(recursive: true);
        sourceSubDirectory.childFile('another_file.txt').writeAsStringSync('file 2');
        final subdirectorySourcePath = io.Platform.isWindows ? r'dir1\dir2' : 'dir1/dir2';
        sourceDirectory.childLink('relative_linked_sub_dir').createSync(subdirectorySourcePath);
        sourceDirectory.childDirectory('empty_directory').createSync(recursive: true);

        final targetPath = io.Platform.isWindows
            ? r'some\non-existent\target'
            : 'some/non-existent/target';
        final Directory targetDirectory = tempDir.childDirectory(targetPath);

        copyDirectory(sourceDirectory, targetDirectory);

        expect(targetDirectory.existsSync(), true);
        expect(targetDirectory.childFile('some_file.txt').existsSync(), true);
        expect(targetDirectory.childFile('some_file.txt').readAsStringSync(), 'file 1');
        expect(targetDirectory.childFile('absolute_linked.txt').readAsStringSync(), 'file 1');
        expect(targetDirectory.childLink('absolute_linked.txt').existsSync(), false);
        expect(targetDirectory.childDirectory('dir1').childDirectory('dir2').existsSync(), true);
        expect(
          targetDirectory
              .childDirectory('dir1')
              .childDirectory('dir2')
              .childFile('another_file.txt')
              .existsSync(),
          true,
        );
        expect(
          targetDirectory
              .childDirectory('dir1')
              .childDirectory('dir2')
              .childFile('another_file.txt')
              .readAsStringSync(),
          'file 2',
        );
        expect(targetDirectory.childDirectory('relative_linked_sub_dir').existsSync(), true);
        expect(targetDirectory.childLink('relative_linked_sub_dir').existsSync(), false);
        expect(
          targetDirectory
              .childDirectory('relative_linked_sub_dir')
              .childFile('another_file.txt')
              .existsSync(),
          true,
        );
        expect(
          targetDirectory
              .childDirectory('relative_linked_sub_dir')
              .childFile('another_file.txt')
              .readAsStringSync(),
          'file 2',
        );
        expect(targetDirectory.childDirectory('empty_directory').existsSync(), true);

        // Assert that the copy operation hasn't modified the original file in some way.
        expect(sourceDirectory.childFile('some_file.txt').lastModifiedSync(), writeTime);
        // There's still 5 things in the original directory as there were initially.
        expect(sourceDirectory.listSync().length, 5);
      } finally {
        tryToDelete(tempDir);
      }
    });

    test('test directory copy with followLinks: false', () async {
      final signals = Signals.test();
      final fileSystem = LocalFileSystem.test(signals: signals);
      final Directory tempDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_copy_directory.',
      );
      try {
        final sourcePath = io.Platform.isWindows ? r'some\origin' : 'some/origin';
        final Directory sourceDirectory = tempDir.childDirectory(sourcePath)
          ..createSync(recursive: true);
        final File sourceFile1 = sourceDirectory.childFile('some_file.txt')
          ..writeAsStringSync('file 1');
        sourceDirectory.childLink('absolute_linked.txt').createSync(sourceFile1.absolute.path);
        final DateTime writeTime = sourceFile1.lastModifiedSync();
        final Directory sourceSubDirectory =
            sourceDirectory.childDirectory('dir1').childDirectory('dir2')
              ..createSync(recursive: true);
        sourceSubDirectory.childFile('another_file.txt').writeAsStringSync('file 2');
        final subdirectorySourcePath = io.Platform.isWindows ? r'dir1\dir2' : 'dir1/dir2';
        sourceDirectory.childLink('relative_linked_sub_dir').createSync(subdirectorySourcePath);
        sourceDirectory.childDirectory('empty_directory').createSync(recursive: true);

        final targetPath = io.Platform.isWindows
            ? r'some\non-existent\target'
            : 'some/non-existent/target';
        final Directory targetDirectory = tempDir.childDirectory(targetPath);

        copyDirectory(sourceDirectory, targetDirectory, followLinks: false);

        expect(targetDirectory.existsSync(), true);
        expect(targetDirectory.childFile('some_file.txt').existsSync(), true);
        expect(targetDirectory.childFile('some_file.txt').readAsStringSync(), 'file 1');
        expect(targetDirectory.childFile('absolute_linked.txt').readAsStringSync(), 'file 1');
        expect(targetDirectory.childLink('absolute_linked.txt').existsSync(), true);
        expect(
          targetDirectory.childLink('absolute_linked.txt').targetSync(),
          sourceFile1.absolute.path,
        );
        expect(targetDirectory.childDirectory('dir1').childDirectory('dir2').existsSync(), true);
        expect(
          targetDirectory
              .childDirectory('dir1')
              .childDirectory('dir2')
              .childFile('another_file.txt')
              .existsSync(),
          true,
        );
        expect(
          targetDirectory
              .childDirectory('dir1')
              .childDirectory('dir2')
              .childFile('another_file.txt')
              .readAsStringSync(),
          'file 2',
        );
        expect(targetDirectory.childDirectory('relative_linked_sub_dir').existsSync(), true);
        expect(targetDirectory.childLink('relative_linked_sub_dir').existsSync(), true);
        expect(
          targetDirectory.childLink('relative_linked_sub_dir').targetSync(),
          subdirectorySourcePath,
        );
        expect(
          targetDirectory
              .childDirectory('relative_linked_sub_dir')
              .childFile('another_file.txt')
              .existsSync(),
          true,
        );
        expect(
          targetDirectory
              .childDirectory('relative_linked_sub_dir')
              .childFile('another_file.txt')
              .readAsStringSync(),
          'file 2',
        );
        expect(targetDirectory.childDirectory('empty_directory').existsSync(), true);

        // Assert that the copy operation hasn't modified the original file in some way.
        expect(sourceDirectory.childFile('some_file.txt').lastModifiedSync(), writeTime);
        // There's still 5 things in the original directory as there were initially.
        expect(sourceDirectory.listSync().length, 5);
      } finally {
        tryToDelete(tempDir);
      }
    });

    test('Skip files if shouldCopyFile returns false', () {
      final fileSystem = MemoryFileSystem.test();
      final Directory origin = fileSystem.directory('/origin');
      origin.createSync();
      fileSystem.file(fileSystem.path.join('origin', 'a.txt')).writeAsStringSync('irrelevant');
      fileSystem.directory('/origin/nested').createSync();
      fileSystem
          .file(fileSystem.path.join('origin', 'nested', 'a.txt'))
          .writeAsStringSync('irrelevant');
      fileSystem
          .file(fileSystem.path.join('origin', 'nested', 'b.txt'))
          .writeAsStringSync('irrelevant');

      final Directory destination = fileSystem.directory('/destination');
      copyDirectory(
        origin,
        destination,
        shouldCopyFile: (File origin, File dest) {
          return origin.basename == 'b.txt';
        },
      );

      expect(destination.existsSync(), isTrue);
      expect(destination.childDirectory('nested').existsSync(), isTrue);
      expect(destination.childDirectory('nested').childFile('b.txt').existsSync(), isTrue);

      expect(destination.childFile('a.txt').existsSync(), isFalse);
      expect(destination.childDirectory('nested').childFile('a.txt').existsSync(), isFalse);
    });

    test('Skip directories if shouldCopyDirectory returns false', () {
      final fileSystem = MemoryFileSystem.test();
      final Directory origin = fileSystem.directory('/origin');
      origin.createSync();
      fileSystem.file(fileSystem.path.join('origin', 'a.txt')).writeAsStringSync('irrelevant');
      fileSystem.directory('/origin/nested').createSync();
      fileSystem
          .file(fileSystem.path.join('origin', 'nested', 'a.txt'))
          .writeAsStringSync('irrelevant');
      fileSystem
          .file(fileSystem.path.join('origin', 'nested', 'b.txt'))
          .writeAsStringSync('irrelevant');

      final Directory destination = fileSystem.directory('/destination');
      copyDirectory(
        origin,
        destination,
        shouldCopyDirectory: (Directory directory) {
          return !directory.path.endsWith('nested');
        },
      );

      expect(destination, exists);
      expect(destination.childDirectory('nested'), isNot(exists));
      expect(destination.childDirectory('nested').childFile('b.txt'), isNot(exists));
    });

    test('Skip deeply nested directories if shouldCopyDirectory returns false', () {
      final fileSystem = MemoryFileSystem.test();
      final Directory origin = fileSystem.directory('/origin');
      origin.createSync();
      origin.childFile('a.txt').writeAsStringSync('irrelevant');
      final Directory nested = origin.childDirectory('nested')..createSync();
      nested.childFile('b.txt').writeAsStringSync('irrelevant');
      final Directory deep = nested.childDirectory('deep')..createSync();
      deep.childFile('c.txt').writeAsStringSync('irrelevant');

      final Directory destination = fileSystem.directory('/destination');
      copyDirectory(
        origin,
        destination,
        shouldCopyDirectory: (Directory directory) {
          return !directory.path.endsWith('deep');
        },
      );

      expect(destination, exists);
      expect(destination.childFile('a.txt'), exists);
      expect(destination.childDirectory('nested'), exists);
      expect(destination.childDirectory('nested').childFile('b.txt'), exists);
      expect(destination.childDirectory('nested').childDirectory('deep'), isNot(exists));
    });
  });

  group('escapePath', () {
    test('on Windows', () {
      final fileSystem = MemoryFileSystem.test();
      final fsUtils = FileSystemUtils(
        fileSystem: fileSystem,
        platform: FakePlatform(operatingSystem: 'windows'),
      );
      expect(fsUtils.escapePath(r'C:\foo\bar\cool.dart'), r'C:\\foo\\bar\\cool.dart');
      expect(fsUtils.escapePath(r'foo\bar\cool.dart'), r'foo\\bar\\cool.dart');
      expect(fsUtils.escapePath('C:/foo/bar/cool.dart'), 'C:/foo/bar/cool.dart');
      expect(fsUtils.escapePath('c:/foo/bar/cool.dart'), 'C:/foo/bar/cool.dart');
      expect(fsUtils.escapePath('x:/foo/bar/cool.dart'), 'X:/foo/bar/cool.dart');
      expect(fsUtils.escapePath(r'a:\foo\bar\cool.dart'), r'A:\\foo\\bar\\cool.dart');
    });

    test('on Linux', () {
      final fileSystem = MemoryFileSystem.test();
      final fsUtils = FileSystemUtils(fileSystem: fileSystem, platform: FakePlatform());
      expect(fsUtils.escapePath('/foo/bar/cool.dart'), '/foo/bar/cool.dart');
      expect(fsUtils.escapePath('foo/bar/cool.dart'), 'foo/bar/cool.dart');
      expect(fsUtils.escapePath(r'foo\cool.dart'), r'foo\cool.dart');
    });
  });

  group('LocalFileSystem', () {
    late FakeProcessSignal fakeSignal;
    late ProcessSignal signalUnderTest;

    setUp(() {
      fakeSignal = FakeProcessSignal();
      signalUnderTest = ProcessSignal(fakeSignal);
    });

    test('runs shutdown hooks', () async {
      final signals = Signals.test();
      final localFileSystem = LocalFileSystem.test(signals: signals);
      final Directory temp = localFileSystem.systemTempDirectory;

      expect(temp.existsSync(), isTrue);
      expect(localFileSystem.shutdownHooks.registeredHooks, hasLength(1));
      final logger = BufferLogger.test();
      await localFileSystem.shutdownHooks.runShutdownHooks(logger);
      expect(temp.existsSync(), isFalse);
      expect(logger.traceText, contains('Running 1 shutdown hook'));
    });

    test('deletes system temp entry on a fatal signal', () async {
      final completer = Completer<void>();
      final signals = Signals.test();
      final localFileSystem = LocalFileSystem.test(
        signals: signals,
        fatalSignals: <ProcessSignal>[signalUnderTest],
      );
      final Directory temp = localFileSystem.systemTempDirectory;

      signals.addHandler(signalUnderTest, (ProcessSignal s) {
        completer.complete();
      });

      expect(temp.existsSync(), isTrue);

      fakeSignal.controller.add(fakeSignal);
      await completer.future;

      expect(temp.existsSync(), isFalse);
    });

    test('throwToolExit when temp not found', () async {
      final signals = Signals.test();
      final localFileSystem = LocalFileSystemFake.test(signals: signals);

      try {
        localFileSystem.systemTempDirectory;
        fail('expected tool exit');
      } on ToolExit catch (e) {
        expect(
          e.message,
          'Your system temp directory (/does_not_exist) does not exist. '
          'Did you set an invalid override in your environment? '
          'See issue https://github.com/flutter/flutter/issues/74042 for more context.',
        );
      }
    });

    test('recreates systemTempDirectory if deleted externally without duplicating hooks', () async {
      final completer = Completer<void>();
      final signals = Signals.test();
      final localFileSystem = LocalFileSystem.test(
        signals: signals,
        fatalSignals: <ProcessSignal>[signalUnderTest],
      );
      addTearDown(localFileSystem.dispose);

      final Directory firstTemp = localFileSystem.systemTempDirectory;
      expect(firstTemp.existsSync(), isTrue);
      expect(localFileSystem.shutdownHooks.registeredHooks, hasLength(1));

      // Simulate the OS purging stale entries under $TMPDIR while the tool is running.
      firstTemp.deleteSync(recursive: true);
      expect(firstTemp.existsSync(), isFalse);

      final Directory secondTemp = localFileSystem.systemTempDirectory;
      expect(secondTemp.existsSync(), isTrue);
      expect(localFileSystem.shutdownHooks.registeredHooks, hasLength(1));

      final Directory childTemp = secondTemp.createTempSync('core_devices.');
      expect(childTemp.existsSync(), isTrue);

      signals.addHandler(signalUnderTest, (ProcessSignal _) {
        completer.complete();
      });
      fakeSignal.controller.add(fakeSignal);
      await completer.future;

      expect(secondTemp.existsSync(), isFalse);
    });
  });

  group('FileSystemLocking.runLocked', () {
    const retryCases = <(String, String, OSError?)>[
      ('macos EACCES', 'macos', OSError('Permission denied', 13)),
      ('macos EAGAIN', 'macos', OSError('Resource temporarily unavailable', 35)),
      ('linux EAGAIN', 'linux', OSError('Resource temporarily unavailable', 11)),
      ('linux EACCES', 'linux', OSError('Permission denied', 13)),
      ('windows ERROR_SHARING_VIOLATION', 'windows', OSError('Sharing violation', 32)),
      ('windows ERROR_LOCK_VIOLATION', 'windows', OSError('Lock violation', 33)),
      ('missing OSError', 'macos', null),
      ('OSError with noErrorCode', 'macos', OSError('Lock failed')),
    ];

    for (final (String label, String os, OSError? osError) in retryCases) {
      test('retries on $label and succeeds once released', () async {
        var remainingFailures = 2;
        final fs = _LockingTestFileSystem(
          MemoryFileSystem.test(),
          onLock: () {
            if (remainingFailures > 0) {
              remainingFailures--;
              throw FileSystemException('lock failed', '/dir/.lock', osError);
            }
          },
        );
        final logger = BufferLogger.test();
        var scopeRan = false;

        await fs.runLocked<void>(
          lockPath: '/dir/.lock',
          platform: FakePlatform(operatingSystem: os),
          logger: logger,
          scope: () {
            scopeRan = true;
          },
        );

        expect(scopeRan, isTrue);
        expect(fs.lockAttempts, 3);
        expect(fs.closeCount, 3);
        expect(
          logger.warningText,
          contains('Waiting for another flutter command to release the lock...'),
        );
      });
    }

    const unsupportedCases = <(String, String, OSError)>[
      ('macos ENOTSUP (SMB)', 'macos', OSError('Operation not supported', 45)),
      ('macos ENOLCK', 'macos', OSError('No locks available', 77)),
      ('macos ENOSYS', 'macos', OSError('Function not implemented', 78)),
      ('macos EOPNOTSUPP', 'macos', OSError('Operation not supported on socket', 102)),
      ('macos EINVAL', 'macos', OSError('Invalid argument', 22)),
      ('macos EDEADLK (Linux EAGAIN value 11)', 'macos', OSError('Resource deadlock avoided', 11)),
      ('linux ENOLCK', 'linux', OSError('No record locks available', 37)),
      ('linux ENOSYS', 'linux', OSError('Function not implemented', 38)),
      ('linux EOPNOTSUPP', 'linux', OSError('Operation not supported', 95)),
      ('linux EINVAL', 'linux', OSError('Invalid argument', 22)),
      ('linux EDEADLK (macOS EAGAIN value 35)', 'linux', OSError('Resource deadlock avoided', 35)),
      ('windows ERROR_INVALID_FUNCTION', 'windows', OSError('Incorrect function', 1)),
      ('windows ERROR_NOT_SUPPORTED', 'windows', OSError('The request is not supported', 50)),
    ];

    for (final (String label, String os, OSError osError) in unsupportedCases) {
      test('proceeds without lock on non-contention error ($label)', () async {
        var remainingFailures = 20;
        addTearDown(() => remainingFailures = 0);
        final fs = _LockingTestFileSystem(
          MemoryFileSystem.test(),
          onLock: () {
            if (remainingFailures > 0) {
              remainingFailures--;
              throw FileSystemException('lock failed', '/dir/.lock', osError);
            }
          },
        );
        final logger = BufferLogger.test();
        var scopeRan = false;

        await fs
            .runLocked<void>(
              lockPath: '/dir/.lock',
              platform: FakePlatform(operatingSystem: os),
              logger: logger,
              scope: () {
                scopeRan = true;
              },
            )
            .timeout(const Duration(seconds: 1));

        expect(scopeRan, isTrue);
        expect(fs.lockAttempts, 1);
        expect(fs.closeCount, 1);
        expect(logger.warningText, isEmpty);
        expect(logger.traceText, contains('proceeding without lock'));
      });
    }
  });
}

class _LockingTestFileSystem extends ForwardingFileSystem {
  _LockingTestFileSystem(super.delegate, {required this.onLock});

  final void Function() onLock;
  int lockAttempts = 0;
  int closeCount = 0;

  @override
  File file(Object? path) => _LockingTestFile(this, delegate.file(path));
}

class _LockingTestFile extends ForwardingFileSystemEntity<File, io.File> with ForwardingFile {
  _LockingTestFile(this._fileSystem, this.delegate);

  final _LockingTestFileSystem _fileSystem;

  @override
  final io.File delegate;

  @override
  FileSystem get fileSystem => _fileSystem;

  @override
  File wrapFile(io.File delegate) => _fileSystem.file(delegate.path);

  @override
  Directory wrapDirectory(io.Directory delegate) => _fileSystem.directory(delegate.path);

  @override
  Link wrapLink(io.Link delegate) => _fileSystem.link(delegate.path);

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    return _LockingTestRandomAccessFile(_fileSystem, super.openSync(mode: mode));
  }
}

class _LockingTestRandomAccessFile extends Fake implements RandomAccessFile {
  _LockingTestRandomAccessFile(this._fileSystem, this._delegate);

  final _LockingTestFileSystem _fileSystem;
  final RandomAccessFile _delegate;

  @override
  void lockSync([FileLock mode = FileLock.exclusive, int start = 0, int end = -1]) {
    _fileSystem.lockAttempts++;
    _fileSystem.onLock();
  }

  @override
  void closeSync() {
    _fileSystem.closeCount++;
    _delegate.closeSync();
  }
}

class FakeProcessSignal extends Fake implements io.ProcessSignal {
  final controller = StreamController<io.ProcessSignal>();

  @override
  Stream<io.ProcessSignal> watch() => controller.stream;
}
