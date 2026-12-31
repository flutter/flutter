// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:crypto/crypto.dart';

import '../base/common.dart';
import '../base/file_system.dart';
import '../convert.dart';
import '../project.dart';
import '../runner/flutter_command.dart';

File artifactScript(FileSystem fs, String flutterRoot) => fs.file(
  fs.path.join(flutterRoot, 'packages', 'flutter_tools', 'bin', 'share_build_artifacts.swift'),
);

Directory? artifactIndex(FileSystem fs, String? home) {
  if (home == null || !fs.path.isAbsolute(home)) {
    return null;
  }
  final Directory index = fs.directory(
    fs.path.join(home, 'Library', 'Caches', 'io.flutter.build-sharing'),
  );
  return fs.isLinkSync(index.path) ? null : index;
}

RandomAccessFile _openLock(File file) {
  if (file.fileSystem.isLinkSync(file.path)) {
    throw FileSystemException('Refusing to lock a symbolic link', file.path);
  }
  file.parent.createSync(recursive: true);
  return file.openSync(mode: FileMode.append);
}

// Lock a stable sibling, never an index or artifact replaced by rename.
Future<RandomAccessFile> acquireArtifactLock(File file) async {
  final RandomAccessFile handle = _openLock(file);
  var acquired = false;
  try {
    await handle.lock(FileLock.blockingExclusive, 0, 1);
    acquired = true;
    return handle;
  } finally {
    if (!acquired) {
      handle.closeSync();
    }
  }
}

File? projectLockFile(FlutterCommandContext context, Directory project) {
  if (!context.platform.isMacOS) {
    return null;
  }
  final Directory? index = artifactIndex(context.fs, context.platform.environment['HOME']);
  if (index == null || !artifactScript(context.fs, context.cache.flutterRoot).existsSync()) {
    return null;
  }
  // flutter clean removes both build and .dart_tool. A lock there would
  // be unlinked while a queued process still holds the old descriptor.
  final String path = project.resolveSymbolicLinksSync();
  return index.childFile('${sha256.convert(utf8.encode(path))}.lock');
}

// Byte zero serializes builds and clean. Resident builds hold a shared lock
// on byte one, so a long-lived session inhibits only the replacement step.
mixin BuildArtifactLock<C extends FlutterCommandContext> on FlutterCommand<C> {
  RandomAccessFile? _lock;

  bool get isResidentBuild => name == 'run' || name == 'drive';

  bool tryLockForSharing() {
    final RandomAccessFile? lock = _lock;
    if (lock == null) {
      return false;
    }
    try {
      lock.lockSync(FileLock.exclusive, 1, 2);
      return true;
    } on FileSystemException {
      context.logger.printTrace('Skipping artifact sharing while the project is in use.');
      return false;
    }
  }

  @override
  Future<void> afterCacheUpdateInsideLock(FlutterProject project) async {
    final bool resident = isResidentBuild;
    if (resident ||
        const <String>{
          'apk',
          'appbundle',
          'aar',
          'ios',
          'ipa',
          'ios-framework',
          'macos',
          'macos-framework',
        }.contains(name)) {
      try {
        final File? file = projectLockFile(context, project.directory);
        if (file != null) {
          final RandomAccessFile lock = _lock = _openLock(file);
          final start = resident ? 1 : 0;
          try {
            lock.lockSync(resident ? FileLock.shared : FileLock.exclusive, start, start + 1);
          } on FileSystemException {
            // The current owner may need the SDK startup lock for a
            // nested flutter assemble. Never wait while holding it.
            if (context.platform.environment['FLUTTER_ALREADY_LOCKED'] == 'true') {
              rethrow;
            }
            context.logger.printTrace('Waiting for another build of this project.');
            context.cache.releaseLock();
            await lock.lock(
              resident ? FileLock.blockingShared : FileLock.blockingExclusive,
              start,
              start + 1,
            );
            await context.cache.lock();
          }
        }
      } on FileSystemException catch (error) {
        throwToolExit('Could not lock the build directory: $error');
      }
    }
    // Pub and platform regeneration may already rewrite inputs.
    await super.afterCacheUpdateInsideLock(project);
  }

  @override
  Future<FlutterCommandResult> verifyThenRunCommand(String? commandPath) async {
    try {
      return await super.verifyThenRunCommand(commandPath);
    } finally {
      _lock?.closeSync();
      _lock = null;
    }
  }
}
