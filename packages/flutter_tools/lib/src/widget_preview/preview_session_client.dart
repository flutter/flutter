// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:dtd/dtd.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../artifacts.dart';
import '../base/common.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/time.dart';
import '../cache.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../dart/analysis.dart';
import '../project.dart';
import '../runner/flutter_command_runner.dart';
import '../web/web_options.dart';
import 'analytics.dart';
import 'dtd_services.dart';
import 'dtd_types.dart';
import 'preview_daemon.dart';
import 'utils.dart';

/// Callback signature for establishing a connection to a [DartToolingDaemon]
/// instance at [uri].
typedef DtdConnector = Future<DartToolingDaemon> Function(Uri uri);

/// Represents an active connection to a running widget preview DTD session.
class WidgetPreviewActiveSession {
  const WidgetPreviewActiveSession({required this.dtd, required this.info});

  /// The connected [DartToolingDaemon] client.
  final DartToolingDaemon dtd;

  /// Metadata describing the connected widget preview service and scaffold.
  final PreviewServiceInfo info;
}

/// Discovers or launches a widget preview DTD session and executes
/// `flutter widget-preview list`, `snapshot`, and `stop` RPCs.
class WidgetPreviewSessionClient {
  WidgetPreviewSessionClient({
    required this._toolContext,
    @visibleForTesting this._analysisServerFactory,
    @visibleForTesting this._dtdConnector = DartToolingDaemon.connect,
    @visibleForTesting this._dtdLauncher,
  });

  /// Default inactivity timeout in seconds for auto-started warm daemons.
  static const kDefaultIdleTimeoutSeconds = 900;

  /// Default poll interval while waiting for a detached daemon to become ready
  /// or exit.
  static const kDefaultDaemonPollInterval = Duration(milliseconds: 50);

  /// Default timeout when probing discovered DTD endpoints for a matching
  /// widget preview service.
  static const kDefaultDtdProbeTimeout = Duration(seconds: 2);

  /// Default timeout when launching a headless widget preview daemon and waiting
  /// for it to become ready.
  static const kDefaultHeadlessStartupTimeout = Duration(minutes: 2);

  /// Default grace period before forcefully killing a headless widget preview
  /// child process.
  static const kDefaultProcessExitTimeout = Duration(seconds: 5);

  /// Default timeout when waiting for the widget preview scaffold to connect to
  /// DTD.
  static const kDefaultScaffoldReadyTimeout = Duration(
    milliseconds: WidgetPreviewDtdServices.kDefaultSyncTimeoutMs,
  );

  static const _kClosedPeerExactMessage = 'The client is closed.';
  static const _kClosedPeerMessagePrefix = 'The client closed';
  static const _kClosedSinkMessageFragment = 'Cannot add event after closing';
  static const _kIncludeImageKey = 'includeImage';
  static const _kMaxCapturedErrorLines = 50;
  static const _kPumpMsKey = 'pumpMs';

  final ToolContext _toolContext;
  final Future<AnalysisServer> Function()? _analysisServerFactory;
  final DtdConnector _dtdConnector;
  final DtdLauncher? _dtdLauncher;

  /// Connects to an existing, warm detached, or ephemeral headless widget preview
  /// session for [rootProject] and executes [action].
  Future<T> withSession<T>({
    required Future<T> Function(WidgetPreviewActiveSession session) action,
    required FlutterProject rootProject,
    bool buildHooks = true,
    String? dtdUrl,
    List<String> globalFlutterArgs = const <String>[],
    bool reuseDaemon = true,
    List<String> webBrowserFlags = const <String>[],
  }) async {
    final String targetProjectRoot = _normalizeProjectRoot(rootProject.directory);
    if (dtdUrl != null || reuseDaemon) {
      final WidgetPreviewActiveSession? activeSession = await _findActiveSession(
        dtdUrl: dtdUrl,
        rootProject: rootProject,
        targetProjectRoot: targetProjectRoot,
      );
      if (activeSession != null) {
        try {
          return await action(activeSession);
        } finally {
          await _closeDtdQuietly(activeSession.dtd);
        }
      }
    }
    if (reuseDaemon) {
      return _withWarmDaemonSession(
        action: action,
        buildHooks: buildHooks,
        globalFlutterArgs: globalFlutterArgs,
        rootProject: rootProject,
        targetProjectRoot: targetProjectRoot,
        webBrowserFlags: webBrowserFlags,
      );
    }
    return _withEphemeralHeadlessSession(
      action: action,
      buildHooks: buildHooks,
      globalFlutterArgs: globalFlutterArgs,
      rootProject: rootProject,
      targetProjectRoot: targetProjectRoot,
      webBrowserFlags: webBrowserFlags,
    );
  }

  /// Stops an active widget preview daemon for [rootProject], returning `true`
  /// if a running session was stopped or `false` if none was active.
  Future<bool> stopSession({required FlutterProject rootProject, String? dtdUrl}) async {
    final ToolContext(:ProcessManager processManager, :SystemClock systemClock) = _toolContext;
    final String targetProjectRoot = _normalizeProjectRoot(rootProject.directory);
    final File sessionFile = rootProject.widgetPreviewScaffold.childFile(
      WidgetPreviewSessionInfo.kFileName,
    );
    final WidgetPreviewSessionInfo? recordedSession = tryReadWidgetPreviewSessionFile(sessionFile);
    final WidgetPreviewActiveSession? activeSession = await _findActiveSession(
      dtdUrl: dtdUrl,
      rootProject: rootProject,
      targetProjectRoot: targetProjectRoot,
    );
    if (activeSession == null) {
      return false;
    }

    var rpcStopped = false;
    try {
      await activeSession.dtd
          .call(activeSession.info.previewService, WidgetPreviewDtdServices.kShutdown)
          .timeout(kDefaultDtdProbeTimeout);
      rpcStopped = true;
    } on StateError catch (error) {
      if (!_isClosedPeerStateError(error)) {
        rethrow;
      }
      // The daemon may tear down DTD and close the connection before replying.
      rpcStopped = true;
    } on TimeoutException {
      rpcStopped = false;
    } on RpcException {
      rpcStopped = false;
    } finally {
      await _closeDtdQuietly(activeSession.dtd);
    }

    final bool matchesRecordedSession =
        recordedSession != null && recordedSession.dtdUri == activeSession.info.dtdUri;
    if (!matchesRecordedSession) {
      return rpcStopped;
    }

    bool isOwnedSessionPresent() {
      final WidgetPreviewSessionInfo? current = tryReadWidgetPreviewSessionFile(sessionFile);
      return current != null && current.pid == recordedSession.pid;
    }

    if (rpcStopped) {
      final DateTime deadline = systemClock.now().add(kDefaultProcessExitTimeout);
      while (isOwnedSessionPresent() && !systemClock.now().isAfter(deadline)) {
        await Future<void>.delayed(kDefaultDaemonPollInterval);
      }
    }
    if (!isOwnedSessionPresent()) {
      return true;
    }
    final bool killed = processManager.killPid(recordedSession.pid);
    deleteWidgetPreviewSessionFileIfOwned(sessionFile, recordedSession.pid);
    return rpcStopped || killed;
  }

  /// Lists previews for [rootProject] by querying an active DTD session if one
  /// exists, or running the analysis server directly without booting Chrome/DDC.
  Future<PreviewListResponse> listPreviewsForProject({
    required Analytics analytics,
    required FlutterProject rootProject,
    required bool sync,
    String? dtdUrl,
    String? fileUri,
  }) async {
    final String targetProjectRoot = _normalizeProjectRoot(rootProject.directory);
    final WidgetPreviewActiveSession? activeSession = await _findActiveSession(
      dtdUrl: dtdUrl,
      rootProject: rootProject,
      targetProjectRoot: targetProjectRoot,
    );
    if (activeSession != null) {
      try {
        final DTDResponse response = await _callDtd(
          activeSession.dtd,
          activeSession.info.previewService,
          WidgetPreviewDtdServices.kListPreviews,
          params: <String, Object?>{
            WidgetPreviewDtdServices.kSync: sync,
            if (fileUri != null && fileUri.isNotEmpty) WidgetPreviewDtdServices.kFileUri: fileUri,
          },
        );
        return PreviewListResponse.fromDTDResponse(response);
      } finally {
        await _closeDtdQuietly(activeSession.dtd);
      }
    }

    final ToolContext(
      :Artifacts artifacts,
      :FileSystem fs,
      :Logger logger,
      :ProcessManager processManager,
      :ShutdownHooks shutdownHooks,
    ) = _toolContext;
    final previewAnalytics = WidgetPreviewAnalytics(analytics: analytics);
    final dtd = WidgetPreviewDtdServices(
      addUuidToServiceName: true,
      dtdConnector: _dtdConnector,
      dtdLauncher:
          _dtdLauncher ??
          DtdLauncher(logger: logger, artifacts: artifacts, processManager: processManager),
      fs: fs,
      logger: logger,
      lspPreviewsProvider: () => null,
      onHotRestartPreviewerRequest: () {},
      onSyncPreviews: ({required Duration timeout}) async => const SyncPreviewsResponse(
        compileSuccess: true,
        errorPreviewCount: 0,
        fullRestart: false,
        reloaded: false,
      ),
      previewAnalytics: previewAnalytics,
      project: rootProject,
      projectRootPath: targetProjectRoot,
      registerServices: false,
      shutdownHooks: shutdownHooks,
      webPreviewUriProvider: () => null,
    );
    final AnalysisServer analysisServer = _analysisServerFactory != null
        ? await _analysisServerFactory()
        : createWidgetPreviewAnalysisServer(
            projectRootPath: targetProjectRoot,
            suppressAnalytics: !analytics.okToSend,
            toolContext: _toolContext,
          );
    shutdownHooks.addShutdownHook(analysisServer.dispose);
    try {
      logger.printTrace('Launching analysis server...');
      await analysisServer.start();
      logger.printTrace('Launching a fresh DTD instance...');
      await dtd.launchAndConnect(analysisServer: analysisServer);
      await analysisServer.waitForAnalysis();
      final FlutterWidgetPreviews lspPreviews;
      try {
        lspPreviews = await _guardClosedPeer(
          dtd.getFlutterWidgetPreviews,
          message: (StateError error) =>
              'DTD connection closed while querying widget previews: ${error.message}',
        );
      } on TimeoutException {
        throwToolExit(
          'Timed out waiting for the analysis server to register widget preview services on DTD.',
        );
      }
      return PreviewListResponse(
        previews: dtd.buildFallbackPreviewEntries(lspPreviews, fileUri: fileUri),
      );
    } finally {
      try {
        await analysisServer.dispose();
      } finally {
        await dtd.dispose();
      }
    }
  }

  Future<WidgetPreviewActiveSession?> _findActiveSession({
    required FlutterProject rootProject,
    required String targetProjectRoot,
    String? dtdUrl,
  }) async {
    if (dtdUrl != null && dtdUrl.isNotEmpty) {
      final Uri? parsedUri = Uri.tryParse(dtdUrl);
      if (parsedUri == null || !parsedUri.hasScheme || parsedUri.host.isEmpty) {
        throwToolExit('Invalid value for "--${WidgetPreviewOptions.kDtdUrl}": "$dtdUrl".');
      }
      final DartToolingDaemon dtd = await _connectToDtd(parsedUri);
      try {
        final PreviewServiceInfo? info = await _guardClosedPeer(
          () => _findMatchingServiceOnDtd(
            allowSingleServiceFallback: true,
            dtd: dtd,
            dtdUri: parsedUri,
            targetProjectRoot: targetProjectRoot,
          ),
          message: (StateError error) =>
              'DTD connection at $parsedUri closed while querying widget preview '
              'services: ${error.message}',
        );
        if (info == null) {
          throwToolExit(
            'No active widget preview service for "$targetProjectRoot" found '
            'on DTD at $parsedUri.',
          );
        }
        return WidgetPreviewActiveSession(dtd: dtd, info: info);
      } on Object {
        await _closeDtdQuietly(dtd);
        rethrow;
      }
    }

    final File sessionFile = rootProject.widgetPreviewScaffold.childFile(
      WidgetPreviewSessionInfo.kFileName,
    );
    if (await _tryConnectSessionFile(sessionFile: sessionFile, targetProjectRoot: targetProjectRoot)
        case final WidgetPreviewActiveSession session) {
      return session;
    }

    final ToolContext(:Artifacts artifacts, :ProcessManager processManager) = _toolContext;
    for (final Uri candidateUri in await discoverActiveDtdUris(
      artifacts: artifacts,
      processManager: processManager,
    )) {
      if (await _probeDtdCandidate(candidateUri: candidateUri, targetProjectRoot: targetProjectRoot)
          case final WidgetPreviewActiveSession session) {
        return session;
      }
    }
    return null;
  }

  Future<WidgetPreviewActiveSession?> _tryConnectSessionFile({
    required File sessionFile,
    required String targetProjectRoot,
    bool deleteStale = true,
  }) async {
    if (!sessionFile.existsSync()) {
      return null;
    }
    final WidgetPreviewSessionInfo? sessionInfo = tryReadWidgetPreviewSessionFile(sessionFile);
    final Uri? dtdUri = sessionInfo == null ? null : Uri.tryParse(sessionInfo.dtdUri);
    if (dtdUri == null) {
      if (deleteStale) {
        ErrorHandlingFileSystem.deleteIfExists(sessionFile);
      }
      return null;
    }
    final WidgetPreviewActiveSession? session = await _probeDtdCandidate(
      candidateUri: dtdUri,
      targetProjectRoot: targetProjectRoot,
    );
    if (session == null && deleteStale) {
      deleteWidgetPreviewSessionFileIfOwned(sessionFile, sessionInfo!.pid);
    }
    return session;
  }

  Future<WidgetPreviewActiveSession?> _probeDtdCandidate({
    required Uri candidateUri,
    required String targetProjectRoot,
  }) async {
    DartToolingDaemon? dtd;
    var timedOut = false;
    try {
      return await _ignoreClosedPeer<WidgetPreviewActiveSession?>(() async {
        final DartToolingDaemon connected = await _dtdConnector(candidateUri);
        if (timedOut) {
          await _closeDtdQuietly(connected);
          return null;
        }
        dtd = connected;
        final PreviewServiceInfo? matchingInfo = await _findMatchingServiceOnDtd(
          allowSingleServiceFallback: false,
          dtd: connected,
          dtdUri: candidateUri,
          targetProjectRoot: targetProjectRoot,
        );
        if (!timedOut && matchingInfo != null) {
          dtd = null;
          return WidgetPreviewActiveSession(dtd: connected, info: matchingInfo);
        }
        return null;
      }).timeout(
        kDefaultDtdProbeTimeout,
        onTimeout: () {
          timedOut = true;
          return null;
        },
      );
    } on ToolExit {
      rethrow;
    } on Exception {
      return null;
    } finally {
      await _closeDtdQuietly(dtd);
    }
  }

  /// Synchronizes previews on [session] (when [sync] is `true`) and invokes
  /// `capturePreview` on the preview scaffold service.
  Future<CapturePreviewResponse> capturePreview({
    required bool includeImage,
    required String previewId,
    required WidgetPreviewActiveSession session,
    required bool sync,
    String? brightness,
    double? height,
    double? pixelRatio,
    int? pumpMs,
    double? textScaleFactor,
    double? width,
  }) async {
    if (sync) {
      final DTDResponse syncDtdResponse = await _callDtd(
        session.dtd,
        session.info.previewService,
        WidgetPreviewDtdServices.kSyncPreviews,
      );
      final syncResponse = SyncPreviewsResponse.fromDTDResponse(syncDtdResponse);
      if (!syncResponse.compileSuccess) {
        throwToolExit(syncResponse.compileError ?? 'Failed to synchronize widget previews.');
      }
    } else if (!session.info.scaffoldConnected) {
      await _waitForScaffoldReady(session);
    }

    final DTDResponse captureDtdResponse = await _callDtd(
      session.dtd,
      session.info.scaffoldService,
      WidgetPreviewDtdServices.kCapturePreview,
      params: <String, Object?>{
        CapturePreviewResponse.kPreviewId: previewId,
        _kIncludeImageKey: includeImage,
        PreviewEntry.kWidth: ?width,
        PreviewEntry.kHeight: ?height,
        CapturePreviewResponse.kPixelRatio: ?pixelRatio,
        _kPumpMsKey: ?pumpMs,
        PreviewEntry.kBrightness: ?brightness,
        PreviewEntry.kTextScaleFactor: ?textScaleFactor,
      },
    );
    return CapturePreviewResponse.fromDTDResponse(captureDtdResponse);
  }

  /// Normalizes a `--file` filter argument against [explicitProjectDirectory]
  /// when provided (falling back to [FileSystem.currentDirectory]).
  String? resolveFileFilter(String? rawFile, {Directory? explicitProjectDirectory}) {
    if (rawFile == null || rawFile.isEmpty) {
      return null;
    }
    if (rawFile.startsWith('package:') || rawFile.startsWith('dart:')) {
      return rawFile;
    }
    if (rawFile.startsWith('file:')) {
      final Uri? parsedUri = rawFile.startsWith('file://') ? Uri.tryParse(rawFile) : null;
      final isWindows = _fs.path.style.name == 'windows';
      if (!_isValidFileUri(parsedUri, isWindows: isWindows)) {
        throwToolExit('Invalid file URI for "--file": "$rawFile".');
      }
      try {
        return _fs.file(_fs.path.normalize(_fs.path.fromUri(parsedUri))).uri.toString();
      } on ArgumentError catch (error) {
        throwToolExit('Invalid file URI for "--file": "$rawFile" (${error.message}).');
      }
    }
    final String resolvedPath;
    if (_fs.path.isAbsolute(rawFile)) {
      resolvedPath = _fs.path.normalize(rawFile);
    } else if (explicitProjectDirectory != null) {
      final String explicitCandidate = _fs.path.normalize(
        _fs.path.join(explicitProjectDirectory.absolute.path, rawFile),
      );
      resolvedPath = _fs.file(explicitCandidate).existsSync()
          ? explicitCandidate
          : _fs.path.normalize(_fs.path.join(_fs.currentDirectory.path, rawFile));
    } else {
      resolvedPath = _fs.path.normalize(_fs.path.join(_fs.currentDirectory.path, rawFile));
    }
    return _fs.file(resolvedPath).uri.toString();
  }

  static bool _isValidFileUri(Uri? uri, {required bool isWindows}) {
    if (uri == null || !uri.isScheme('file') || !uri.hasAbsolutePath) {
      return false;
    }
    if (uri.hasQuery || uri.hasFragment) {
      return false;
    }
    if (!isWindows && uri.hasAuthority && uri.host.isNotEmpty) {
      return false;
    }
    for (final String segment in uri.pathSegments) {
      if (segment.contains('/') || segment.contains('\x00')) {
        return false;
      }
      if (isWindows && segment.contains(r'\')) {
        return false;
      }
    }
    return true;
  }

  Future<void> _waitForScaffoldReady(WidgetPreviewActiveSession session) async {
    final completer = Completer<void>();
    completer.future.ignore();
    var waitingForScaffold = true;
    final StreamSubscription<DTDEvent> subscription = session.dtd
        .onEvent(session.info.scaffoldStream)
        .listen((DTDEvent event) {
          if (!completer.isCompleted &&
              event.kind == WidgetPreviewDtdServices.kWidgetPreviewConnectedEvent) {
            completer.complete();
          }
        });
    unawaited(
      session.dtd.done.then<void>(
        (_) {
          if (waitingForScaffold && !completer.isCompleted) {
            completer.completeWithToolExit(
              'Connection to DTD closed before the widget preview scaffold became ready.',
            );
          }
        },
        onError: (Object error) {
          if (waitingForScaffold && !completer.isCompleted) {
            completer.completeWithToolExit(
              'Connection to DTD closed before the widget preview scaffold became ready: $error',
            );
          }
        },
      ),
    );
    try {
      await _guardClosedPeer(
        () async {
          try {
            await session.dtd.streamListen(session.info.scaffoldStream);
          } on RpcException catch (error) {
            if (error.code != RpcErrorCodes.kStreamAlreadySubscribed) {
              rethrow;
            }
          }
        },
        message: (StateError error) =>
            'DTD connection closed while subscribing to "${session.info.scaffoldStream}": '
            '${error.message}',
      );
      final DTDResponse infoResponse = await _callDtd(
        session.dtd,
        session.info.previewService,
        WidgetPreviewDtdServices.kGetServiceInfo,
      );
      if (PreviewServiceInfo.fromDTDResponse(infoResponse).scaffoldConnected) {
        return;
      }
      try {
        await completer.future.timeout(kDefaultScaffoldReadyTimeout);
      } on TimeoutException {
        throwToolExit(
          'Timed out waiting for the widget preview scaffold to connect after '
          '${kDefaultScaffoldReadyTimeout.inMilliseconds}ms.',
        );
      }
    } finally {
      waitingForScaffold = false;
      await subscription.cancel();
    }
  }

  static Future<T> _guardClosedPeer<T>(
    Future<T> Function() action, {
    required String Function(StateError error) message,
  }) async {
    try {
      return await action();
    } on StateError catch (error) {
      if (!_isClosedPeerStateError(error)) {
        rethrow;
      }
      throwToolExit(message(error));
    }
  }

  static Future<T?> _ignoreClosedPeer<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on StateError catch (error) {
      if (!_isClosedPeerStateError(error)) {
        rethrow;
      }
      return null;
    }
  }

  static Future<DTDResponse> _callDtd(
    DartToolingDaemon dtd,
    String serviceName,
    String methodName, {
    Map<String, Object?>? params,
  }) => _guardClosedPeer(
    () => dtd.call(serviceName, methodName, params: params),
    message: (StateError error) =>
        'DTD connection closed while invoking "$serviceName.$methodName": '
        '${error.message}',
  );

  static Future<void> _closeDtdQuietly(DartToolingDaemon? dtd) async {
    if (dtd == null) {
      return;
    }
    await _ignoreClosedPeer(() async {
      try {
        await dtd.close();
      } on Exception {
        // Ignore transport errors from underlying WebSocket channels on close.
      }
    });
  }

  static bool _isClosedPeerStateError(StateError error) {
    final String message = error.message;
    return message.startsWith(_kClosedPeerMessagePrefix) ||
        message == _kClosedPeerExactMessage ||
        message.contains(_kClosedSinkMessageFragment);
  }

  Future<DartToolingDaemon> _connectToDtd(Uri uri) => _guardClosedPeer(() async {
    try {
      return await _dtdConnector(uri);
    } on ToolExit {
      rethrow;
    } on Exception catch (error) {
      throwToolExit('Failed to connect to DTD at $uri: $error');
    }
  }, message: (StateError error) => 'Failed to connect to DTD at $uri: $error');

  Future<PreviewServiceInfo?> _findMatchingServiceOnDtd({
    required bool allowSingleServiceFallback,
    required DartToolingDaemon dtd,
    required Uri dtdUri,
    required String targetProjectRoot,
  }) async {
    final RegisteredServicesResponse registered = await dtd.getRegisteredServices();
    final candidateNames = <String>[
      for (final service in registered.clientServices)
        if (_isWidgetPreviewServiceName(service.name)) service.name,
    ];

    final fallbackInfos = <PreviewServiceInfo>[];
    for (final serviceName in candidateNames) {
      final PreviewServiceInfo info;
      try {
        final DTDResponse response = await dtd.call(
          serviceName,
          WidgetPreviewDtdServices.kGetServiceInfo,
        );
        info = PreviewServiceInfo.fromDTDResponse(response);
      } on RpcException catch (error) {
        if (error.code == RpcErrorCodes.kMethodNotFound && allowSingleServiceFallback) {
          final RegisteredServicesResponse refreshed = await dtd.getRegisteredServices();
          final bool stillRegistered = refreshed.clientServices.any(
            (service) => service.name == serviceName,
          );
          if (stillRegistered) {
            throwToolExit(
              'An incompatible older widget-preview session is active on DTD '
              'at $dtdUri (service "$serviceName" does not support '
              '"${WidgetPreviewDtdServices.kGetServiceInfo}"). Stop the existing widget-preview '
              'session or upgrade Flutter before running headless commands.',
            );
          }
        }
        continue;
      }
      if (_projectRootsMatch(info.projectRoot, targetProjectRoot)) {
        return info;
      }
      fallbackInfos.add(info);
    }

    if (allowSingleServiceFallback) {
      if (fallbackInfos.length == 1) {
        return fallbackInfos.single;
      }
      if (fallbackInfos.length > 1) {
        throwToolExit(
          'Multiple widget preview services are registered on DTD at $dtdUri, '
          'and none match project root "$targetProjectRoot".',
        );
      }
    }
    return null;
  }

  static bool _isWidgetPreviewServiceName(String name) =>
      name == WidgetPreviewDtdServices.kWidgetPreviewServiceRoot ||
      name.startsWith('${WidgetPreviewDtdServices.kWidgetPreviewServiceRoot}-');

  static void _completeOnce(Completer<void> completer) {
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  static String _flutterBinary({
    required Cache cache,
    required FileSystem fs,
    required Platform platform,
  }) => fs.path.join(cache.flutterRoot, 'bin', platform.isWindows ? 'flutter.bat' : 'flutter');

  static List<String> _headlessStartArgs({
    required bool buildHooks,
    required List<String> extraFlags,
    required String flutterBinary,
    required List<String> webBrowserFlags,
    List<String> globalFlutterArgs = const <String>[],
  }) => <String>[
    flutterBinary,
    '--no-${FlutterGlobalOptions.kVersionCheckFlag}',
    ...globalFlutterArgs,
    WidgetPreviewOptions.kCommandName,
    WidgetPreviewOptions.kStart,
    '--${WidgetPreviewOptions.kHeadless}',
    ...extraFlags,
    if (!buildHooks) '--no-${WidgetPreviewOptions.kBuildHooks}',
    for (final String flag in webBrowserFlags) '--${WebOptions.webBrowserFlags.name}=$flag',
  ];

  static void _recordErrorLine(List<String> errorLines, String line) {
    final String trimmed = line.trim();
    if (trimmed.isEmpty) {
      return;
    }
    if (errorLines.length >= _kMaxCapturedErrorLines) {
      errorLines.removeAt(0);
    }
    errorLines.add(trimmed);
  }

  Future<void> _spawnDetachedDaemon({
    required bool buildHooks,
    required List<String> globalFlutterArgs,
    required Directory projectDirectory,
    required List<String> webBrowserFlags,
  }) async {
    final ToolContext(
      :Cache cache,
      :FileSystem fs,
      :Platform platform,
      :ProcessManager processManager,
    ) = _toolContext;
    final String flutterBinary = _flutterBinary(cache: cache, fs: fs, platform: platform);
    try {
      await processManager.start(
        _headlessStartArgs(
          buildHooks: buildHooks,
          extraFlags: const <String>[
            '--${WidgetPreviewOptions.kIdleTimeout}=$kDefaultIdleTimeoutSeconds',
          ],
          flutterBinary: flutterBinary,
          globalFlutterArgs: globalFlutterArgs,
          webBrowserFlags: webBrowserFlags,
        ),
        workingDirectory: projectDirectory.path,
        mode: ProcessStartMode.detached,
      );
    } on ProcessException catch (error) {
      throwToolExit('Failed to launch headless widget preview daemon: $error');
    }
  }

  Future<T> _withWarmDaemonSession<T>({
    required Future<T> Function(WidgetPreviewActiveSession session) action,
    required bool buildHooks,
    required List<String> globalFlutterArgs,
    required FlutterProject rootProject,
    required String targetProjectRoot,
    required List<String> webBrowserFlags,
  }) async {
    final ToolContext(:ShutdownHooks shutdownHooks, :SystemClock systemClock) = _toolContext;
    final Directory scaffoldDir = rootProject.widgetPreviewScaffold..createSync(recursive: true);
    final File sessionFile = scaffoldDir.childFile(WidgetPreviewSessionInfo.kFileName);
    final File startingFile = scaffoldDir.childFile(kDaemonStartingFileName);
    final File errorFile = scaffoldDir.childFile(kDaemonErrorFileName);

    var isSpawner = false;
    var observedStartupInProgress = false;

    void releaseStartupMarker() {
      if (!isSpawner) {
        return;
      }
      isSpawner = false;
      ErrorHandlingFileSystem.deleteIfExists(startingFile);
    }

    shutdownHooks.addShutdownHook(releaseStartupMarker);
    late final WidgetPreviewActiveSession session;
    try {
      final DateTime deadline = systemClock.now().add(kDefaultHeadlessStartupTimeout);
      while (true) {
        if (isSpawner || observedStartupInProgress) {
          if (tryReadWidgetPreviewDaemonErrorFile(errorFile) case final String errorMessage) {
            throwToolExit(errorMessage);
          }
        }
        if (await _tryConnectSessionFile(
              deleteStale: false,
              sessionFile: sessionFile,
              targetProjectRoot: targetProjectRoot,
            )
            case final WidgetPreviewActiveSession active) {
          session = active;
          break;
        }
        if (!isSpawner) {
          if (await tryAcquireWidgetPreviewStartupMarker(
            startingFile,
            staleAfter: kDefaultHeadlessStartupTimeout,
            systemClock: systemClock,
          )) {
            isSpawner = true;
            // Clear any stale daemon_error.txt immediately upon acquiring the
            // marker so concurrent waiters cannot fail on a prior run's error.
            ErrorHandlingFileSystem.deleteIfExists(errorFile);
            // Re-check once after acquiring the marker in case another caller
            // finished starting the daemon and cleared the marker just before us.
            if (await _tryConnectSessionFile(
                  deleteStale: false,
                  sessionFile: sessionFile,
                  targetProjectRoot: targetProjectRoot,
                )
                case final WidgetPreviewActiveSession active) {
              session = active;
              break;
            }
            await _spawnDetachedDaemon(
              buildHooks: buildHooks,
              globalFlutterArgs: globalFlutterArgs,
              projectDirectory: rootProject.directory,
              webBrowserFlags: webBrowserFlags,
            );
            continue;
          }
          observedStartupInProgress = true;
        }
        if (systemClock.now().isAfter(deadline)) {
          throwToolExit(
            'Timed out waiting for headless widget preview daemon to start after '
            '${kDefaultHeadlessStartupTimeout.inMilliseconds}ms.',
          );
        }
        await Future<void>.delayed(kDefaultDaemonPollInterval);
      }
    } finally {
      releaseStartupMarker();
    }

    try {
      return await action(session);
    } finally {
      await _closeDtdQuietly(session.dtd);
    }
  }

  Future<T> _withEphemeralHeadlessSession<T>({
    required Future<T> Function(WidgetPreviewActiveSession session) action,
    required bool buildHooks,
    required List<String> globalFlutterArgs,
    required FlutterProject rootProject,
    required String targetProjectRoot,
    required List<String> webBrowserFlags,
  }) async {
    final ToolContext(
      :Cache cache,
      :FileSystem fs,
      :Platform platform,
      :ProcessManager processManager,
      :ShutdownHooks shutdownHooks,
    ) = _toolContext;

    final String flutterBinary = _flutterBinary(cache: cache, fs: fs, platform: platform);
    final Process process;
    try {
      process = await processManager.start(
        _headlessStartArgs(
          buildHooks: buildHooks,
          extraFlags: const <String>['--${FlutterGlobalOptions.kMachineFlag}'],
          flutterBinary: flutterBinary,
          globalFlutterArgs: globalFlutterArgs,
          webBrowserFlags: webBrowserFlags,
        ),
        workingDirectory: rootProject.directory.path,
      );
    } on ProcessException catch (error) {
      throwToolExit('Failed to launch headless widget preview session: $error');
    }

    int? initializingPid;
    var processExited = false;
    var sessionAborted = false;
    Future<void>? terminationFuture;

    Future<void> terminateProcess() => terminationFuture ??= () async {
      if (processExited) {
        await process.exitCode;
        return;
      }
      await terminateWidgetPreviewProcess(
        process,
        exitTimeout: kDefaultProcessExitTimeout,
        initializingPid: initializingPid,
        platform: platform,
        processManager: processManager,
      );
    }();

    shutdownHooks.addShutdownHook(() async {
      sessionAborted = true;
      await terminateProcess();
    });

    final startedCompleter = Completer<PreviewServiceInfo>();
    startedCompleter.future.ignore();
    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();
    final errorLines = <String>[];

    final StreamSubscription<String> stdoutSub = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (String line) {
            final (
              :String? fatalError,
              :int? parsedInitializingPid,
              :PreviewServiceInfo? started,
            ) = tryParseWidgetPreviewStartedEvent(
              line,
              onErrorMessage: (String message) => _recordErrorLine(errorLines, message),
              targetProjectRoot: targetProjectRoot,
            );
            if (parsedInitializingPid != null) {
              initializingPid = parsedInitializingPid;
            }
            if (!startedCompleter.isCompleted) {
              if (fatalError != null) {
                startedCompleter.completeWithToolExit(fatalError);
              } else if (started != null) {
                startedCompleter.complete(started);
              }
            }
          },
          onDone: () => _completeOnce(stdoutDone),
          onError: (Object _) => _completeOnce(stdoutDone),
        );

    final StreamSubscription<String> stderrSub = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (String line) => _recordErrorLine(errorLines, line),
          onDone: () => _completeOnce(stderrDone),
          onError: (Object _) => _completeOnce(stderrDone),
        );

    unawaited(
      process.exitCode.then((int exitCode) async {
        processExited = true;
        await Future.wait<void>(<Future<void>>[stdoutDone.future, stderrDone.future]);
        if (!sessionAborted && !startedCompleter.isCompleted) {
          final details = errorLines.isEmpty ? '' : ' Details: ${errorLines.join(' | ')}';
          startedCompleter.completeWithToolExit(
            'Headless widget preview exited prematurely with code '
            '$exitCode.$details',
            exitCode: exitCode != 0 ? exitCode : 1,
          );
        }
      }),
    );

    DartToolingDaemon? dtd;
    try {
      final PreviewServiceInfo startedInfo;
      try {
        startedInfo = await startedCompleter.future.timeout(kDefaultHeadlessStartupTimeout);
      } on TimeoutException {
        final details = errorLines.isEmpty ? '' : ' Details: ${errorLines.join(' | ')}';
        throwToolExit(
          'Timed out waiting for headless widget preview to start after '
          '${kDefaultHeadlessStartupTimeout.inMilliseconds}ms.$details',
        );
      }
      dtd = await _connectToDtd(Uri.parse(startedInfo.dtdUri));
      return await action(WidgetPreviewActiveSession(dtd: dtd, info: startedInfo));
    } finally {
      sessionAborted = true;
      await _closeDtdQuietly(dtd);
      await terminateProcess();
      await stdoutSub.cancel();
      await stderrSub.cancel();
      _completeOnce(stdoutDone);
      _completeOnce(stderrDone);
    }
  }

  FileSystem get _fs => _toolContext.fs;

  String _normalizeProjectRoot(Directory directory) =>
      _fs.path.normalize(resolveDirectoryLinks(directory).path);

  bool _projectRootsMatch(String candidateRoot, String targetRoot) {
    return _fs.path.equals(
      _fs.path.normalize(resolveDirectoryLinks(_fs.directory(candidateRoot)).path),
      targetRoot,
    );
  }
}
