// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:collection';

import 'package:glob/glob.dart';

import '../artifacts.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../context/tool_context.dart';
import '../dart/analysis.dart';
import '../flutter_manifest.dart';
import '../project.dart';
import '../runner/flutter_command.dart';

/// Shared CLI options and command names for widget preview subcommands.
abstract final class WidgetPreviewOptions {
  static const kBuildHooks = 'build-hooks';
  static const kCommandName = 'widget-preview';
  static const kDtdUrl = 'dtd-url';
  static const kHeadless = 'headless';
  static const kIdleTimeout = 'idle-timeout';
  static const kStart = 'start';
  static const buildHooksOption = FlagOptionDescriptor(
    name: kBuildHooks,
    defaultsTo: true,
    help: 'Whether to run Dart build hooks when building the widget preview scaffold.',
    verboseOnly: true,
  );
}

/// Resolves symbolic links in [directory] and returns an absolute [Directory],
/// falling back to [Directory.absolute] if link resolution fails.
Directory resolveDirectoryLinks(Directory directory) {
  try {
    return directory.fileSystem.directory(directory.resolveSymbolicLinksSync()).absolute;
  } on FileSystemException {
    return directory.absolute;
  }
}

/// Creates an [AnalysisServer] configured for widget preview detection under
/// [projectRootPath], honoring the `FLUTTER_LSP_TRAFFIC_LOG` environment
/// variable.
AnalysisServer createWidgetPreviewAnalysisServer({
  required String projectRootPath,
  required bool suppressAnalytics,
  required ToolContext toolContext,
}) {
  final ToolContext(:Artifacts artifacts, :Logger logger, :Platform platform) = toolContext;
  final String? protocolTrafficLog = platform.environment['FLUTTER_LSP_TRAFFIC_LOG'];
  if (protocolTrafficLog != null) {
    logger.printTrace('LSP Traffic Log path from env: $protocolTrafficLog');
  }
  return AnalysisServer(
    artifacts.getArtifactPath(Artifact.engineDartSdkPath),
    <String>[projectRootPath],
    suppressAnalytics: suppressAnalytics,
    toolContext: toolContext,
    protocolTrafficLog: protocolTrafficLog,
  );
}

/// Convenience getters for examining [String] paths.
extension StringExtension on String {
  static final RegExp _pathSeparator = RegExp(r'[/\\]');

  bool get isDartFile => endsWith('.dart');
  bool get isPubspec => endsWith('pubspec.yaml');
  bool get doesContainDartTool => contains('.dart_tool');
  bool get doesContainWidgetPreview => split(_pathSeparator).contains('.widget_preview');
}

/// Used to protect global state accessed in blocks containing calls to
/// asynchronous methods.
///
/// Originally from DDS:
/// https://github.com/dart-lang/sdk/blob/3fe58da3cfe2c03fb9ee691a7a4709082fad3e73/pkg/dds/lib/src/utils/mutex.dart
class PreviewDetectorMutex {
  /// Executes a block of code containing asynchronous calls atomically.
  ///
  /// If no other asynchronous context is currently executing within
  /// [criticalSection], it will immediately be called. Otherwise, the
  /// caller will be suspended and entered into a queue to be resumed once the
  /// lock is released.
  Future<T> runGuarded<T>(FutureOr<T> Function() criticalSection) async {
    try {
      await _acquireLock();
      return await criticalSection();
    } finally {
      _releaseLock();
    }
  }

  Future<void> _acquireLock() async {
    if (!_locked) {
      _locked = true;
      return;
    }

    final request = Completer<void>();
    _outstandingRequests.add(request);
    await request.future;
  }

  void _releaseLock() {
    if (_outstandingRequests.isNotEmpty) {
      final Completer<void> request = _outstandingRequests.removeFirst();
      request.complete();
      return;
    }
    // Only release the lock if no other requests are pending to prevent races
    // between the next request from the queue to be handled and incoming
    // requests.
    _locked = false;
  }

  /// Returns true if the lock is currently held.
  ///
  /// WARNING: this should only be used for assertions in functions that expect
  /// the mutex to already be held.
  bool get isLocked => _locked;

  var _locked = false;
  final _outstandingRequests = Queue<Completer<void>>();
}

/// Convenience extensions for examining [FlutterProject] in widget preview context.
extension FlutterProjectPreviewExtension on FlutterProject {
  /// Returns whether [pubspecPath] corresponds to the `pubspec.yaml` of this
  /// project or one of its workspace projects (including glob-matched entries).
  bool isPubspecForProject(String pubspecPath) {
    final FileSystem fs = directory.fileSystem;
    final String resolvedPubspecPath = resolveSymlinksAndCanonicalize(fs, pubspecPath);
    if (resolvedPubspecPath == resolveSymlinksAndCanonicalize(fs, pubspecFile.path)) {
      return true;
    }
    if (fs.path.basename(resolvedPubspecPath) != 'pubspec.yaml') {
      return false;
    }

    final String resolvedRootDir = resolveSymlinksAndCanonicalize(fs, directory.path);
    final String candidateDir = fs.path.dirname(resolvedPubspecPath);
    if (!fs.path.isWithin(resolvedRootDir, candidateDir)) {
      return false;
    }

    final String relativeDir = fs.path.relative(candidateDir, from: resolvedRootDir);
    final bool hasIgnoredSegment = fs.path
        .split(relativeDir)
        .any((String segment) => segment.startsWith('.') || segment == 'build');
    if (hasIgnoredSegment) {
      return false;
    }

    return _workspacePatterns(fs).any((String pattern) {
      final String normalized = fs.path
          .normalize(pattern.replaceAll(r'\', '/'))
          .replaceAll(r'\', '/');
      return normalized != '.' && Glob(normalized, context: fs.path).matches(relativeDir);
    });
  }

  List<String> _workspacePatterns(FileSystem fs) {
    if (!pubspecFile.existsSync()) {
      return manifest.workspace;
    }
    try {
      return FlutterManifest.createFromPath(
            pubspecFile.path,
            fileSystem: fs,
            logger: BufferLogger.test(),
          )?.workspace ??
          manifest.workspace;
    } on FormatException {
      return manifest.workspace;
    } on FileSystemException {
      return manifest.workspace;
    }
  }
}

/// Resolves symlinks for [rawPath] (walking up to the nearest existing ancestor
/// if [rawPath] does not exist on disk) before canonicalizing.
String resolveSymlinksAndCanonicalize(FileSystem fs, String rawPath) {
  String current = fs.path.canonicalize(rawPath);
  final trailingSegments = <String>[];
  while (true) {
    if (fs.typeSync(current) != FileSystemEntityType.notFound) {
      try {
        final String resolved = fs.directory(current).resolveSymbolicLinksSync();
        if (trailingSegments.isEmpty) {
          return fs.path.canonicalize(resolved);
        }
        return fs.path.canonicalize(
          fs.path.joinAll(<String>[resolved, ...trailingSegments.reversed]),
        );
      } on FileSystemException {
        break;
      }
    }
    final String parent = fs.path.dirname(current);
    if (parent == current) {
      break;
    }
    trailingSegments.add(fs.path.basename(current));
    current = parent;
  }
  return fs.path.canonicalize(rawPath);
}
