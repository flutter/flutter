// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io;

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:test/fake.dart';

import '../src/common.dart';
import '../src/fake_http_client.dart';
import '../src/fakes.dart';

final Platform testPlatform = FakePlatform();

void main() {
  test('ArtifactUpdater can download a zip archive', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );

    await artifactUpdater.downloadZipArchive(
      'test message',
      Uri.parse('http://test.zip'),
      fileSystem.currentDirectory.childDirectory('out'),
    );
    expect(logger.statusText, contains('test message'));
    expect(fileSystem.file('out/test'), exists);
  });

  test(
    'ArtifactUpdater calls onExtracted with the downloaded zip archive after extracting it',
    () async {
      final operatingSystemUtils = FakeOperatingSystemUtils();
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final artifactUpdater = ArtifactUpdater(
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: operatingSystemUtils,
        platform: testPlatform,
        httpClient: FakeHttpClient.list(<FakeRequest>[
          FakeRequest(
            Uri.parse('http://test.zip'),
            response: FakeResponse(body: utf8.encode('archive contents')),
          ),
        ]),
        tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
        allowedBaseUrls: <String>['http://test.zip'],
      );

      final Uri archiveUrl = Uri.parse('http://test.zip');
      final Directory outputDir = fileSystem.currentDirectory.childDirectory('out');
      Uri? extractedUrl;
      String? archiveContents;
      Directory? extractedLocation;
      var wasExtracted = false;
      await artifactUpdater.downloadZipArchive(
        'test message',
        archiveUrl,
        outputDir,
        onExtracted:
            ({required Uri url, required File archive, required Directory location}) async {
              extractedUrl = url;
              archiveContents = archive.readAsStringSync();
              extractedLocation = location;
              wasExtracted = fileSystem.file('out/test').existsSync();
            },
      );
      expect(extractedUrl, archiveUrl);
      expect(archiveContents, 'archive contents');
      expect(extractedLocation?.path, outputDir.path);
      expect(wasExtracted, isTrue);
    },
  );

  test('ArtifactUpdater can download a zip archive and delete stale files', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );
    // Unrelated file from another cache.
    fileSystem.file('out/bar').createSync(recursive: true);
    // Stale file from current cache.
    fileSystem.file('out/test/foo.txt').createSync(recursive: true);

    await artifactUpdater.downloadZipArchive(
      'test message',
      Uri.parse('http://test.zip'),
      fileSystem.currentDirectory.childDirectory('out'),
    );
    expect(logger.statusText, contains('test message'));
    expect(fileSystem.file('out/test'), exists);
    expect(fileSystem.file('out/bar'), exists);
    expect(fileSystem.file('out/test/foo.txt'), isNot(exists));
  });

  test('ArtifactUpdater will delete any denylisted files from the outputDirectory', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final Directory tempStorage = fileSystem.currentDirectory.childDirectory('temp');
    final String localZipPath = tempStorage.childFile('test.zip').path;
    File? desiredArtifact;
    File? entitlementsFile;
    File? nestedWithoutEntitlementsFile;
    File? unsignedBinariesFile;
    operatingSystemUtils.unzipCallbacks[localZipPath] = (Directory outputDirectory) {
      desiredArtifact = outputDirectory.childFile('artifact.bin')..createSync();
      entitlementsFile = outputDirectory.childFile('entitlements.txt')..createSync();
      nestedWithoutEntitlementsFile =
          outputDirectory.childDirectory('dir').childFile('without_entitlements.txt')
            ..createSync(recursive: true);
      unsignedBinariesFile = outputDirectory.childFile('unsigned_binaries.txt')..createSync();
    };
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: tempStorage..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );

    // entitlements file cached from before the tool had a denylist
    final File staleEntitlementsFile = fileSystem.file('out/path/to/entitlements.txt')
      ..createSync(recursive: true);

    expect(staleEntitlementsFile, exists);
    await artifactUpdater.downloadZipArchive(
      'test message',
      Uri.parse('http://test.zip'),
      fileSystem.currentDirectory.childDirectory('out'),
    );
    expect(logger.statusText, contains('test message'));
    expect(desiredArtifact, exists);
    expect(entitlementsFile, isNot(exists));
    expect(nestedWithoutEntitlementsFile, isNot(exists));
    expect(unsignedBinariesFile, isNot(exists));
    expect(staleEntitlementsFile, isNot(exists));
  });

  test('ArtifactUpdater will not validate the md5 hash if the '
      'x-goog-hash header is present but missing an md5 entry', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();

    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.list(<FakeRequest>[
        FakeRequest(
          Uri.parse('http://test.zip'),
          response: const FakeResponse(headers: <String, List<String>>{'x-goog-hash': <String>[]}),
        ),
      ]),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );

    await artifactUpdater.downloadZipArchive(
      'test message',
      Uri.parse('http://test.zip'),
      fileSystem.currentDirectory.childDirectory('out'),
    );
    expect(logger.statusText, contains('test message'));
    expect(fileSystem.file('out/test'), exists);
  });

  test('ArtifactUpdater will validate the md5 hash if the '
      'x-goog-hash header is present', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();

    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.list(<FakeRequest>[
        FakeRequest(
          Uri.parse('http://test.zip'),
          response: const FakeResponse(
            body: <int>[0],
            headers: <String, List<String>>{
              'x-goog-hash': <String>['foo-bar-baz', 'md5=k7iFrf4NoInN9jSQT9WfcQ=='],
            },
          ),
        ),
      ]),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );

    await artifactUpdater.downloadZipArchive(
      'test message',
      Uri.parse('http://test.zip'),
      fileSystem.currentDirectory.childDirectory('out'),
    );
    expect(logger.statusText, contains('test message'));
    expect(fileSystem.file('out/test'), exists);
  });

  test('ArtifactUpdater will validate the md5 hash if the '
      'x-goog-hash header is present and throw if it does not match', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();

    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.list(<FakeRequest>[
        FakeRequest(
          Uri.parse('http://test.zip'),
          response: const FakeResponse(
            body: <int>[0],
            headers: <String, List<String>>{
              'x-goog-hash': <String>['foo-bar-baz', 'md5=k7iFrf4SQT9WfcQ=='],
            },
          ),
        ),
        FakeRequest(
          Uri.parse('http://test.zip'),
          response: const FakeResponse(
            headers: <String, List<String>>{
              'x-goog-hash': <String>['foo-bar-baz', 'md5=k7iFrf4SQT9WfcQ=='],
            },
          ),
        ),
      ]),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );

    await expectLater(
      () async => artifactUpdater.downloadZipArchive(
        'test message',
        Uri.parse('http://test.zip'),
        fileSystem.currentDirectory.childDirectory('out'),
      ),
      throwsToolExit(message: 'k7iFrf4SQT9WfcQ=='),
    ); // validate that the hash mismatch message is included.
  });

  test('ArtifactUpdater closes the downloaded file if the connection drops so it can be '
      'deleted and the download retried', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = _OpenHandleTrackingFileSystem(MemoryFileSystem.test());
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.list(<FakeRequest>[
        FakeRequest(
          Uri.parse('http://test.zip'),
          response: const FakeResponse(
            body: <int>[0],
            bodyError: HttpException('Connection closed while receiving data'),
          ),
        ),
        FakeRequest(Uri.parse('http://test.zip')),
      ]),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );

    await artifactUpdater.downloadZipArchive(
      'test message',
      Uri.parse('http://test.zip'),
      fileSystem.currentDirectory.childDirectory('out'),
    );

    expect(logger.traceText, contains('Connection closed while receiving data'));
    expect(fileSystem.file('out/test'), exists);
    expect(fileSystem.openPaths, isEmpty);
  });

  test(
    'ArtifactUpdater will restart the status ticker if it needs to retry the download',
    () async {
      final operatingSystemUtils = FakeOperatingSystemUtils();
      final fileSystem = MemoryFileSystem.test();
      final Logger logger = StdoutLogger(
        terminal: Terminal.test(supportsColor: true),
        stdio: FakeStdio(),
        outputPreferences: OutputPreferences.test(),
      );
      final artifactUpdater = ArtifactUpdater(
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: operatingSystemUtils,
        platform: testPlatform,
        httpClient: FakeHttpClient.list(<FakeRequest>[
          FakeRequest(Uri.parse('http://test.zip'), responseError: const HttpException('')),
          FakeRequest(Uri.parse('http://test.zip')),
        ]),
        tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
        allowedBaseUrls: <String>['http://test.zip'],
      );

      await artifactUpdater.downloadZipArchive(
        'test message',
        Uri.parse('http://test.zip'),
        fileSystem.currentDirectory.childDirectory('out'),
      );

      expect(fileSystem.file('out/test'), exists);
    },
  );

  test('ArtifactUpdater will re-attempt on a non-200 response', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();

    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.list(<FakeRequest>[
        FakeRequest(
          Uri.parse('http://test.zip'),
          response: const FakeResponse(statusCode: HttpStatus.preconditionFailed),
        ),
        FakeRequest(
          Uri.parse('http://test.zip'),
          response: const FakeResponse(statusCode: HttpStatus.preconditionFailed),
        ),
      ]),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );

    await expectLater(
      () async => artifactUpdater.downloadZipArchive(
        'test message',
        Uri.parse('http://test.zip'),
        fileSystem.currentDirectory.childDirectory('out'),
      ),
      throwsToolExit(),
    );

    expect(logger.statusText, contains('test message'));
    expect(fileSystem.file('out/test'), isNot(exists));
  });

  test(
    'ArtifactUpdater will tool exit on an ArgumentError from http client with base url override',
    () async {
      final operatingSystemUtils = FakeOperatingSystemUtils();
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final artifactUpdater = ArtifactUpdater(
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: operatingSystemUtils,
        platform: FakePlatform(
          environment: <String, String>{'FLUTTER_STORAGE_BASE_URL': 'foo-bar'},
        ),
        httpClient: FakeHttpClient.list(<FakeRequest>[
          FakeRequest(Uri.parse('http://foo-bar/test.zip'), responseError: ArgumentError()),
        ]),
        tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
        allowedBaseUrls: <String>['http://foo-bar/test.zip'],
      );

      await expectLater(
        () async => artifactUpdater.downloadZipArchive(
          'test message',
          Uri.parse('http://foo-bar/test.zip'),
          fileSystem.currentDirectory.childDirectory('out'),
        ),
        throwsToolExit(),
      );

      expect(logger.statusText, contains('test message'));
      expect(fileSystem.file('out/test'), isNot(exists));
    },
  );

  test(
    'ArtifactUpdater will rethrow on an ArgumentError from http client without base url override',
    () async {
      final operatingSystemUtils = FakeOperatingSystemUtils();
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final artifactUpdater = ArtifactUpdater(
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: operatingSystemUtils,
        platform: testPlatform,
        httpClient: FakeHttpClient.list(<FakeRequest>[
          FakeRequest(Uri.parse('http://test.zip'), responseError: ArgumentError()),
        ]),
        tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
        allowedBaseUrls: <String>['http://test.zip'],
      );

      await expectLater(
        () async => artifactUpdater.downloadZipArchive(
          'test message',
          Uri.parse('http://test.zip'),
          fileSystem.currentDirectory.childDirectory('out'),
        ),
        throwsArgumentError,
      );

      expect(logger.statusText, contains('test message'));
      expect(fileSystem.file('out/test'), isNot(exists));
    },
  );

  test('ArtifactUpdater will re-download a file if unzipping fails', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );
    operatingSystemUtils.failures = 1;

    await artifactUpdater.downloadZipArchive(
      'test message',
      Uri.parse('http://test.zip'),
      fileSystem.currentDirectory.childDirectory('out'),
    );
    expect(logger.statusText, contains('test message'));
    expect(fileSystem.file('out/test'), exists);
  });

  test('ArtifactUpdater will de-download a file if unzipping fails on windows', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );
    operatingSystemUtils.failures = 1;

    await artifactUpdater.downloadZipArchive(
      'test message',
      Uri.parse('http://test.zip'),
      fileSystem.currentDirectory.childDirectory('out'),
    );
    expect(logger.statusText, contains('test message'));
    expect(fileSystem.file('out/test'), exists);
  });

  test('ArtifactUpdater will bail with a tool exit if unzipping fails more than twice', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );
    operatingSystemUtils.failures = 2;

    expect(
      artifactUpdater.downloadZipArchive(
        'test message',
        Uri.parse('http://test.zip'),
        fileSystem.currentDirectory.childDirectory('out'),
      ),
      throwsToolExit(),
    );
    expect(fileSystem.file('te,[/test'), isNot(exists));
    expect(fileSystem.file('out/test'), isNot(exists));
  });

  test('ArtifactUpdater will bail if unzipping fails more than twice on Windows', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );
    operatingSystemUtils.failures = 2;

    expect(
      artifactUpdater.downloadZipArchive(
        'test message',
        Uri.parse('http://test.zip'),
        fileSystem.currentDirectory.childDirectory('out'),
      ),
      throwsToolExit(),
    );
    expect(fileSystem.file('te,[/test'), isNot(exists));
    expect(fileSystem.file('out/test'), isNot(exists));
  });

  test('ArtifactUpdater can download a tar archive', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );

    await artifactUpdater.downloadZippedTarball(
      'test message',
      Uri.parse('http://test.zip'),
      fileSystem.currentDirectory.childDirectory('out'),
    );
    expect(fileSystem.file('out/test'), exists);
  });

  test('ArtifactUpdater can download a single file', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://example.com'],
    );

    await artifactUpdater.downloadFile(
      'test message',
      Uri.parse('http://example.com/test.json'),
      fileSystem.currentDirectory.childDirectory('out'),
    );
    expect(fileSystem.file('out/test.json'), exists);
  });

  test('ArtifactUpdater will delete downloaded files if they exist.', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = ArtifactUpdater(
      fileSystem: fileSystem,
      logger: logger,
      operatingSystemUtils: operatingSystemUtils,
      platform: testPlatform,
      httpClient: FakeHttpClient.any(),
      tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
      allowedBaseUrls: <String>['http://test.zip'],
    );

    artifactUpdater.downloadedFiles.addAll(<File>[
      fileSystem.file('a/b/c/d')..createSync(recursive: true),
      fileSystem.file('d/e/f'),
    ]);

    artifactUpdater.removeDownloadedFiles();

    expect(fileSystem.file('a/b/c/d'), isNot(exists));
    expect(logger.errorText, isEmpty);
  });

  test(
    'ArtifactUpdater will tool exit if deleting the existing artifacts fails with 32 on windows',
    () async {
      const kSharingViolation = 32;
      final handler = FileExceptionHandler();
      final operatingSystemUtils = FakeOperatingSystemUtils();
      final fileSystem = MemoryFileSystem.test(opHandle: handler.opHandle);
      final logger = BufferLogger.test();
      final artifactUpdater = ArtifactUpdater(
        fileSystem: fileSystem,
        logger: logger,
        operatingSystemUtils: operatingSystemUtils,
        platform: FakePlatform(operatingSystem: 'windows'),
        httpClient: FakeHttpClient.any(),
        tempStorage: fileSystem.currentDirectory.childDirectory('temp')..createSync(),
        allowedBaseUrls: <String>['http://test.zip'],
      );

      final Directory errorDirectory =
          fileSystem.currentDirectory.childDirectory('out').childDirectory('test')
            ..createSync(recursive: true);
      handler.addError(
        errorDirectory,
        FileSystemOp.delete,
        const FileSystemException('', '', OSError('', kSharingViolation)),
      );

      await expectLater(
        () async => artifactUpdater.downloadZippedTarball(
          'test message',
          Uri.parse('http://test.zip'),
          fileSystem.currentDirectory.childDirectory('out'),
        ),
        throwsToolExit(
          message: 'Failed to delete /out/test because the local file/directory is in use by another process',
        ),
      );
      expect(fileSystem.file('out/test'), isNot(exists));
    },
  );
}

class FakeOperatingSystemUtils extends Fake implements OperatingSystemUtils {
  int failures = 0;

  /// A mapping of zip [File] paths to callbacks that receive the `targetDirectory`.
  ///
  /// Use this to have [unzip] generate an arbitrary set of [FileSystemEntity]s
  /// under `targetDirectory`.
  final unzipCallbacks = <String, void Function(Directory)>{};

  @override
  void unzip(File file, Directory targetDirectory) {
    if (failures > 0) {
      failures -= 1;
      throw Exception();
    }
    if (unzipCallbacks.containsKey(file.path)) {
      unzipCallbacks[file.path]!(targetDirectory);
    } else {
      targetDirectory
          .childFile(file.fileSystem.path.basenameWithoutExtension(file.path))
          .createSync();
    }
  }

  @override
  void unpack(File gzippedTarFile, Directory targetDirectory) {
    if (failures > 0) {
      failures -= 1;
      throw Exception();
    }
    targetDirectory
        .childFile(gzippedTarFile.fileSystem.path.basenameWithoutExtension(gzippedTarFile.path))
        .createSync();
  }
}

/// A file system that emulates Windows by refusing to delete files that still
/// have an open [RandomAccessFile] handle.
class _OpenHandleTrackingFileSystem extends ForwardingFileSystem {
  _OpenHandleTrackingFileSystem(super.delegate);

  final openPaths = <String>{};

  @override
  File file(dynamic path) => _OpenHandleTrackingFile(this, delegate.file(path));
}

class _OpenHandleTrackingFile extends ForwardingFileSystemEntity<File, io.File>
    with ForwardingFile {
  _OpenHandleTrackingFile(this._fileSystem, this.delegate);

  final _OpenHandleTrackingFileSystem _fileSystem;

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
    final RandomAccessFile file = super.openSync(mode: mode);
    _fileSystem.openPaths.add(path);
    return _OpenHandleTrackingRandomAccessFile(file, () {
      _fileSystem.openPaths.remove(path);
    });
  }

  @override
  void deleteSync({bool recursive = false}) {
    if (_fileSystem.openPaths.contains(path)) {
      throw FileSystemException(
        'Cannot delete file',
        path,
        const OSError(
          'The process cannot access the file because it is being used by '
          'another process',
          32,
        ),
      );
    }
    super.deleteSync(recursive: recursive);
  }
}

class _OpenHandleTrackingRandomAccessFile with ForwardingRandomAccessFile {
  _OpenHandleTrackingRandomAccessFile(this.delegate, this._onClose);

  @override
  final RandomAccessFile delegate;

  final void Function() _onClose;

  @override
  void closeSync() {
    _onClose();
    super.closeSync();
  }
}
