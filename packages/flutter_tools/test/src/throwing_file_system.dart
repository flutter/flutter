// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io; // flutter_ignore: dart_io_import;

import 'package:flutter_tools/src/base/file_system.dart';

/// A [ForwardingFileSystem] that injects [FileSystemException]s (or simulated
/// `typeSync` `notFound` / `readByteSync` failures) for specific paths.
final class ThrowingFileSystem extends ForwardingFileSystem {
  ThrowingFileSystem(
    super.delegate, {
    this.throwOnExists = const <String>{},
    this.throwOnOpen = const <String>{},
    this.throwOnReadByte = const <String>{},
    this.throwOnList = const <String>{},
    this.throwOnResolveLinks = const <String>{},
    this.reportTypeNotFound = const <String>{},
    this.errorMessage = 'Permission denied',
  });

  final Set<String> throwOnExists;
  final Set<String> throwOnOpen;
  final Set<String> throwOnReadByte;
  final Set<String> throwOnList;
  final Set<String> throwOnResolveLinks;
  final Set<String> reportTypeNotFound;
  final String errorMessage;

  /// Number of `RandomAccessFile.closeSync()` calls on files opened via
  /// [throwOnReadByte].
  int closedReadByteHandles = 0;

  @override
  FileSystemEntityType typeSync(String path, {bool followLinks = true}) {
    if (reportTypeNotFound.contains(path)) {
      return FileSystemEntityType.notFound;
    }
    return super.typeSync(path, followLinks: followLinks);
  }

  @override
  File file(dynamic path) => _ThrowingFile(this, delegate.file(path));

  @override
  Directory directory(dynamic path) => _ThrowingDirectory(this, delegate.directory(path));
}

final class _ThrowingFile extends ForwardingFileSystemEntity<File, io.File> with ForwardingFile {
  _ThrowingFile(this._fs, this.delegate);

  final ThrowingFileSystem _fs;

  @override
  final io.File delegate;

  @override
  FileSystem get fileSystem => _fs;

  @override
  File wrapFile(io.File delegate) => _fs.file(delegate.path);

  @override
  Directory wrapDirectory(io.Directory delegate) => _fs.directory(delegate.path);

  @override
  Link wrapLink(io.Link delegate) => _fs.link(delegate.path);

  @override
  bool existsSync() {
    if (_fs.throwOnExists.contains(path)) {
      throw FileSystemException('Cannot stat file', path, OSError(_fs.errorMessage, 13));
    }
    return super.existsSync();
  }

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    if (_fs.throwOnOpen.contains(path)) {
      throw FileSystemException('Cannot open file', path, OSError(_fs.errorMessage, 13));
    }
    final RandomAccessFile handle = super.openSync(mode: mode);
    if (_fs.throwOnReadByte.contains(path)) {
      return _ThrowingReadByteHandle(_fs, handle, path);
    }
    return handle;
  }

  @override
  String resolveSymbolicLinksSync() {
    if (_fs.throwOnResolveLinks.contains(path)) {
      throw FileSystemException('Broken link', path, OSError(_fs.errorMessage, 2));
    }
    return super.resolveSymbolicLinksSync();
  }
}

final class _ThrowingReadByteHandle implements RandomAccessFile {
  _ThrowingReadByteHandle(this._fs, this._delegate, this._path);

  final ThrowingFileSystem _fs;
  final RandomAccessFile _delegate;
  final String _path;

  @override
  int readByteSync() {
    throw FileSystemException('Cannot read file', _path, OSError(_fs.errorMessage, 5));
  }

  @override
  void closeSync() {
    _fs.closedReadByteHandles++;
    _delegate.closeSync();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _ThrowingDirectory extends ForwardingFileSystemEntity<Directory, io.Directory>
    with ForwardingDirectory {
  _ThrowingDirectory(this._fs, this.delegate);

  final ThrowingFileSystem _fs;

  @override
  final io.Directory delegate;

  @override
  FileSystem get fileSystem => _fs;

  @override
  File wrapFile(io.File delegate) => _fs.file(delegate.path);

  @override
  Directory wrapDirectory(io.Directory delegate) => _fs.directory(delegate.path);

  @override
  Link wrapLink(io.Link delegate) => _fs.link(delegate.path);

  @override
  Directory childDirectory(String basename) => _fs.directory(_fs.path.join(path, basename));

  @override
  File childFile(String basename) => _fs.file(_fs.path.join(path, basename));

  @override
  Link childLink(String basename) => _fs.link(_fs.path.join(path, basename));

  @override
  bool existsSync() {
    if (_fs.throwOnExists.contains(path)) {
      throw FileSystemException('Cannot stat directory', path, OSError(_fs.errorMessage, 13));
    }
    return super.existsSync();
  }

  @override
  List<FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) {
    if (_fs.throwOnList.contains(path)) {
      throw FileSystemException('Directory listing failed', path, OSError(_fs.errorMessage, 13));
    }
    return super.listSync(recursive: recursive, followLinks: followLinks);
  }

  @override
  String resolveSymbolicLinksSync() {
    if (_fs.throwOnResolveLinks.contains(path)) {
      throw FileSystemException('Cannot resolve directory', path, OSError(_fs.errorMessage, 2));
    }
    return super.resolveSymbolicLinksSync();
  }
}
