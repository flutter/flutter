// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/darwin/build_artifact_lock.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:test/fake.dart';

import '../src/common.dart';
import '../src/fakes.dart' show FakeCache;
import 'test_utils.dart';

void main() {
  if (!platform.isMacOS) {
    return;
  }
  late Directory root;
  late _Context context;
  late _Project project;
  late File file;
  late File script;

  setUp(() {
    root = createResolvedTempDirectorySync('build_lock.');
    context = _Context(root);
    project = _Project(root.childDirectory('project')..createSync());
    artifactScript(fileSystem, root.path).createSync(recursive: true);
    file = projectLockFile(context, project.directory)!;
    file.createSync(recursive: true);
    // macOS advisory locks are process-wide. A second isolate cannot
    // reproduce contention, so use a separate process and a handshake.
    script = root.childFile('hold.dart')
      ..writeAsStringSync(r'''
import 'dart:io';
void main(List<String> args) {
  final file = File(args.first).openSync(mode: FileMode.append);
  final start = int.parse(args.last);
  file.lockSync(start == 0 ? FileLock.exclusive : FileLock.shared, start, start + 1);
  stdout.writeln('locked');
  stdin.readLineSync();
  file.closeSync();
}
''');
  });

  tearDown(() {
    root.deleteSync(recursive: true);
  });

  Future<Process> hold(int start) async {
    final Process process = await processManager.start(<String>[
      fileSystem.path.join(getFlutterRoot(), 'bin', 'cache', 'dart-sdk', 'bin', 'dart'),
      script.path,
      file.path,
      '$start',
    ]);
    addTearDown(() {
      process.kill();
    });
    expect(
      await process.stdout.transform(utf8.decoder).transform(const LineSplitter()).first,
      'locked',
    );
    return process;
  }

  test('waits before pub, releases the SDK lock and leaves other worktrees free', () async {
    final Process owner = await hold(0);
    final command = _Build(context, project);
    final Future<FlutterCommandResult> complete = command.verifyThenRunCommand('apk');
    await context.cache.released.future;
    expect(command.prepared, isFalse);
    final other = _Project(root.childDirectory('worktree')..createSync());
    final peer = _Build(context, other);
    await peer.verifyThenRunCommand('apk');
    expect(peer.shared, isTrue);
    owner.stdin.writeln();
    expect(await owner.exitCode, 0);
    await complete;
    expect(context.cache.reacquired, isTrue);
    expect(command.prepared, isTrue);
    expect(command.shared, isTrue);
  });

  test('an active run inhibits sharing and process exit releases the lock', () async {
    final Process owner = await hold(1);
    final command = _Build(context, project);
    await command.verifyThenRunCommand('apk');
    expect(command.prepared, isTrue);
    expect(command.shared, isFalse);
    owner.kill();
    await owner.exitCode;
    await command.verifyThenRunCommand('apk');
    expect(command.shared, isTrue);
  });

  test('clean waits for a build even if the output directories disappear', () async {
    final Process owner = await hold(0);
    final Future<RandomAccessFile> clean = acquireArtifactLock(file);
    final waiter = Completer<void>();
    unawaited(clean.whenComplete(waiter.complete));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(waiter.isCompleted, isFalse);
    project.directory.childDirectory('.dart_tool')
      ..createSync()
      ..deleteSync();
    expect(projectLockFile(context, project.directory)!.path, file.path);
    owner.stdin.writeln();
    expect(await owner.exitCode, 0);
    (await clean).closeSync();
  });

  test('a failed command releases its project lock', () async {
    final command = _Build(context, project)..fail = true;
    await expectLater(command.verifyThenRunCommand('apk'), throwsStateError);
    final Process owner = await hold(0);
    owner.stdin.writeln();
    expect(await owner.exitCode, 0);
  });
}

class _Project extends Fake implements FlutterProject {
  _Project(this.directory);

  @override
  final Directory directory;
}

class _Cache extends FakeCache {
  final released = Completer<void>();
  bool reacquired = false;

  @override
  void releaseLock() => released.complete();

  @override
  Future<void> lock() async {
    reacquired = true;
  }
}

class _Context extends Fake implements FlutterCommandContext {
  _Context(Directory root)
    : platform = FakePlatform(
        operatingSystem: 'macos',
        environment: <String, String>{'HOME': root.path},
      ) {
    cache.flutterRoot = root.path;
  }

  @override
  final _Cache cache = _Cache();

  @override
  final Platform platform;

  @override
  final FileSystem fs = fileSystem;

  @override
  final Logger logger = BufferLogger.test();
}

abstract class _Command extends Fake implements FlutterCommand<FlutterCommandContext> {
  _Command(this.context, this.project);

  @override
  final FlutterCommandContext context;
  @override
  final FlutterProject project;
  @override
  final name = 'apk';
  bool prepared = false;
  bool shared = false;
  bool fail = false;

  bool tryLockForSharing();

  @override
  Future<void> afterCacheUpdateInsideLock(FlutterProject project) async {
    prepared = true;
  }

  @override
  Future<FlutterCommandResult> verifyThenRunCommand(String? commandPath) async {
    await afterCacheUpdateInsideLock(project);
    if (fail) {
      throw StateError('build failed');
    }
    shared = tryLockForSharing();
    return FlutterCommandResult.success();
  }
}

class _Build extends _Command with BuildArtifactLock<FlutterCommandContext> {
  _Build(super.context, super.project);
}
