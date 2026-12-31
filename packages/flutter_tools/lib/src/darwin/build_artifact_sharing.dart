// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:crypto/crypto.dart';
import 'package:process/process.dart';

import '../base/common.dart' show ToolExit;
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../convert.dart';

import 'build_artifact_lock.dart';

typedef _AcquireLock = Future<RandomAccessFile> Function(File file);

Future<File?> _compileHelper({
  required File script,
  required String flutterRoot,
  required ProcessManager processManager,
  required Logger logger,
  required _AcquireLock acquireLock,
}) async {
  final FileSystem fs = script.fileSystem;
  final Directory cache = fs.directory(fs.path.join(flutterRoot, 'bin', 'cache'));
  final hash = sha256.convert(script.readAsBytesSync()).toString();
  final File executable = cache.childFile('share-build-artifacts-$hash');
  if (fs.isLinkSync(executable.path)) {
    return null;
  }
  if (executable.existsSync()) {
    return executable;
  }

  final RandomAccessFile lock = await acquireLock(cache.childFile('share-build-artifacts.lock'));
  try {
    if (fs.isLinkSync(executable.path)) {
      return null;
    }
    if (executable.existsSync()) {
      return executable;
    }
    final Directory temp = cache.createTempSync('compile-');
    try {
      final File binary = temp.childFile('helper');
      final timer = Stopwatch()..start();
      final ProcessResult result = await processManager.run(<String>[
        '/usr/bin/xcrun',
        'swiftc',
        script.path,
        '-o',
        binary.path,
      ], workingDirectory: flutterRoot);
      logger.printTrace(
        'Build artifact helper compilation: ${timer.elapsedMilliseconds} ms, exit ${result.exitCode}.',
      );
      if (result.exitCode != 0) {
        return null;
      }
      return binary.renameSync(executable.path);
    } finally {
      temp.deleteSync(recursive: true);
    }
  } finally {
    lock.closeSync();
  }
}

enum SharingTarget { android, ios, macos }

// Only the just-completed build is writable. Keep up to eight recent paths per scope
// so rebuilding a project can still find a different reference after a clean.
Future<void> shareBuildArtifacts({
  required SharingTarget target,
  required Directory project,
  required String buildDirectory,
  required String flutterRoot,
  required Platform platform,
  required ProcessManager processManager,
  required Logger logger,
  _AcquireLock acquireLock = acquireArtifactLock,
}) async {
  final FileSystem fs = project.fileSystem;
  if (!platform.isMacOS || buildDirectory != 'build') {
    return;
  }
  final File helper = artifactScript(fs, flutterRoot);
  final Directory? index = artifactIndex(fs, platform.environment['HOME']);
  if (index == null) {
    return;
  }
  final Directory build = project.childDirectory(buildDirectory);
  final String subpath = switch (target) {
    SharingTarget.android => fs.path.joinAll(<String>[
      'app',
      'intermediates',
      'merged_native_libs',
      'debug',
      'mergeDebugNativeLibs',
      'out',
      'lib',
      'arm64-v8a',
    ]),
    SharingTarget.ios => fs.path.join('ios', 'Debug-iphoneos'),
    SharingTarget.macos => fs.path.join('macos', 'Build', 'Products', 'Debug'),
  };
  final Directory packages = build.childDirectory(target.name).childDirectory('SourcePackages');

  // These stamps only skip redundant work. A match never authorizes a
  // replacement. The native helper always compares the staged bytes.
  final List<String> files = switch (target) {
    SharingTarget.android => <String>['libflutter.so', 'libVkLayer_khronos_validation.so'],
    SharingTarget.ios => <String>[
      'Flutter.framework/Flutter',
      'App.framework/flutter_assets/isolate_snapshot_data',
    ],
    SharingTarget.macos => <String>[
      'FlutterMacOS.framework/Versions/A/FlutterMacOS',
      'App.framework/Versions/A/Resources/flutter_assets/isolate_snapshot_data',
    ],
  };

  Future<File?>? compiled;
  Future<void> share(String scope, Directory current, String marker, List<String> inputs) async {
    final Directory output = current.childDirectory(marker);
    if (!output.existsSync()) {
      return;
    }
    String stamp() {
      final values = <int>[];
      for (final file in inputs) {
        final String path = fs.path.join(output.path, file);
        final FileStat stat = fs.statSync(path);
        // Xcode changes ctime on otherwise identical iOS outputs. Watch
        // directory membership for replacements and mtime for content writes.
        final DateTime changed = scope == 'ios'
            ? fs.statSync(fs.path.dirname(path)).modified
            : stat.changed;
        values.addAll(<int>[
          stat.size,
          changed.microsecondsSinceEpoch,
          stat.modified.microsecondsSinceEpoch,
        ]);
      }
      return jsonEncode(values);
    }

    final File record = index.childFile('$scope.json');
    final String path = current.absolute.path;
    Map<String, String> readEntries() {
      final entries = <String, String>{};
      if (fs.isFileSync(record.path) &&
          !fs.isLinkSync(record.path) &&
          record.lengthSync() < 32768) {
        try {
          final Object? decoded = jsonDecode(record.readAsStringSync());
          if (decoded is Map<String, Object?>) {
            for (final MapEntry<String, Object?> item in decoded.entries.take(8)) {
              if (item.value is String &&
                  fs.path.isAbsolute(item.key) &&
                  !item.key.contains('\u0000')) {
                entries[item.key] = item.value! as String;
              }
            }
          }
        } on FormatException {
          // A corrupt cache can be replaced with just the current project.
        }
      }
      return entries;
    }

    final Map<String, String> entries = readEntries();
    if (entries.remove(path) == stamp()) {
      logger.printTrace('Build artifact sharing ($scope): unchanged.');
      return;
    }
    final String? source = entries.keys
        .where((String candidate) => fs.directory(candidate).childDirectory(marker).existsSync())
        .firstOrNull;
    var failed = false;
    if (source != null) {
      final File? executable = await (compiled ??= _compileHelper(
        script: helper,
        flutterRoot: flutterRoot,
        processManager: processManager,
        logger: logger,
        acquireLock: acquireLock,
      ));
      if (executable == null) {
        return;
      }
      final timer = Stopwatch()..start();
      final ProcessResult result = await processManager.run(<String>[
        executable.path,
        '--apply',
        '--$scope',
        source,
        path,
      ]);
      final int count = const LineSplitter()
          .convert(result.stdout as String)
          .where((String line) => line.startsWith('Cloned '))
          .length;
      logger.printTrace(
        'Build artifact sharing ($scope): $count files, ${timer.elapsedMilliseconds} ms, exit ${result.exitCode}.',
      );
      failed = result.exitCode != 0;
    }

    // Merge under a short lock. Cloning and compilation may take much
    // longer and must not serialize builds in unrelated projects.
    final RandomAccessFile lock = await acquireLock(index.childFile('$scope.lock'));
    try {
      final Map<String, String> latest = readEntries()..remove(path);
      if (failed && latest[source] == entries[source]) {
        latest.remove(source);
      }
      final Directory temp = index.createTempSync('update-');
      try {
        final File next = temp.childFile('paths.json');
        next.writeAsStringSync(
          jsonEncode(<String, String>{
            path: stamp(),
            ...Map<String, String>.fromEntries(latest.entries.take(7)),
          }),
        );
        next.renameSync(record.path);
      } finally {
        temp.deleteSync(recursive: true);
      }
    } finally {
      lock.closeSync();
    }
  }

  try {
    if (!helper.existsSync() || fs.isLinkSync(build.path)) {
      return;
    }
    await share(target.name, project, fs.path.join(buildDirectory, subpath), files);
    if (target != SharingTarget.android &&
        packages.childFile('workspace-state.json').existsSync() &&
        packages.childDirectory('artifacts').existsSync() &&
        packages
            .childDirectory('artifacts')
            .listSync(followLinks: false)
            .whereType<Directory>()
            .any((Directory d) => d.basename != 'extract')) {
      await share('swiftpm', packages, 'artifacts', const <String>['.', '../workspace-state.json']);
    }
  } on ToolExit {
    // The error-handling filesystem wraps some OS errors in ToolExit.
    logger.printTrace('Build artifact sharing unavailable.');
  } on FileSystemException {
    logger.printTrace('Build artifact sharing skipped due to a filesystem error.');
  } on ProcessException {
    logger.printTrace('Build artifact sharing unavailable.');
  } on FormatException {
    logger.printTrace('Build artifact sharing skipped due to invalid data.');
  }
}
