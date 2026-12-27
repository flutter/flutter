// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';

import '../base/common.dart' show ToolExit;
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../convert.dart';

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
}) async {
  final FileSystem fs = project.fileSystem;
  final String? home = platform.environment['HOME'];
  if (!platform.isMacOS || home == null || !fs.path.isAbsolute(home) || buildDirectory != 'build') {
    return;
  }
  final File helper = fs.file(
    fs.path.join(flutterRoot, 'packages', 'flutter_tools', 'bin', 'share_build_artifacts.swift'),
  );
  final Directory index = fs.directory(
    fs.path.join(home, 'Library', 'Caches', 'io.flutter.build-sharing'),
  );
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
    final entries = <String, String>{};
    if (fs.isFileSync(record.path) && !fs.isLinkSync(record.path) && record.lengthSync() < 32768) {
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
    if (entries.remove(path) == stamp()) {
      logger.printTrace('Build artifact sharing ($scope): unchanged.');
      return;
    }
    final String? source = entries.keys
        .where((String candidate) => fs.directory(candidate).childDirectory(marker).existsSync())
        .firstOrNull;
    if (source != null) {
      final timer = Stopwatch()..start();
      final ProcessResult result = await processManager.run(<String>[
        '/usr/bin/xcrun',
        'swift',
        helper.path,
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
      if (result.exitCode != 0) {
        // A stale peer must not prevent this completed project from serving
        // as a reference for the next build.
        entries.remove(source);
      }
    }

    // Concurrent builds may lose an index entry. Only the next opportunity
    // to share is affected, since no file data is stored here.
    index.createSync(recursive: true);
    final Directory temp = index.createTempSync('update-');
    try {
      final File next = temp.childFile('paths.json');
      next.writeAsStringSync(
        jsonEncode(<String, String>{
          path: stamp(),
          ...Map<String, String>.fromEntries(entries.entries.take(7)),
        }),
      );
      next.renameSync(record.path);
    } finally {
      temp.deleteSync(recursive: true);
    }
  }

  try {
    if (!helper.existsSync() || fs.isLinkSync(build.path) || fs.isLinkSync(index.path)) {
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
