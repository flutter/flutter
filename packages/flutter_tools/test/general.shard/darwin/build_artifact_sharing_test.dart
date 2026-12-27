// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/darwin/build_artifact_sharing.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';

void main() {
  const helper = '/sdk/packages/flutter_tools/bin/share_build_artifacts.swift';
  final binary = '/sdk/bin/cache/share-build-artifacts-${sha256.convert(<int>[])}';
  const index = '/user/Library/Caches/io.flutter.build-sharing';
  late MemoryFileSystem fs;
  late FakeProcessManager processes;
  late BufferLogger logger;

  setUp(() {
    fs = MemoryFileSystem.test();
    fs.file(helper).createSync(recursive: true);
    fs.file(binary).createSync(recursive: true);
    processes = FakeProcessManager.empty();
    logger = BufferLogger.test();
  });

  tearDown(() {
    expect(processes, hasNoRemainingExpectations);
  });

  Future<void> build(
    String project, {
    SharingTarget target = SharingTarget.ios,
    String os = 'macos',
    String directory = 'build',
    bool cannotLock = false,
    void Function(File)? onLock,
  }) {
    return shareBuildArtifacts(
      target: target,
      project: fs.directory(project),
      buildDirectory: directory,
      flutterRoot: '/sdk',
      platform: FakePlatform(operatingSystem: os, environment: <String, String>{'HOME': '/user'}),
      processManager: processes,
      logger: logger,
      acquireLock: (File file) async {
        if (cannotLock) {
          throw const FileSystemException();
        }
        file.parent.createSync(recursive: true);
        onLock?.call(file);
        return file.openSync(mode: FileMode.append);
      },
    );
  }

  FakeCommand clone(String mode, String source, String target, {int exitCode = 0}) {
    return FakeCommand(
      command: <String>[binary, '--apply', '--$mode', source, target],
      exitCode: exitCode,
    );
  }

  void ios(String project) {
    fs.directory('$project/build/ios/Debug-iphoneos').createSync(recursive: true);
  }

  FakeCommand compile({int exitCode = 0}) {
    return FakeCommand(
      command: <Pattern>[
        '/usr/bin/xcrun',
        'swiftc',
        helper,
        '-o',
        RegExp(r'^/sdk/bin/cache/compile-.+/helper$'),
      ],
      workingDirectory: '/sdk',
      exitCode: exitCode,
      onRun: (List<String> command) {
        fs.file(command.last).writeAsStringSync('compiled');
      },
    );
  }

  test('compiles once on first use and reuses the published executable', () async {
    fs.file(binary).deleteSync();
    ios('/a');
    ios('/b');
    ios('/c');
    await build('/a');
    expect(fs.file(binary).existsSync(), isFalse);
    processes.addCommands(<FakeCommand>[
      compile(),
      clone('ios', '/a', '/b'),
      clone('ios', '/b', '/c'),
    ]);
    await build('/b');
    await build('/c');
    expect(fs.file(binary).readAsStringSync(), 'compiled');
  });

  test('a compiler failure never publishes a partial executable and can retry', () async {
    fs.file(binary).deleteSync();
    ios('/a');
    ios('/b');
    await build('/a');
    processes.addCommand(compile(exitCode: 1));
    await build('/b');
    expect(fs.file(binary).existsSync(), isFalse);
    expect(fs.directory('/sdk/bin/cache').listSync().whereType<Directory>(), isEmpty);
    processes.addCommands(<FakeCommand>[compile(), clone('ios', '/a', '/b')]);
    await build('/b');
  });

  test('never executes a symlink in the SDK helper cache', () async {
    fs.file(binary).deleteSync();
    fs.link(binary).createSync(helper);
    ios('/a');
    ios('/b');
    await build('/a');
    await build('/b');
    expect(fs.link(binary).targetSync(), helper);
  });

  test('merges a concurrent publication even if the old reference failed', () async {
    ios('/a');
    ios('/b');
    await build('/a');
    final File record = fs.file('$index/ios.json');
    processes.addCommand(
      FakeCommand(
        command: clone('ios', '/a', '/b').command,
        exitCode: 1,
        onRun: (_) {
          record.writeAsStringSync('{"/c":"other","/a":"newer"}');
        },
      ),
    );
    await build('/b');
    final entries = jsonDecode(record.readAsStringSync()) as Map<String, Object?>;
    expect(entries.keys, orderedEquals(<String>['/b', '/c', '/a']));
    expect(entries['/a'], 'newer');
  });

  test('a missing index lock never permits an unlocked index write', () async {
    ios('/a');
    await build('/a', cannotLock: true);
    expect(fs.file('$index/ios.json').existsSync(), isFalse);
    expect(logger.traceText, contains('filesystem error'));
  });

  test('concurrent compilation rechecks the published file under lock', () async {
    fs.file(binary).deleteSync();
    ios('/a');
    ios('/b');
    await build('/a');
    processes.addCommand(clone('ios', '/a', '/b'));
    await build(
      '/b',
      onLock: (File file) {
        if (file.basename == 'share-build-artifacts.lock') {
          fs.file(binary).writeAsStringSync('peer');
        }
      },
    );
    expect(fs.file(binary).readAsStringSync(), 'peer');
  });

  test('only an eligible local output can become a reference', () async {
    ios('/a');
    await build('/a', os: 'linux');
    await build('/a', directory: 'custom');
    await build('/missing');
    fs.link('/linked/build').createSync('/a/build', recursive: true);
    await build('/linked');
    fs.file(helper).deleteSync();
    await build('/a');
    expect(fs.directory(index).existsSync(), isFalse);
  });

  test('the current project is always the destination and a missing peer is skipped', () async {
    ios('/a');
    ios('/b');
    await build('/a');
    await build('/a');
    processes.addCommand(clone('ios', '/a', '/b'));
    await build('/b');
    fs.directory('/a/build').deleteSync(recursive: true);
    await build('/b');
  });

  test('shares extracted binaries separately, across Apple platforms', () async {
    ios('/a');
    fs.directory('/b/build/macos/Build/Products/Debug').createSync(recursive: true);
    const a = '/a/build/ios/SourcePackages';
    const b = '/b/build/macos/SourcePackages';
    for (final root in <String>[a, b]) {
      fs.directory('$root/artifacts/probe').createSync(recursive: true);
      fs.file('$root/workspace-state.json').createSync();
    }
    await build('/a');
    processes.addCommand(clone('swiftpm', a, b));
    await build('/b', target: SharingTarget.macos);
  });

  test('x64-only builds do not prevent ARM64 sharing after a helper failure', () async {
    const SharingTarget target = SharingTarget.android;
    const merged = 'build/app/intermediates/merged_native_libs/debug/mergeDebugNativeLibs/out/lib';
    fs.directory('/x64/$merged/x86_64').createSync(recursive: true);
    for (final root in <String>['/a', '/b', '/c']) {
      fs.directory('$root/$merged/arm64-v8a').createSync(recursive: true);
    }
    await build('/x64', target: target);
    await build('/a', target: target);
    processes.addCommand(clone('android', '/a', '/b', exitCode: 1));
    await build('/b', target: target);
    processes.addCommand(clone('android', '/b', '/c'));
    await build('/c', target: target);
    expect(logger.errorText, isEmpty);
  });

  test('missing Swift executable is non-fatal', () async {
    ios('/a');
    ios('/b');
    await build('/a');
    processes.addCommand(
      FakeCommand(
        command: clone('ios', '/a', '/b').command,
        exception: const ProcessException('xcrun', <String>[]),
      ),
    );
    await build('/b');
    expect(logger.traceText, contains('unavailable'));
  });

  test('unchanged outputs bypass Swift and changed files are reconsidered', () async {
    ios('/a');
    ios('/b');
    final File engine = fs.file('/b/build/ios/Debug-iphoneos/Flutter.framework/Flutter')
      ..createSync(recursive: true)
      ..writeAsStringSync('engine');
    await build('/a');
    processes.addCommand(clone('ios', '/a', '/b'));
    await build('/b');
    await build('/b');
    expect(logger.traceText, contains('unchanged'));
    engine.writeAsStringSync('updated engine');
    processes.addCommand(clone('ios', '/a', '/b'));
    await build('/b');
  });

  test('ignores a damaged index and recovers on the next project', () async {
    ios('/a');
    ios('/b');
    fs.file('$index/ios.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('incomplete');
    await build('/a');
    processes.addCommand(clone('ios', '/a', '/b'));
    await build('/b');
  });

  test('ignores a symlinked index and never writes to the link target', () async {
    ios('/a');
    fs.directory('/external').createSync();
    fs.link(index).createSync('/external', recursive: true);
    await build('/a');
    expect(fs.directory('/external').listSync(), isEmpty);
  });

  test('a removed reference is skipped when outputs are regenerated', () async {
    ios('/a');
    ios('/b');
    ios('/c');
    await build('/a');
    processes.addCommand(clone('ios', '/a', '/b'));
    await build('/b');
    fs.directory('/b').deleteSync(recursive: true);
    processes.addCommand(clone('ios', '/a', '/c'));
    await build('/c');
  });
}
