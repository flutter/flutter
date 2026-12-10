// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:dtd/dtd.dart';
import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:process/process.dart';

import '../application_package.dart';
import '../artifacts.dart';
import '../asset.dart';
import '../base/common.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/process.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../cache.dart';
import '../dart/analysis.dart';
import '../dart/pub.dart';
import '../devfs.dart';
import '../device.dart';
import '../features.dart';
import '../hook_runner.dart';
import '../isolated/devfs_web.dart';
import '../isolated/resident_web_runner.dart';
import '../isolated/widget_preview_live_server.dart';
import '../migrations/widget_preview_gitignore_migration.dart';
import '../project.dart';
import '../resident_runner.dart';
import '../runner/flutter_command.dart';
import '../template.dart';
import '../web/chrome.dart' show kChromeEnvironment;
import '../web/web_debug_config.dart';
import '../web/web_device.dart';
import '../web/web_options.dart';
import '../widget_preview/analytics.dart';
import '../widget_preview/dtd_services.dart';
import '../widget_preview/dtd_types.dart';
import '../widget_preview/lsp_preview_detector.dart';
import '../widget_preview/preview_code_generator.dart';
import '../widget_preview/preview_daemon.dart';
import '../widget_preview/preview_git_exclude.dart';
import '../widget_preview/preview_machine_logger.dart';
import '../widget_preview/preview_manifest.dart';
import '../widget_preview/preview_pubspec_builder.dart';
import '../widget_preview/preview_session_client.dart';
import '../widget_preview/utils.dart';
import 'create_base.dart';
import 'widget_preview_cli_commands.dart';

export '../widget_preview/preview_machine_logger.dart' show WidgetPreviewMachineAwareLogger;
export 'widget_preview_cli_commands.dart'
    show
        WidgetPreviewListCommand,
        WidgetPreviewSnapshotCommand,
        WidgetPreviewStopCommand,
        WidgetPreviewSubCommandBase;

typedef ResidentRunnerFactory = ResidentRunner Function(
  FlutterDevice device, {
  required DebuggingOptions debuggingOptions,
  required FlutterProject flutterProject,
  required String projectRootPath,
  required String target,
  WidgetPreviewLiveConfig? widgetPreviewLiveConfig,
});

class WidgetPreviewCommand extends FlutterCommand {
  WidgetPreviewCommand({
    required AssetBundleFactory assetBundleFactory,
    required BuildSystem buildSystem,
    required BuildTargets buildTargets,
    required DeviceManager deviceManager,
    required Pub pub,
    required TemplatePathProvider templatePathProvider,
    required super.toolContext,
    @visibleForTesting Future<AnalysisServer> Function()? analysisServerFactoryOverride,
    ApplicationPackageFactory? applicationPackages,
    @visibleForTesting Future<DartToolingDaemon> Function(Uri dtdWsUri)? dtdConnectorOverride,
    @visibleForTesting WidgetPreviewDtdServices? dtdServicesOverride,
    FlutterHookRunner? flutterHookRunner,
    @visibleForTesting LspPreviewDetector? lspPreviewDetectorOverride,
    @visibleForTesting ResidentRunnerFactory? residentRunnerFactoryOverride,
    bool verboseHelp = false,
  }) : super(applicationPackages: applicationPackages) {
    addSubcommand(
      WidgetPreviewStartCommand(
        assetBundleFactory: assetBundleFactory,
        buildSystem: buildSystem,
        buildTargets: buildTargets,
        deviceManager: deviceManager,
        pub: pub,
        templatePathProvider: templatePathProvider,
        toolContext: toolContext,
        analysisServerFactoryOverride: analysisServerFactoryOverride,
        applicationPackages: applicationPackages,
        dtdConnectorOverride: dtdConnectorOverride,
        dtdServicesOverride: dtdServicesOverride,
        flutterHookRunner: flutterHookRunner,
        lspPreviewDetectorOverride: lspPreviewDetectorOverride,
        residentRunnerFactoryOverride: residentRunnerFactoryOverride,
        verbose: verboseHelp,
      ),
    );
    addSubcommand(WidgetPreviewCleanCommand(toolContext: toolContext));
    addSubcommand(WidgetPreviewListCommand(toolContext: toolContext, verbose: verboseHelp));
    addSubcommand(WidgetPreviewSnapshotCommand(toolContext: toolContext, verbose: verboseHelp));
    addSubcommand(WidgetPreviewStopCommand(toolContext: toolContext, verbose: verboseHelp));
  }

  @override
  String get description => 'Manage the widget preview environment.';

  @override
  String get name => kWidgetPreview;
  static const String kWidgetPreview = WidgetPreviewOptions.kCommandName;

  @override
  String get category => FlutterCommandCategory.tools;

  @override
  Future<FlutterCommandResult> runCommand() async => FlutterCommandResult.fail();
}

/// The type of reload operation queued to run once [WidgetPreviewStartCommand._reloadMutex]
/// is available.
enum _PendingReload {
  /// Perform a hot reload, falling back to a hot restart if the reload is
  /// rejected due to unsupported changes.
  hotReload,

  /// Perform a full hot restart (`restart(fullRestart: true)`).
  hotRestart,
}

final class WidgetPreviewStartCommand extends WidgetPreviewSubCommandBase with CreateBase {
  WidgetPreviewStartCommand({
    required this._assetBundleFactory,
    required this._buildSystem,
    required this._buildTargets,
    required this._deviceManager,
    required this._pub,
    required this.templatePathProvider,
    required super.toolContext,
    @visibleForTesting Future<AnalysisServer> Function()? analysisServerFactoryOverride,
    super.applicationPackages,
    @visibleForTesting this._dtdConnectorOverride,
    @visibleForTesting WidgetPreviewDtdServices? dtdServicesOverride,
    this._flutterHookRunner,
    @visibleForTesting LspPreviewDetector? lspPreviewDetectorOverride,
    @visibleForTesting this._residentRunnerFactoryOverride,
    this.verbose = false,
  }) {
    if (dtdServicesOverride != null) {
      _dtdService = dtdServicesOverride;
    }
    if (lspPreviewDetectorOverride != null) {
      _lspPreviewDetector = lspPreviewDetectorOverride;
    }
    _analysisServerFactoryOverride = analysisServerFactoryOverride;
    addPubOptions();
    argParser
      ..addDescriptor(CommonOptions.machine, hide: false)
      ..addDescriptors(const <OptionDescriptor<Object?>>[
        DebuggingOptionDescriptors.enableDevTools,
        DebuggingOptionDescriptors.devToolsServerAddress,
        WidgetPreviewOptions.buildHooksOption,
        WebOptions.webBrowserFlags,
      ], verboseHelp: verbose)
      ..addFlag(
        kWebServer,
        help:
            'Serve the widget preview environment using the web-server device instead of the '
            'browser.',
      )
      ..addOption(
        kDtdUrl,
        help: 'The address of an existing Dart Tooling Daemon instance to be used by the Flutter CLI.',
      )
      ..addFlag(
        kLaunchPreviewer,
        defaultsTo: true,
        help: 'Launches the widget preview environment.',
        // Should only be used for testing.
        hide: !verbose,
      )
      ..addFlag(kHeadless, help: 'Launches Chrome in headless mode.')
      ..addOption(
        kIdleTimeout,
        help: 'Shut down automatically after this many seconds of inactivity.',
        hide: !verbose,
      )
      ..addOption(
        kWidgetPreviewScaffoldOutputDir,
        help:
            'Generated the widget preview environment scaffolding at a given location '
            'for testing purposes.',
        hide: !verbose,
      )
      ..addFlag(
        kDisableDtdServiceUuid,
        help: 'Disables the addition of a UUID to the widget preview DTD service and stream.',
        hide: !verbose,
      )
      ..addMultiOption(
        kWebAllowOrigin,
        help:
            'Additional HTTP/HTTPS origins allowed for proxied fetch, WebSocket, and iframe '
            'frame-ancestors requests to the widget preview live server (classic <script> '
            'loads omit Origin and require Host to match loopback, the configured hostname, '
            'or an allowed origin).',
        hide: !verbose,
      );
  }

  static const String kStart = WidgetPreviewOptions.kStart;
  static const String kDtdUrl = WidgetPreviewOptions.kDtdUrl;
  static const kWidgetPreviewScaffoldName = 'widget_preview_scaffold';
  static const kLaunchPreviewer = 'launch-previewer';
  static const String kHeadless = WidgetPreviewOptions.kHeadless;
  static const String kIdleTimeout = WidgetPreviewOptions.kIdleTimeout;
  static const kWebServer = 'web-server';
  static const kWebAllowOrigin = 'web-allow-origin';
  static const kWidgetPreviewScaffoldOutputDir = 'scaffold-output-dir';
  static const kDisableDtdServiceUuid = 'disable-dtd-service-uuid';

  @visibleForTesting
  static const kBrowserNotFoundErrorMessage =
      'Failed to locate browser. Make sure you are using an up-to-date Chrome or Edge. '
      'Otherwise, consider running with --$kWebServer instead.';

  @visibleForTesting
  static const kHeadlessBrowserNotFoundErrorMessage =
      'Failed to locate a headless browser (Google Chrome or Chromium). '
      'Install Google Chrome or Chromium, or set the $kChromeEnvironment environment variable '
      'to the browser binary path.';

  @visibleForTesting
  static const kHotReloadRejectedMessage = 'Performing hot restart instead...';

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => const <DevelopmentArtifact>{
    // Ensure the Flutter Web SDK is installed.
    DevelopmentArtifact.web,
  };

  @override
  String get description => 'Starts the widget preview environment.';

  @override
  String get name => kStart;

  final bool verbose;

  @override
  final TemplatePathProvider templatePathProvider;

  final AssetBundleFactory _assetBundleFactory;
  final BuildSystem _buildSystem;
  final BuildTargets _buildTargets;
  final DeviceManager _deviceManager;
  final FlutterHookRunner? _flutterHookRunner;
  final Pub _pub;

  @override
  WidgetPreviewMachineAwareLogger get logger =>
      toolContext.logger as WidgetPreviewMachineAwareLogger;

  Cache get cache => toolContext.cache;

  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;

  ProcessManager get processManager => toolContext.processManager;

  Artifacts get artifacts => toolContext.artifacts;

  late final previewAnalytics = WidgetPreviewAnalytics(analytics: analytics);

  late final FlutterProject rootProject = getRootProject();

  late final _previewPubspecBuilder = PreviewPubspecBuilder(
    logger: logger,
    offline: offline,
    previewManifest: _previewManifest,
    pub: _pub,
    rootProject: rootProject,
    verbose: verbose,
  );

  late LspPreviewDetector _lspPreviewDetector = LspPreviewDetector(
    dtd: _dtdService,
    onChangeDetected: onChangeDetected,
    onPubspecChangeDetected: _onPubspecChangeDetected,
    previewAnalytics: previewAnalytics,
    project: rootProject,
    suppressAnalytics: !analytics.okToSend,
    toolContext: toolContext,
    analysisServerFactory: _analysisServerFactoryOverride,
    onNonDartFileChangeDetected: _onNonDartFileChangeDetected,
  );

  late final Future<AnalysisServer> Function()? _analysisServerFactoryOverride;
  final Future<DartToolingDaemon> Function(Uri dtdWsUri)? _dtdConnectorOverride;
  final ResidentRunnerFactory? _residentRunnerFactoryOverride;

  late final PreviewCodeGenerator _previewCodeGenerator;
  late final _previewManifest = PreviewManifest(
    logger: logger,
    rootProject: rootProject,
    fs: fs,
    cache: cache,
  );

  late final String _resolvedProjectRootPath = resolveDirectoryLinks(rootProject.directory).path;

  late var _dtdService = WidgetPreviewDtdServices(
    previewAnalytics: previewAnalytics,
    fs: fs,
    logger: logger,
    shutdownHooks: shutdownHooks,
    onHotRestartPreviewerRequest: onHotRestartRequest,
    dtdLauncher: DtdLauncher(logger: logger, artifacts: artifacts, processManager: processManager),
    dtdConnector: _dtdConnectorOverride,
    project: rootProject.widgetPreviewScaffoldProject,
    addUuidToServiceName: !boolArg(kDisableDtdServiceUuid),
    lspPreviewsProvider: () => _lastGeneratedPreviews,
    onActivity: _resetIdleTimer,
    onShutdownRequest: _requestGracefulExit,
    onSyncPreviews: syncPreviews,
    projectRootPath: _resolvedProjectRootPath,
    webPreviewUriProvider: () => _webPreviewUri,
  );

  /// The HTTP URI where the web preview scaffold is currently served.
  Uri? _webPreviewUri;

  FlutterWidgetPreviews? _lastGeneratedPreviews;

  /// The currently running instance of the widget preview scaffold.
  ResidentRunner? _widgetPreviewApp;

  @visibleForTesting
  ResidentRunner? get widgetPreviewApp => _widgetPreviewApp;

  /// Serializes initial preview scaffold startup and subsequent hot reload / hot
  /// restart operations so reloads cannot execute before the debug connection is
  /// established or overlap with an in-flight reload.
  final _reloadMutex = PreviewDetectorMutex();

  /// Tracks a coalesced reload or restart request waiting to acquire
  /// [_reloadMutex].
  ///
  /// When non-null, a task is already queued on [_reloadMutex] to execute the
  /// pending reload once the current startup or in-flight reload completes.
  /// Additional requests that arrive before that queued task acquires the lock
  /// update this field in place (upgrading [_PendingReload.hotReload] to
  /// [_PendingReload.hotRestart] if a full restart is requested) without
  /// queueing duplicate tasks on [_reloadMutex].
  _PendingReload? _pendingReload;
  Duration? _idleTimeout;
  Timer? _idleTimer;
  var _sessionWritten = false;
  var _shutdownRequested = false;
  Future<void>? _exitAppFuture;

  Duration? _parseIdleTimeout() {
    final String? raw = stringArg(kIdleTimeout);
    if (raw == null) {
      return null;
    }
    final int? seconds = int.tryParse(raw);
    if (seconds == null || seconds <= 0) {
      throwToolExit(
        'Invalid value for "--$kIdleTimeout": "$raw". Must be a positive integer number of seconds.',
      );
    }
    return Duration(seconds: seconds);
  }

  void _resetIdleTimer() {
    final Duration? timeout = _idleTimeout;
    _idleTimer?.cancel();
    if (timeout == null ||
        _shutdownRequested ||
        shutdownHooks.isShuttingDown ||
        _widgetPreviewApp == null) {
      _idleTimer = null;
      return;
    }
    _idleTimer = Timer(timeout, _requestGracefulExit);
  }

  Future<void> _exitPreviewApp() {
    _idleTimer?.cancel();
    _idleTimer = null;
    final ResidentRunner? app = _widgetPreviewApp;
    if (app == null) {
      return _exitAppFuture ?? Future<void>.value();
    }
    return _exitAppFuture ??= app.exitApp();
  }

  void _requestGracefulExit() {
    if (_shutdownRequested) {
      return;
    }
    _shutdownRequested = true;
    unawaited(_exitPreviewApp());
  }

  void _deleteOwnSessionFile(Directory scaffoldDir) {
    deleteWidgetPreviewSessionFileIfOwned(
      scaffoldDir.childFile(WidgetPreviewSessionInfo.kFileName),
      pid,
    );
  }

  @override
  Future<FlutterCommandResult> verifyThenRunCommand(String? commandPath) async {
    _sessionWritten = false;
    try {
      return await super.verifyThenRunCommand(commandPath);
    } on Object catch (error) {
      _writeDaemonErrorIfNeeded(error);
      rethrow;
    }
  }

  void _writeDaemonErrorIfNeeded(Object error) {
    if (_sessionWritten || argResults == null) {
      return;
    }
    if (stringArg(kWidgetPreviewScaffoldOutputDir) != null || stringArg(kIdleTimeout) == null) {
      return;
    }
    final Directory scaffoldDir;
    try {
      scaffoldDir = rootProject.widgetPreviewScaffold;
    } on ToolExit {
      return;
    }
    if (scaffoldDir.existsSync()) {
      final String message = error is ToolExit ? error.message ?? '$error' : '$error';
      writeWidgetPreviewDaemonErrorFile(scaffoldDir, message);
    }
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    assert(toolContext.logger is WidgetPreviewMachineAwareLogger);
    _idleTimeout = _parseIdleTimeout();
    _sessionWritten = false;
    _shutdownRequested = false;
    _exitAppFuture = null;

    // Start the timer tracking how long it takes to launch the preview environment.
    previewAnalytics.initializeLaunchStopwatch();
    logger.sendInitializingEvent();

    if (boolArg(kHeadless)) {
      ensureWidgetPreviewGitExclude(projectDirectory: rootProject.directory, logger: logger);
    } else {
      await WidgetPreviewGitignoreMigration(rootProject, logger).migrate();
    }

    final String? customPreviewScaffoldOutput = stringArg(kWidgetPreviewScaffoldOutputDir);
    final Directory widgetPreviewScaffold = customPreviewScaffoldOutput != null
        ? fs.directory(customPreviewScaffoldOutput)
        : rootProject.widgetPreviewScaffold;
    if (customPreviewScaffoldOutput == null && _idleTimeout != null) {
      ErrorHandlingFileSystem.deleteIfExists(widgetPreviewScaffold.childFile(kDaemonErrorFileName));
    }

    return _startPreviewer(
      customPreviewScaffoldOutput: customPreviewScaffoldOutput,
      widgetPreviewScaffold: widgetPreviewScaffold,
    );
  }

  Future<FlutterCommandResult> _startPreviewer({
    required String? customPreviewScaffoldOutput,
    required Directory widgetPreviewScaffold,
  }) async {
    // Check to see if a preview scaffold has already been generated. If not,
    // generate one.
    final bool generateScaffoldProject =
        customPreviewScaffoldOutput != null || _previewManifest.shouldGenerateProject();
    widgetPreviewScaffold.createSync(recursive: true);

    if (generateScaffoldProject) {
      // WARNING: this log message is used by test/integration.shard/widget_preview_test_helpers.dart
      logger.printStatus(
        'Creating widget preview scaffolding at: ${widgetPreviewScaffold.absolute.path}',
      );
      await generateApp(
        <String>['app', kWidgetPreviewScaffoldName],
        widgetPreviewScaffold,
        createTemplateContext(
          organization: 'flutter',
          projectName: kWidgetPreviewScaffoldName,
          titleCaseProjectName: 'Widget Preview Scaffold',
          flutterRoot: cache.flutterRoot,
          dartSdkVersionBounds: '^${cache.dartSdkBuild}',
          web: true,
        ),
        overwrite: true,
        generateMetadata: false,
        printStatusWhenWriting: verbose,
      );
      if (customPreviewScaffoldOutput != null) {
        _copyHostWebDirToScaffold(widgetPreviewScaffold);
        return FlutterCommandResult.success();
      }
      _previewManifest.generate();

      // Make the analytics instance aware that we generated the widget preview scaffold as part of
      // launching the previewer.
      previewAnalytics.generatedProject();
    }

    // WARNING: this access of widgetPreviewScaffoldProject needs to happen
    // after we generate the scaffold project as invoking the getter triggers
    // lazy initialization of the preview scaffold's FlutterManifest before
    // the scaffold project's pubspec has been generated.
    final FlutterProject widgetPreviewScaffoldProject = rootProject.widgetPreviewScaffoldProject;
    _previewCodeGenerator = PreviewCodeGenerator(
      widgetPreviewScaffoldProject: widgetPreviewScaffoldProject,
      fs: fs,
    );

    if (generateScaffoldProject || _previewManifest.shouldRegeneratePubspec()) {
      if (!generateScaffoldProject) {
        logger.printStatus(
          'Detected changes in pubspec.yaml. Regenerating pubspec.yaml for the '
          'widget preview scaffold.',
        );
      }
      await _previewPubspecBuilder.populatePreviewPubspec();
    }

    _copyHostWebDirToScaffold(widgetPreviewScaffold);

    if (!widgetPreviewScaffoldProject.dartTool.existsSync()) {
      await _previewPubspecBuilder.generatePackageConfig(
        widgetPreviewScaffoldProject: widgetPreviewScaffoldProject,
      );
    }

    shutdownHooks.addShutdownHook(() async {
      _shutdownRequested = true;
      _deleteOwnSessionFile(widgetPreviewScaffold);
      // Clear the runner reference before awaiting exit so any queued or late
      // reload callbacks become no-ops during shutdown.
      final Future<void> exitFuture = _exitPreviewApp();
      _widgetPreviewApp = null;
      _webPreviewUri = null;
      await exitFuture;
      await _lspPreviewDetector.dispose();
    });

    await configureDtd();

    await _lspPreviewDetector.initialize();

    final FlutterWidgetPreviews originalPreviews;
    try {
      // Wait for the initial analysis to complete to ensure the analysis server
      // has registered the widget preview RPC methods.
      await _lspPreviewDetector.waitForAnalysis();

      _previewCodeGenerator.populateDtdConnectionInfo(
        dtdUri: _dtdService.dtdUri!,
        widgetPreviewServiceName: _dtdService.widgetPreviewService,
        widgetPreviewScaffoldServiceName: _dtdService.widgetPreviewScaffoldService,
        widgetPreviewScaffoldStreamName: _dtdService.widgetPreviewScaffoldStream,
        projectRootPath: _resolvedProjectRootPath,
      );

      originalPreviews = await _dtdService.getFlutterWidgetPreviews();
    } on Exception catch (e) {
      throwToolExit(
        'Failed to retrieve widget previews from the Dart Tooling Daemon (DTD). '
        'Ensure that the analysis server is running and reachable. Details: $e',
      );
    } on StateError catch (e) {
      throwToolExit(
        'Failed to retrieve widget previews from the Dart Tooling Daemon (DTD). '
        'Ensure that the analysis server is running and reachable. Details: $e',
      );
    }
    _lastGeneratedPreviews = originalPreviews;
    _previewCodeGenerator.populatePreviewsInGeneratedPreviewScaffold(originalPreviews);

    final int result = await runPreviewEnvironment(
      widgetPreviewScaffoldProject: widgetPreviewScaffoldProject,
    );
    if (result != 0) {
      throwToolExit('Failed to launch the widget previewer.', exitCode: result);
    }

    return FlutterCommandResult.success();
  }

  void _copyHostWebDirToScaffold(Directory scaffoldDirectory) {
    final Directory hostWebDir = rootProject.directory.childDirectory('web');
    if (hostWebDir.existsSync()) {
      final Directory scaffoldWebDir = scaffoldDirectory.childDirectory('web');
      if (scaffoldWebDir.existsSync()) {
        logger.printTrace('Deleting scaffold web directory: ${scaffoldWebDir.path}');
        scaffoldWebDir.deleteSync(recursive: true);
      }
      logger.printTrace(
        'Copying host web directory to scaffold web directory: ${hostWebDir.path} -> ${scaffoldWebDir.path}',
      );
      copyDirectory(hostWebDir, scaffoldWebDir);
    }
  }

  static const _kDefaultCompileErrorMessage = 'Failed to reload widget preview.';

  WebDevFS? get _webDevFS {
    final ResidentRunner? app = _widgetPreviewApp;
    if (app == null) {
      return null;
    }
    for (final FlutterDevice device in app.flutterDevices) {
      if (device.devFS case final WebDevFS webDevFS) {
        return webDevFS;
      }
    }
    return null;
  }

  Future<OperationResult?> _performFullRestart() async {
    final ResidentRunner? app = _widgetPreviewApp;
    if (app == null || shutdownHooks.isShuttingDown) {
      return null;
    }
    final bool wasConnected = _dtdService.scaffoldConnected;
    _dtdService.markScaffoldDisconnected();
    OperationResult? result;
    try {
      result = await app.restart(fullRestart: true);
      if (result.isOk) {
        _webDevFS?.webAssetServer.liveServer?.recordReloadCommitted(fullRestart: true);
      }
      return result;
    } finally {
      if (wasConnected && (result == null || !result.isOk) && !_isPreviewerInactive) {
        _dtdService.markScaffoldConnected();
      }
    }
  }

  Future<({OperationResult? result, bool fullRestart, bool didChange})> _runGuardedReload({
    required bool allowEmptyPending,
    bool didUpdateGeneratedPreviews = false,
  }) {
    return _reloadMutex.runGuarded(() async {
      final _PendingReload? pending = _pendingReload;
      _pendingReload = null;
      if ((!allowEmptyPending && pending == null) || _isPreviewerInactive) {
        return (result: null, fullRestart: false, didChange: false);
      }
      if (pending == .hotRestart) {
        final OperationResult? restartResult = await _performFullRestart();
        return (
          result: restartResult,
          fullRestart: restartResult != null,
          didChange: restartResult != null && restartResult.isOk,
        );
      }
      final ResidentRunner app = _widgetPreviewApp!;
      final WebDevFS? webDevFS = _webDevFS;
      final int? revisionBefore = webDevFS?.webAssetServer.webMemoryFS.revision;
      final bool assetChanged =
          app is ResidentWebRunner &&
          app.assetBundle.needsBuild(manifestPath: app.flutterProject.pubspecFile.path);
      final OperationResult result = await app.restart();
      if (result case OperationResult(
        isOk: false,
        updateFSReport: UpdateFSReport(hotReloadRejected: true),
      )) {
        logger.printStatus(kHotReloadRejectedMessage);
        final OperationResult? restartResult = await _performFullRestart();
        return (
          result: restartResult,
          fullRestart: restartResult != null,
          didChange: restartResult != null && restartResult.isOk,
        );
      }
      final int? revisionAfter = webDevFS?.webAssetServer.webMemoryFS.revision;
      if (result.isOk) {
        if (assetChanged && revisionBefore != null && revisionAfter == revisionBefore) {
          webDevFS?.webAssetServer.webMemoryFS.incrementRevision();
        }
        webDevFS?.webAssetServer.liveServer?.recordReloadCommitted(fullRestart: false);
      }
      final bool didChange =
          result.isOk &&
          (didUpdateGeneratedPreviews ||
              revisionBefore == null ||
              revisionAfter != revisionBefore ||
              assetChanged);
      return (result: result, fullRestart: false, didChange: didChange);
    });
  }

  Completer<void>? _pendingReloadCompleter;
  Future<void> _triggerReload(_PendingReload requested) async {
    _resetIdleTimer();
    // Record the requested reload type. If a task is already queued waiting for
    // [_reloadMutex], merge this request into the pending one (upgrading a
    // queued hot reload to a full hot restart if needed, and never downgrading
    // a queued hot restart) and await its completion rather than queueing
    // duplicate reload tasks on the mutex.
    final _PendingReload? queued = _pendingReload;
    _pendingReload = queued == .hotRestart ? .hotRestart : requested;
    if (queued != null) {
      await _pendingReloadCompleter?.future;
      return;
    }
    final reloadCompleter = Completer<void>();
    _pendingReloadCompleter = reloadCompleter;
    try {
      final (:OperationResult? result, :bool fullRestart, :bool didChange) =
          await _runGuardedReload(allowEmptyPending: false);
      if (result != null && result.isOk && didChange && !_isPreviewerInactive) {
        await _dtdService.postPreviewReloaded(fullRestart: fullRestart);
      }
    } on Object catch (e, st) {
      logger.printTrace('Error during widget preview reload: $e\n$st');
    } finally {
      if (identical(_pendingReloadCompleter, reloadCompleter)) {
        _pendingReloadCompleter = null;
      }
      reloadCompleter.complete();
    }
  }

  static SyncPreviewsResponse _noOpSyncResponse({
    int errorPreviewCount = 0,
    bool fullRestart = false,
  }) => SyncPreviewsResponse(
    compileSuccess: true,
    errorPreviewCount: errorPreviewCount,
    fullRestart: fullRestart,
    reloaded: false,
  );

  bool get _isPreviewerInactive => shutdownHooks.isShuttingDown || _widgetPreviewApp == null;

  /// Synchronizes workspace preview declarations from LSP, triggers an
  /// incremental reload (or fallback hot restart), and waits for the scaffold
  /// to connect if a full restart occurred or the scaffold is not yet live.
  @visibleForTesting
  Future<SyncPreviewsResponse> syncPreviews({
    Duration timeout = const Duration(milliseconds: WidgetPreviewDtdServices.kDefaultSyncTimeoutMs),
  }) async {
    if (_isPreviewerInactive) {
      return _noOpSyncResponse();
    }

    final FlutterWidgetPreviews? latestPreviews = await _lspPreviewDetector.syncPreviews();
    if (latestPreviews == null || _isPreviewerInactive) {
      return _noOpSyncResponse();
    }
    final int errorPreviewCount = latestPreviews.previews
        .where(
          (FlutterWidgetPreviewDetails p) =>
              p.packageName != null && (p.hasError || p.dependencyHasErrors),
        )
        .length;
    var didUpdateGeneratedPreviews = false;
    if (latestPreviews != _lastGeneratedPreviews) {
      didUpdateGeneratedPreviews = true;
      _lastGeneratedPreviews = latestPreviews;
      _previewCodeGenerator.populatePreviewsInGeneratedPreviewScaffold(latestPreviews);
    }

    final (:OperationResult? result, :bool fullRestart, :bool didChange) = await _runGuardedReload(
      allowEmptyPending: true,
      didUpdateGeneratedPreviews: didUpdateGeneratedPreviews,
    );

    if (result == null) {
      return _noOpSyncResponse(errorPreviewCount: errorPreviewCount, fullRestart: fullRestart);
    }

    final bool compileSuccess = result.isOk;
    final String? compileError = compileSuccess
        ? null
        : (result.message.isNotEmpty ? result.message : _kDefaultCompileErrorMessage);

    if (compileSuccess && (fullRestart || !_dtdService.scaffoldConnected)) {
      if (_isPreviewerInactive) {
        return _noOpSyncResponse(errorPreviewCount: errorPreviewCount, fullRestart: fullRestart);
      }
      try {
        await _dtdService.waitForScaffoldConnected(timeout: timeout);
      } on TimeoutException {
        return _noOpSyncResponse(errorPreviewCount: errorPreviewCount, fullRestart: fullRestart);
      }
    }

    if (compileSuccess && didChange) {
      if (_isPreviewerInactive) {
        return _noOpSyncResponse(errorPreviewCount: errorPreviewCount, fullRestart: fullRestart);
      }
      await _dtdService.postPreviewReloaded(fullRestart: fullRestart);
    }

    return SyncPreviewsResponse(
      compileError: compileError,
      compileSuccess: compileSuccess,
      errorPreviewCount: errorPreviewCount,
      fullRestart: fullRestart,
      reloaded: compileSuccess && didChange,
    );
  }

  void onHotRestartRequest() {
    logger.printStatus('Triggering restart based on request from preview environment.');
    unawaited(_triggerReload(.hotRestart));
  }

  Future<void> _onPubspecChangeDetected(String path) async {
    logger.printStatus('Triggering restart based on update to pubspec.yaml: $path');
    await _previewPubspecBuilder.populatePreviewPubspec(updatedPubspecPath: path);
    await _triggerReload(.hotRestart);
  }

  void onChangeDetected(FlutterWidgetPreviews update) {
    _lastGeneratedPreviews = update;
    _previewCodeGenerator.populatePreviewsInGeneratedPreviewScaffold(update);
    logger.printStatus('Triggering reload based on update to script: ${update.scriptUris}');
    unawaited(_triggerReload(.hotReload));
  }

  void _onNonDartFileChangeDetected(String path) {
    if (_widgetPreviewApp?.assetBundle.needsBuild() ?? false) {
      logger.printStatus('Triggering reload based on update to asset: $path');
      unawaited(_triggerReload(.hotReload));
    }
  }

  /// Configures the Dart Tooling Daemon connection.
  ///
  /// If --dtd-uri is provided, the existing DTD instance will be used. If the tool fails to
  /// connect to this URI, it will start its own DTD instance.
  ///
  /// If --dtd-uri is not provided, a DTD instance managed by the tool will be started.
  Future<void> configureDtd() async {
    final String? existingDtdUriStr = stringArg(kDtdUrl);
    Uri? existingDtdUri;
    try {
      if (existingDtdUriStr != null) {
        existingDtdUri = Uri.parse(existingDtdUriStr);
      }
    } on FormatException {
      logger.printWarning('Failed to parse value of --dtd-uri: $existingDtdUriStr.');
    }
    if (existingDtdUri != null) {
      logger.printTrace('Connecting to existing DTD instance at: $existingDtdUri...');
      await _dtdService.connect(dtdWsUri: existingDtdUri);
    }
  }

  Future<int> runPreviewEnvironment({required FlutterProject widgetPreviewScaffoldProject}) async {
    try {
      // Hold [_reloadMutex] during startup so any reload or restart requests
      // triggered while the preview scaffold is launching and establishing its
      // debug connection are gated until the previewer is ready.
      await _reloadMutex.runGuarded(() async {
        if (_shutdownRequested) {
          return;
        }
        final FeatureFlags featureFlags = runner!.featureFlags;
        // In the rare case that Flutter Web is disabled, the device manager will not return any web
        // devices which will cause us to crash.
        if (!featureFlags.isWebEnabled) {
          throwToolExit(
            'Widget Previews requires Flutter Web to be enabled. Please run '
            "'flutter config --enable-web' to enable Flutter Web and try again.",
          );
        }
        final Device device;
        if (boolArg(kWebServer)) {
          final List<Device> devices;
          try {
            // The web-server device is hidden by default, make it visible before trying to look it up.
            WebServerDevice.showWebServerDevice = true;
            devices = await _deviceManager.getDevicesById(WebServerDevice.kWebServerDeviceId);
          } finally {
            // Reset the flag to false to avoid affecting other commands.
            WebServerDevice.showWebServerDevice = false;
          }
          assert(devices.length == 1);
          device = devices.single;
        } else {
          // Since the only target supported by the widget preview scaffold is the web
          // device, only a single web device should be returned.
          final List<Device> devices = await _deviceManager.getDevices(
            filter: DeviceDiscoveryFilter(
              supportFilter:
                  DeviceDiscoverySupportFilter.excludeDevicesUnsupportedByFlutterOrProject(
                    flutterProject: widgetPreviewScaffoldProject,
                  ),
              deviceConnectionInterface: DeviceConnectionInterface.attached,
            ),
          );

          if (devices.isEmpty) {
            throwToolExit(
              boolArg(kHeadless)
                  ? kHeadlessBrowserNotFoundErrorMessage
                  : kBrowserNotFoundErrorMessage,
            );
          }
          if (devices.length > 1) {
            // Prefer Google Chrome as the target browser.
            device =
                devices.firstWhereOrNull((device) => device is GoogleChromeDevice) ?? devices.first;

            logger.printTrace(
              'Detected ${devices.length} web devices (${devices.map((e) => e.displayName).join(', ')}). '
              'Defaulting to ${device.displayName}.',
            );
          } else {
            device = devices.single;
          }
        }

        // WARNING: this log message is used by test/integration.shard/widget_preview_test_helpers.dart
        logger.printStatus('Launching the Widget Preview Scaffold on ${device.displayName}...');

        final debuggingOptions = DebuggingOptions.enabled(
          BuildInfo(
            BuildMode.debug,
            null,
            treeShakeIcons: false,
            packageConfigPath: widgetPreviewScaffoldProject.packageConfig.path,
            packageConfig: PackageConfig.parseBytes(
              widgetPreviewScaffoldProject.packageConfig.readAsBytesSync(),
              widgetPreviewScaffoldProject.packageConfig.uri,
            ),
            trackWidgetCreation: true,
            buildNativeAssets: boolArg(WidgetPreviewOptions.kBuildHooks),
            // Don't try and download canvaskit from the CDN.
            useLocalCanvasKit: true,
            includeUnsupportedPlatformLibraryStubs: true,
          ),
          platformOptions: <PlatformDebuggingOptions>[
            WebDebugConfig(
              browserFlags: getValue(WebOptions.webBrowserFlags),
              enableExpressionEvaluation: true,
              runHeadless: boolArg(kHeadless),
            ),
          ],
          devToolsServerAddress: devToolsServerAddress,
        );
        final String target = widgetPreviewScaffoldProject.directory
            .childDirectory('lib')
            .childFile('main.dart')
            .absolute
            .path;
        final FlutterDevice flutterDevice = await device.createFlutterDevice(
          buildInfo: debuggingOptions.buildInfo,
          debuggingOptions: debuggingOptions,
          flutterProject: widgetPreviewScaffoldProject,
          toolContext: toolContext,
        );

        if (boolArg(kLaunchPreviewer) && !_shutdownRequested) {
          final appStarted = Completer<void>();
          final connectionInfo = Completer<DebugConnectionInfo>();
          final liveConfig = WidgetPreviewLiveConfig(
            dtdServices: _dtdService,
            allowedOrigins: stringsArg(kWebAllowOrigin),
          );
          _widgetPreviewApp = _residentRunnerFactoryOverride != null
              ? _residentRunnerFactoryOverride(
                  flutterDevice,
                  target: target,
                  debuggingOptions: debuggingOptions,
                  flutterProject: widgetPreviewScaffoldProject,
                  projectRootPath: widgetPreviewScaffoldProject.directory.absolute.path,
                  widgetPreviewLiveConfig: liveConfig,
                )
              : ResidentWebRunner(
                  flutterDevice,
                  applicationPackageFactory: applicationPackages,
                  assetBundleFactory: _assetBundleFactory,
                  buildSystem: _buildSystem,
                  buildTargets: _buildTargets,
                  dartBuilder: _flutterHookRunner,
                  featureFlags: featureFlags,
                  toolContext: toolContext,
                  target: target,
                  debuggingOptions: debuggingOptions,
                  analytics: analytics,
                  flutterProject: widgetPreviewScaffoldProject,
                  // Explicitly provide the project root path rather than relying on the current directory
                  // as the current directory exists within $TMP. At least on MacOS, when setting the
                  // current directory to the widget_preview_scaffold project created under
                  // `/var/folders/...`, the underlying chdir call actually changes the directory to
                  // `/private/var/folders/...`. These directories are identical, but confuse the package
                  // config resolution logic.
                  // TODO(bkonyi): consider removing if we stop placing the scaffold in $TMP.
                  // See https://github.com/flutter/flutter/issues/179036
                  projectRootPath: widgetPreviewScaffoldProject.directory.absolute.path,
                  widgetPreviewLiveConfig: liveConfig,
                );
          unawaited(
            _widgetPreviewApp!.run(
              appStartedCompleter: appStarted,
              connectionInfoCompleter: connectionInfo,
            ),
          );
          await appStarted.future;
          _webDevFS?.webAssetServer.liveServer?.recordReloadCommitted(fullRestart: false);
          final Uri applicationUrl = flutterDevice.devFS!.baseUri!;
          final Uri dtdUri = _dtdService.dtdUri!;
          _webPreviewUri = applicationUrl;
          logger.sendStartedEvent(
            applicationUrl: applicationUrl,
            dtdUri: dtdUri,
            previewService: _dtdService.widgetPreviewService,
            projectRoot: _resolvedProjectRootPath,
            scaffoldService: _dtdService.widgetPreviewScaffoldService,
          );
          final DebugConnectionInfo debugConnection = await connectionInfo.future;
          final Uri? devToolsUri = devToolsServerAddress ?? debugConnection.devToolsUri;
          if (devToolsUri == null) {
            throwToolExit('Could not determine DevTools server address for the widget inspector.');
          }
          _dtdService.setDevToolsServerAddress(
            devToolsServerAddress: devToolsUri,
            applicationUri: debugConnection.wsUri!,
          );
          final bool isEphemeralHeadlessChild =
              boolArg(kHeadless) && getValue(CommonOptions.machine) && _idleTimeout == null;
          if (!_shutdownRequested) {
            if (!isEphemeralHeadlessChild) {
              writeWidgetPreviewSessionFile(
                widgetPreviewScaffoldProject.directory.childFile(
                  WidgetPreviewSessionInfo.kFileName,
                ),
                WidgetPreviewSessionInfo(
                  dtdUri: dtdUri.toString(),
                  pid: pid,
                  previewService: _dtdService.widgetPreviewService,
                  projectRoot: _resolvedProjectRootPath,
                  scaffoldService: _dtdService.widgetPreviewScaffoldService,
                  webPreviewUri: applicationUrl.toString(),
                ),
              );
              _sessionWritten = true;
            }
            _resetIdleTimer();
          }
        }
      });
    } on Exception catch (error) {
      // Clear the runner reference so any queued reload callbacks become no-ops,
      // then tear down a partially started previewer since the shutdown hook will
      // no longer see it.
      _shutdownRequested = true;
      final Future<void> exitFuture = _exitPreviewApp();
      _widgetPreviewApp = null;
      _webPreviewUri = null;
      await exitFuture;
      if (error is ToolExit) {
        rethrow;
      }
      throwToolExit(error.toString());
    }

    if (_shutdownRequested) {
      await _exitPreviewApp();
      _deleteOwnSessionFile(widgetPreviewScaffoldProject.directory);
      _widgetPreviewApp = null;
      _webPreviewUri = null;
      _exitAppFuture = null;
      return 0;
    }

    // WARNING: this log message is used by test/integration.shard/widget_preview_test_helpers.dart
    logger.printStatus('Done loading previews.');

    // Send an analytics event reporting how long it took for the widget previewer to start.
    final WidgetPreviewLaunchMode launchMode = boolArg(kHeadless)
        ? .headless
        : (boolArg(kWebServer) ? .webServer : .interactive);
    previewAnalytics
      ..reportLaunchTiming()
      ..reportLaunchMode(launchMode);

    // If _widgetPreviewApp is null --no-launch-previewer was provided so return success.
    if (_widgetPreviewApp == null) {
      return 0;
    }
    final int exitCode;
    try {
      exitCode = await _widgetPreviewApp!.waitForAppToFinish();
    } finally {
      _idleTimer?.cancel();
      _idleTimer = null;
      _deleteOwnSessionFile(widgetPreviewScaffoldProject.directory);
      final Future<void>? pendingExit = _exitAppFuture;
      // Clear the runner reference so any reload callbacks triggered after the
      // previewer exits become no-ops.
      _widgetPreviewApp = null;
      _webPreviewUri = null;
      if (pendingExit != null) {
        await pendingExit;
      }
      _exitAppFuture = null;
    }
    return exitCode;
  }
}

final class WidgetPreviewCleanCommand extends WidgetPreviewSubCommandBase {
  WidgetPreviewCleanCommand({
    required super.toolContext,
    @visibleForTesting this.sessionClientOverride,
  });

  @visibleForTesting
  final WidgetPreviewSessionClient? sessionClientOverride;

  @override
  String get description => 'Cleans up widget preview state.';

  @override
  String get name => 'clean';

  @override
  Future<FlutterCommandResult> runCommand() async {
    final FlutterProject rootProject = getRootProject();
    final Directory widgetPreviewScaffold = rootProject.widgetPreviewScaffold;
    if (widgetPreviewScaffold.existsSync()) {
      if (widgetPreviewScaffold.childFile(WidgetPreviewSessionInfo.kFileName).existsSync()) {
        await (sessionClientOverride ?? WidgetPreviewSessionClient(toolContext: toolContext))
            .stopSession(rootProject: rootProject);
      }
      final String scaffoldPath = widgetPreviewScaffold.path;
      logger.printStatus('Deleting widget preview scaffold at $scaffoldPath.');
      widgetPreviewScaffold.deleteSync(recursive: true);
    } else {
      logger.printStatus('Nothing to clean up.');
    }
    return FlutterCommandResult.success();
  }
}
