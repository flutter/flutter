// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_system/file_store.dart';

import '../../src/common.dart';

void main() {
  test('FileStore initializes file cache', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File cacheFile = fileSystem.file(FileStore.kFileCache);
    final fileCache = FileStore(
      cacheFile: cacheFile,
      logger: BufferLogger.test(),
      platform: FakePlatform(),
    );
    fileCache.initialize();
    fileCache.persist();

    expect(cacheFile, exists);

    final Uint8List buffer = cacheFile.readAsBytesSync();
    final fileStorage = FileStorage.fromBuffer(buffer);

    expect(fileStorage.files, isEmpty);
    expect(fileStorage.version, 2);
  });

  test('FileStore can use timestamp strategy', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File cacheFile = fileSystem.file(FileStore.kFileCache);
    final fileCache = FileStore(
      cacheFile: cacheFile,
      logger: BufferLogger.test(),
      platform: FakePlatform(),
      strategy: FileStoreStrategy.timestamp,
    );
    fileCache.initialize();
    final File file = fileSystem.file('test')..createSync();

    // Initial run does not contain any timestamps for file.
    expect(fileCache.diffFileList(<File>[file]), hasLength(1));

    // Swap current timestamps to previous timestamps.
    fileCache.persistIncremental();

    // timestamp matches previous timestamp.
    expect(fileCache.diffFileList(<File>[file]), isEmpty);

    // clear current timestamp list.
    fileCache.persistIncremental();

    // modify the time stamp.
    file.setLastModifiedSync(DateTime(1991));

    // verify the file is marked as dirty again.
    expect(fileCache.diffFileList(<File>[file]), hasLength(1));
  });

  test('FileStore saves and restores to file cache', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File cacheFile = fileSystem.file(FileStore.kFileCache);
    final fileCache = FileStore(
      cacheFile: cacheFile,
      logger: BufferLogger.test(),
      platform: FakePlatform(),
    );
    final File file = fileSystem.file('foo.dart')
      ..createSync()
      ..writeAsStringSync('hello');

    fileCache.initialize();
    fileCache.diffFileList(<File>[file]);
    fileCache.persist();
    final String? currentHash = fileCache.currentAssetKeys[file.path];
    final Uint8List buffer = cacheFile.readAsBytesSync();
    var fileStorage = FileStorage.fromBuffer(buffer);

    expect(fileStorage.files.single.hash, currentHash);
    expect(fileStorage.files.single.path, file.path);

    final newfileCache = FileStore(
      cacheFile: cacheFile,
      logger: BufferLogger.test(),
      platform: FakePlatform(),
    );
    newfileCache.initialize();
    expect(newfileCache.currentAssetKeys, isEmpty);
    expect(newfileCache.previousAssetKeys['foo.dart'], currentHash);
    newfileCache.persist();

    // Still persisted correctly.
    fileStorage = FileStorage.fromBuffer(buffer);

    expect(fileStorage.files.single.hash, currentHash);
    expect(fileStorage.files.single.path, file.path);
  });

  group('large file hash cache', () {
    late File file;
    late File cacheFile;
    late FileStore store;
    late int opens;

    FileStore initialize({Platform? platform, SystemClock? clock}) {
      return FileStore(
        cacheFile: cacheFile,
        logger: BufferLogger.test(),
        platform: platform ?? FakePlatform(),
        clock: clock ?? SystemClock.fixed(DateTime.utc(2030)),
      )..initialize();
    }

    setUp(() {
      opens = 0;
      final FileSystem fs = MemoryFileSystem.test(
        opHandle: (String path, FileSystemOp op) {
          if (path == 'asset' && op == FileSystemOp.open) {
            opens++;
          }
        },
      );
      cacheFile = fs.file(FileStore.kFileCache);
      file = fs.file('asset')..writeAsBytesSync(Uint8List(FileStore.minCachedHashSize));
      file.setLastModifiedSync(DateTime.utc(2025));
      opens = 0;
      store = initialize();
    });

    test('skips opening an unchanged large file across process and incremental caches', () {
      expect(store.diffFileList(<File>[file]), <File>[file]);
      expect(opens, 1);
      final String? originalHash = store.currentAssetKeys[file.path];
      store.persist();

      store = initialize();
      expect(store.diffFileList(<File>[file]), isEmpty);
      expect(store.currentAssetKeys[file.path], originalHash);
      expect(opens, 1);

      store.persistIncremental();
      expect(store.diffFileList(<File>[file]), isEmpty);
      expect(store.currentAssetKeys[file.path], originalHash);
      expect(opens, 1);
    });

    test('rehashes a same-tick rewrite after persisting the cache', () {
      final DateTime tick = file.statSync().modified;
      store = initialize(clock: SystemClock.fixed(tick));
      store.diffFileList(<File>[file]);
      store.persist();
      file
        ..writeAsBytesSync(Uint8List(FileStore.minCachedHashSize)..[0] = 1)
        ..setLastModifiedSync(tick);

      store = initialize();
      expect(store.diffFileList(<File>[file]), <File>[file]);
    });

    void expectChangeTimeCacheBehavior(Duration age, int expectedOpens) {
      final DateTime changed = file.statSync().changed;
      file.setLastModifiedSync(changed.subtract(const Duration(seconds: 1)));
      final FileStat stat = file.statSync();
      final DateTime tick = stat.changed;
      expect(stat.modified.isBefore(tick), isTrue);

      store = initialize(clock: SystemClock.fixed(tick.add(age)));
      expect(store.diffFileList(<File>[file]), <File>[file]);
      expect(opens, 1);
      store.persistIncremental();

      expect(store.diffFileList(<File>[file]), isEmpty);
      expect(opens, expectedOpens);
    }

    test('rehashes an incremental entry at the change-time boundary', () {
      expectChangeTimeCacheBehavior(const Duration(seconds: 2), 2);
    });

    test('reuses an incremental hash one microsecond past the change-time boundary', () {
      expectChangeTimeCacheBehavior(const Duration(seconds: 2, microseconds: 1), 1);
    });

    test('rehashes same-size edits and refreshes metadata after a touch', () {
      store.diffFileList(<File>[file]);
      store.persistIncremental();

      file.setLastModifiedSync(DateTime.utc(2026));
      expect(store.diffFileList(<File>[file]), isEmpty);
      expect(opens, 2);
      store.persistIncremental();

      expect(store.diffFileList(<File>[file]), isEmpty);
      expect(opens, 2);
      store.persistIncremental();

      file
        ..writeAsBytesSync(Uint8List(FileStore.minCachedHashSize)..[0] = 1)
        ..setLastModifiedSync(DateTime.utc(2027));
      opens = 0;
      expect(store.diffFileList(<File>[file]), <File>[file]);
      expect(opens, 1);
    });

    test('rehashes when the size changes without a new modification time', () {
      store.diffFileList(<File>[file]);
      store.persistIncremental();
      file
        ..writeAsStringSync('x', mode: FileMode.append)
        ..setLastModifiedSync(DateTime.utc(2025));
      opens = 0;

      expect(store.diffFileList(<File>[file]), <File>[file]);
      expect(opens, 1);
    });

    test('rehashes a replacement with the same size and modification time', () {
      store.diffFileList(<File>[file]);
      store.persistIncremental();
      final FileStat original = file.statSync();
      cacheFile.parent
          .childFile('replacement')
          .writeAsBytesSync(Uint8List(FileStore.minCachedHashSize)..[0] = 1);
      cacheFile.parent.childFile('replacement').copySync(file.path);
      file.setLastModifiedSync(original.modified);
      final FileStat replacement = file.statSync();
      expect(replacement.size, original.size);
      expect(replacement.modified, original.modified);
      expect(replacement.changed, isNot(original.changed));

      expect(store.diffFileList(<File>[file]), <File>[file]);
      expect(opens, 2);
    });

    test('Windows rehashes when a same-size edit preserves all metadata', () {
      store.diffFileList(<File>[file]);
      store.persist();
      final FileStat original = file.statSync();
      file
        ..writeAsBytesSync(Uint8List(FileStore.minCachedHashSize)..[0] = 1)
        ..setLastModifiedSync(original.modified);
      final FileStat edited = file.statSync();
      expect(edited.size, original.size);
      expect(edited.modified, original.modified);
      expect(edited.changed, original.changed);
      opens = 0;

      store = initialize(platform: FakePlatform(operatingSystem: 'windows'));
      expect(store.diffFileList(<File>[file]), <File>[file]);
      expect(opens, 1);
    });

    test('only reuses hashes for files at or above the size threshold', () {
      file.writeAsBytesSync(Uint8List(FileStore.minCachedHashSize - 1));
      opens = 0;
      store.diffFileList(<File>[file]);
      store.persistIncremental();

      expect(store.diffFileList(<File>[file]), isEmpty);
      expect(opens, 2);
    });

    test('rehashes a version 2 cache entry without metadata', () {
      store.diffFileList(<File>[file]);
      final String? hash = store.currentAssetKeys[file.path];
      cacheFile.writeAsStringSync('{"version":2,"files":[{"path":"asset","hash":"$hash"}]}');

      store = initialize();
      expect(store.previousAssetKeys[file.path], hash);
      expect(store.diffFileList(<File>[file]), isEmpty);
      expect(opens, 2);

      store.persistIncremental();
      expect(store.diffFileList(<File>[file]), isEmpty);
      expect(opens, 2);
    });

    test('does not reuse hashes after a file goes missing', () {
      store.diffFileList(<File>[file]);
      store.persistIncremental();
      file.deleteSync();

      expect(store.diffFileList(<File>[file]), <File>[file]);
      expect(store.previousAssetKeys, isEmpty);
      expect(store.currentAssetKeys, isEmpty);

      file
        ..writeAsBytesSync(Uint8List(FileStore.minCachedHashSize))
        ..setLastModifiedSync(DateTime.utc(2025));
      opens = 0;
      expect(store.diffFileList(<File>[file]), <File>[file]);
      expect(opens, 1);
    });

    test('can force hashing an output after a target has run', () {
      store.diffFileList(<File>[file]);
      store.persistIncremental();
      expect(store.diffFileList(<File>[file]), isEmpty);
      expect(opens, 1);

      expect(store.diffFileList(<File>[file], useCachedHashes: false), isEmpty);
      expect(opens, 2);
    });
  });

  test('FileStore handles changed format', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File cacheFile = fileSystem.file(FileStore.kFileCache)
      ..writeAsStringSync(
        '{"version":1,"files":[{"path_old":"foo.dart","hash_old":"f95b70fdc3088560732a5ac135644506"}]}',
      );
    final fileCache = FileStore(
      cacheFile: cacheFile,
      logger: BufferLogger.test(),
      platform: FakePlatform(),
    );

    fileCache.initialize();
    expect(cacheFile, isNot(exists));
  });

  test('FileStore handles persisting with a missing build directory', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File cacheFile = fileSystem.directory('example').childFile(FileStore.kFileCache)
      ..createSync(recursive: true);
    final fileCache = FileStore(
      cacheFile: cacheFile,
      logger: BufferLogger.test(),
      platform: FakePlatform(),
    );
    final File file = fileSystem.file('foo.dart')
      ..createSync()
      ..writeAsStringSync('hello');
    fileCache.initialize();

    cacheFile.parent.deleteSync(recursive: true);

    fileCache.diffFileList(<File>[file]);

    expect(fileCache.persist, returnsNormally);
  });

  test('FileStore handles hashing missing files', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File cacheFile = fileSystem.file(FileStore.kFileCache);
    final fileCache = FileStore(
      cacheFile: cacheFile,
      logger: BufferLogger.test(),
      platform: FakePlatform(),
    );
    fileCache.initialize();

    final List<File> results = fileCache.diffFileList(<File>[fileSystem.file('hello.dart')]);

    expect(results, hasLength(1));
    expect(results.single.path, 'hello.dart');
    expect(fileCache.currentAssetKeys, isNot(contains(fileSystem.path.absolute('hello.dart'))));
  });

  test('FileStore handles failure to persist file cache', () async {
    final handler = FileExceptionHandler();
    final FileSystem fileSystem = MemoryFileSystem.test(opHandle: handler.opHandle);
    final logger = BufferLogger.test();

    final File cacheFile = fileSystem.file('foo')..createSync();
    handler.addError(cacheFile, FileSystemOp.write, const FileSystemException('Out of space!'));

    final fileCache = FileStore(cacheFile: cacheFile, logger: logger, platform: FakePlatform());

    fileCache.initialize();
    fileCache.persist();

    expect(logger.errorText, contains('Out of space!'));
  });

  test('FileStore handles failure to restore file cache', () async {
    final handler = FileExceptionHandler();
    final FileSystem fileSystem = MemoryFileSystem.test(opHandle: handler.opHandle);
    final logger = BufferLogger.test();

    final File cacheFile = fileSystem.file('foo')..createSync();
    handler.addError(cacheFile, FileSystemOp.read, const FileSystemException('Out of space!'));

    final fileCache = FileStore(cacheFile: cacheFile, logger: logger, platform: FakePlatform());

    fileCache.initialize();

    expect(logger.errorText, contains('Out of space!'));
  });

  test('FileStore handles chunked conversion of a file', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File cacheFile = fileSystem.directory('example').childFile(FileStore.kFileCache)
      ..createSync(recursive: true);
    final fileCache = FileStore(
      cacheFile: cacheFile,
      logger: BufferLogger.test(),
      platform: FakePlatform(),
    );
    final File file = fileSystem.file('foo.dart')
      ..createSync()
      ..writeAsStringSync('hello');
    fileCache.initialize();

    cacheFile.parent.deleteSync(recursive: true);

    fileCache.diffFileList(<File>[file]);

    expect(fileCache.currentAssetKeys['foo.dart'], '5d41402abc4b2a76b9719d911017c592');
  });
}
