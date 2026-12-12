// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';
import 'package:watcher/watcher.dart';

import '../artifacts.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../context/tool_context.dart';
import '../dart/analysis.dart';
import '../project.dart';
import 'analytics.dart';
import 'dtd_services.dart';
import 'dtd_types.dart';
import 'utils.dart';

typedef WatcherBuilder = Watcher Function(String path);

Watcher _defaultWatcherBuilder(String path) {
  return Watcher(path);
}

class LspPreviewDetector {
  LspPreviewDetector({
    required this.dtd,
    required this.onChangeDetected,
    required this.onPubspecChangeDetected,
    required this.previewAnalytics,
    required this.project,
    required this.suppressAnalytics,
    required this.toolContext,
    this.analysisServerFactory,
    this.onNonDartFileChangeDetected,
    @visibleForTesting this.watcherBuilder = _defaultWatcherBuilder,
  }) : projectRoot = resolveDirectoryLinks(project.directory);

  final ToolContext toolContext;
  final WidgetPreviewAnalytics previewAnalytics;
  final FlutterProject project;
  final Directory projectRoot;
  final void Function(FlutterWidgetPreviews) onChangeDetected;
  final void Function(String path) onPubspecChangeDetected;
  final void Function(String path)? onNonDartFileChangeDetected;
  final WatcherBuilder watcherBuilder;
  final WidgetPreviewDtdServices dtd;
  final bool suppressAnalytics;
  final Future<AnalysisServer> Function()? analysisServerFactory;

  Artifacts get artifacts => toolContext.artifacts;
  FileSystem get fs => toolContext.fs;
  Logger get logger => toolContext.logger;
  Platform get platform => toolContext.platform;
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;

  AnalysisServer? get analysisServer => _analysisServer;
  AnalysisServer? _analysisServer;

  @visibleForTesting
  static const kDirectoryWatcherClosedUnexpectedlyPrefix = 'Directory watcher closed unexpectedly';
  @visibleForTesting
  static const kWindowsFileWatcherRestartedMessage =
      'WindowsDirectoryWatcher has closed and been restarted.';
  StreamSubscription<WatchEvent>? _fileWatcher;
  @visibleForTesting
  final mutex = PreviewDetectorMutex();

  late final _ephemeralDirectoryPaths = <String>{
    for (final Directory dir in project.ephemeralDirectories) ...<String>[
      dir.path,
      resolveDirectoryLinks(dir).path,
    ],
  };

  var _disposed = false;
  bool _initialized = false;
  var _analysisServerExited = false;
  int? _analysisServerExitCode;
  final _abortController = StreamController<void>.broadcast();

  bool get _shouldAbort => _disposed || shutdownHooks.isShuttingDown || _analysisServerExited;

  /// Starts listening for changes to Dart sources under [projectRoot].
  Future<void> initialize() async {
    return mutex.runGuarded(() async {
      if (_initialized) {
        return;
      }
      _initialized = true;
      final Watcher watcher = watcherBuilder(projectRoot.path);
      _fileWatcher = watcher.events.listen(
        (WatchEvent event) {
          _onFileSystemEvent(event);
        },
        onError: (Object e, StackTrace st) {
          if (platform.isWindows &&
              e is FileSystemException &&
              e.message.startsWith(kDirectoryWatcherClosedUnexpectedlyPrefix)) {
            // The Windows directory watcher sometimes decides to shutdown on its own. It's
            // automatically restarted by package:watcher, but we need to handle this exception.
            // See https://github.com/dart-lang/tools/issues/1713 for details.
            logger.printTrace(kWindowsFileWatcherRestartedMessage);
            return;
          }
          Error.throwWithStackTrace(e, st);
        },
      );

      // Wait for file watcher to finish initializing, otherwise we might miss changes and cause
      // tests to flake.
      await watcher.ready;

      // Ensure the project's manifest is up to date, just in case an update was made before the
      // file watcher finished initializing.
      project.reloadManifest(logger: logger, fs: fs);

      if (dtd.dtdUri == null) {
        logger.printStatus('Launching analysis server...');
        _analysisServer = analysisServerFactory != null
            ? await analysisServerFactory!()
            : await launchAnalysisServer();
        await _analysisServer!.start();
        _watchAnalysisServerExit(_analysisServer!);

        logger.printTrace('Launching a fresh DTD instance...');
        await dtd.launchAndConnect(analysisServer: _analysisServer!);
      }
    });
  }

  Future<AnalysisServer> launchAnalysisServer() async {
    final String? protocolTrafficLog = platform.environment['FLUTTER_LSP_TRAFFIC_LOG'];
    if (protocolTrafficLog != null) {
      logger.printTrace('LSP Traffic Log path from env: $protocolTrafficLog');
    }
    final analysisServer = AnalysisServer(
      artifacts.getArtifactPath(Artifact.engineDartSdkPath),
      [projectRoot.path],
      suppressAnalytics: suppressAnalytics,
      toolContext: toolContext,
      protocolTrafficLog: protocolTrafficLog,
    );
    return analysisServer;
  }

  void _watchAnalysisServerExit(AnalysisServer server) {
    unawaited(
      server.onExit.then<void>(
        (int? exitCode) {
          if (_disposed || _analysisServer != server) {
            return;
          }
          _analysisServerExited = true;
          _analysisServerExitCode = exitCode;
          _signalAbort();
        },
        onError: (Object _, StackTrace _) {
          if (_disposed || _analysisServer != server) {
            return;
          }
          _analysisServerExited = true;
          _signalAbort();
        },
      ),
    );
  }

  void _signalAbort() {
    if (!_abortController.isClosed) {
      _abortController.add(null);
    }
  }

  Future<T?> _awaitUnlessAborted<T>(Future<T> future) async {
    if (_shouldAbort) {
      unawaited(future.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
      return null;
    }

    final completer = Completer<T?>();
    final StreamSubscription<void> subscription = _abortController.stream.listen((_) {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    unawaited(
      future.then<void>(
        (T value) {
          if (!completer.isCompleted) {
            completer.complete(value);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      ),
    );
    try {
      return await completer.future;
    } finally {
      await subscription.cancel();
    }
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    // Release any pending reload before waiting for the mutex it holds.
    _signalAbort();
    await mutex.runGuarded(() async {
      await _fileWatcher?.cancel();
      _fileWatcher = null;
      final AnalysisServer? server = _analysisServer;
      _analysisServer = null;
      await server?.dispose();
      await _abortController.close();
    });
  }

  Future<void> _onFileSystemEvent(WatchEvent event) async {
    // Serialize file system events so concurrent updates do not race with
    // preview reload requests or detector shutdown.
    await mutex.runGuarded(() async {
      if (_disposed || shutdownHooks.isShuttingDown) {
        return;
      }
      final String eventPath = event.path;
      // Ignore any files under .dart_tool, .widget_preview, or ephemeral directories created by
      // the tool (e.g., build/, plugin directories, etc.).
      if (eventPath.doesContainDartTool ||
          eventPath.doesContainWidgetPreview ||
          _ephemeralDirectoryPaths.any(eventPath.contains)) {
        return;
      }
      await _fileAddedOrUpdated(filePath: eventPath);
    });
  }

  /// Returns a [Future] that completes when the analysis server has completed
  /// any in-progress initialization or analysis.
  Future<void> waitForAnalysis() async {
    if (_analysisServer != null) {
      await _analysisServer!.waitForAnalysis();
    } else {
      await dtd.waitForAnalysis();
    }
  }

  void _warnAboutAnalysisServerExit() {
    logger.printWarning(
      'The analysis server exited unexpectedly (exit code: $_analysisServerExitCode). '
      'Live preview updates are paused.',
    );
  }

  Future<void> _fileAddedOrUpdated({required String filePath}) async {
    if (filePath.isPubspec) {
      if (project.isPubspecForProject(filePath)) {
        onPubspecChangeDetected(filePath);
      }
      return;
    }
    if (!filePath.isDartFile) {
      onNonDartFileChangeDetected?.call(filePath);
      return;
    }
    if (_analysisServerExited) {
      _warnAboutAnalysisServerExit();
      return;
    }
    previewAnalytics.startPreviewReloadStopwatch();
    FlutterWidgetPreviews? result;
    try {
      await _awaitUnlessAborted<void>(waitForAnalysis());
      var retries = 5;
      while (retries > 0) {
        if (_shouldAbort) {
          break;
        }
        try {
          result = await _awaitUnlessAborted(dtd.getFlutterWidgetPreviews());
          break;
        } on Object catch (e) {
          if (_disposed || shutdownHooks.isShuttingDown) {
            logger.printTrace('Failed to get widget previews during shutdown: $e');
            break;
          }
          if (_analysisServerExited) {
            break;
          }
          retries--;
          if (retries == 0) {
            rethrow;
          }
          logger.printTrace(
            'Failed to get widget previews, retrying in 200ms... ($retries retries left). Error: $e',
          );
          await _awaitUnlessAborted<void>(Future<void>.delayed(const Duration(milliseconds: 200)));
        }
      }
    } on Object catch (e) {
      previewAnalytics.resetPreviewReloadStopwatch();
      if (_disposed || shutdownHooks.isShuttingDown) {
        logger.printTrace('Failed to get widget previews during shutdown: $e');
      } else if (_analysisServerExited) {
        _warnAboutAnalysisServerExit();
      } else if (e is StateError || e is Exception) {
        logger.printWarning(
          'Lost connection to the Dart Tooling Daemon (DTD). '
          'Live preview updates are paused. Details: $e',
        );
      } else {
        rethrow;
      }
      return;
    }
    if (result != null && !_shouldAbort) {
      onChangeDetected(result);
      previewAnalytics.reportPreviewReloadTiming();
    } else {
      previewAnalytics.resetPreviewReloadStopwatch();
      if (_analysisServerExited && !_disposed && !shutdownHooks.isShuttingDown) {
        _warnAboutAnalysisServerExit();
      }
    }
  }
}
