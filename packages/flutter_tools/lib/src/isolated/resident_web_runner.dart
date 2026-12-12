// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:dds/dds.dart';
import 'package:dwds/dwds.dart';
import 'package:package_config/package_config.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:vm_service/vm_service.dart' as vmservice;
import 'package:webkit_inspection_protocol/webkit_inspection_protocol.dart' hide StackTrace;

import '../application_package.dart';
import '../asset.dart';
import '../base/async_guard.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/net.dart';
import '../base/time.dart';
import '../base/utils.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../compile.dart';
import '../context/tool_context.dart';
import '../dart/language_version.dart';
import '../dart/package_map.dart';
import '../devfs.dart';
import '../device.dart';
import '../features.dart' show FeatureFlags;
import '../flutter_plugins.dart';
import '../hook_runner.dart' show FlutterHookRunner;
import '../project.dart';
import '../resident_runner.dart';
import '../run_hot.dart';
import '../vmservice.dart';
import '../web/chrome.dart';
import '../web/compile.dart';
import '../web/devfs_config.dart';
import '../web/file_generators/main_dart.dart' as main_dart;
import '../web/web_debug_config.dart';
import '../web/web_device.dart';
import '../web/web_runner.dart';
import 'devfs_web.dart';
import 'mustache_template.dart';
import 'web_expression_compiler.dart';

/// Injectable factory to create a [ResidentWebRunner].
class DwdsWebRunnerFactory extends WebRunnerFactory {
  @override
  ResidentRunner createWebRunner(
    FlutterDevice device, {
    required Analytics analytics,
    required ApplicationPackageFactory applicationPackageFactory,
    required AssetBundleFactory assetBundleFactory,
    required BuildSystem buildSystem,
    required BuildTargets buildTargets,
    required DebuggingOptions debuggingOptions,
    required FeatureFlags featureFlags,
    required FlutterProject flutterProject,
    required bool stayResident,
    required ToolContext toolContext,
    FlutterHookRunner? flutterHookRunner,
    bool machine = false,
    Map<String, Object?> platformArgs = const <String, Object?>{},
    String? target,
    UrlTunneller? urlTunneller,
  }) {
    return ResidentWebRunner(
      device,
      analytics: analytics,
      applicationPackageFactory: applicationPackageFactory,
      assetBundleFactory: assetBundleFactory,
      buildSystem: buildSystem,
      buildTargets: buildTargets,
      dartBuilder: flutterHookRunner,
      debuggingOptions: debuggingOptions,
      featureFlags: featureFlags,
      flutterProject: flutterProject,
      machine: machine,
      platformArgs: platformArgs,
      stayResident: stayResident,
      target: target,
      toolContext: toolContext,
      urlTunneller: urlTunneller,
    );
  }
}

const kExitMessage =
    'Failed to establish connection with the application '
    'instance in Chrome.\nThis can happen if the websocket connection used by the '
    'web tooling is unable to correctly establish a connection, for example due to a firewall.';

class ResidentWebRunner extends ResidentRunner {
  ResidentWebRunner(
    FlutterDevice device, {
    required super.analytics,
    required super.applicationPackageFactory,
    required super.assetBundleFactory,
    required super.buildSystem,
    required super.buildTargets,
    required super.debuggingOptions,
    required super.featureFlags,
    required this.flutterProject,
    required super.toolContext,
    super.dartBuilder,
    super.machine = false,
    this.platformArgs = const <String, Object?>{},
    super.projectRootPath,
    super.stayResident = true,
    String? target,
    this._urlTunneller,
  }) : super(
         <FlutterDevice>[device],
         target: target ?? toolContext.fs.path.join('lib', 'main.dart'),
         xcode: null,
       );

  final UrlTunneller? _urlTunneller;
  final Map<String, Object?> platformArgs;

  FlutterDevice? get flutterDevice => flutterDevices.first;
  final FlutterProject flutterProject;

  // Mapping from service name to service method.
  final _registeredMethodsForService = <String, String>{};

  // Used with the new compiler to generate a bootstrap file containing plugins
  // and platform initialization.
  Directory? _generatedEntrypointDirectory;

  // Only non-wasm debug builds of the web support the service protocol.
  @override
  late final bool supportsServiceProtocol =
      !debuggingOptions.webConfig.useWasm && isRunningDebug && _deviceIsDebuggable;

  /// Device is debuggable if not a WebServer device, or if running with
  /// --start-paused or using DWDS WebSocket connection (WebServer device).
  late final bool _deviceIsDebuggable =
      flutterDevice!.device is! WebServerDevice ||
      debuggingOptions.startPaused ||
      useDwdsWebSocketConnection;

  /// Whether a hot reload leaves the app paused until a client resumes it.
  ///
  /// The tool sets `pause_isolates_on_start` when the app is started with
  /// `--start-paused`. While it is set, DWDS pauses the app after a hot
  /// reload and sends a `PausePostRequest` event, so that a debugger can
  /// update its breakpoints before the new code runs. The reload only
  /// finishes once the app is resumed. DWDS does not pause after a hot
  /// reload over its WebSocket connection.
  bool get _reloadLeavesAppPaused =>
      debuggingOptions.startPaused &&
      debuggingOptions.debuggingEnabled &&
      !useDwdsWebSocketConnection;

  /// Resumes the app that DWDS paused at the end of a hot reload, which
  /// finishes the reload.
  ///
  /// Used when the caller did not ask to be paused after the reload, the
  /// same way the VM only pauses after a reload when asked to. Otherwise the
  /// reassemble that follows waits for a resume that a caller waiting for
  /// the reload to complete never sends.
  /// See https://github.com/flutter/flutter/issues/189432.
  Future<void> _resumeAfterReload(String isolateId) async {
    try {
      await _vmService.service.resume(isolateId);
    } on vmservice.RPCError catch (e) {
      // Another client, such as a debug adapter that also received the
      // `PausePostRequest`, may have resumed the app first.
      if (e.code != vmservice.RPCErrorKind.kIsolateMustBePaused.code) {
        rethrow;
      }
      logger.printTrace('The app was already resumed after hot reload.');
    }
  }

  /// Whether the tool launches (and therefore owns a DevTools protocol
  /// connection to) a Chromium instance for this run.
  ///
  /// This is false for non-Chromium devices and when the caller passes
  /// `no-launch-chrome` (e.g. `flutter drive`, where WebDriver launches the
  /// browser). In that case [ChromiumLauncher.connectedInstance] never
  /// completes, so nothing may wait on it.
  late final bool _toolLaunchesChromium =
      flutterDevice?.device is ChromiumDevice && platformArgs['no-launch-chrome'] != true;

  /// Chrome-based DWDS debugging requires a DevTools protocol connection to a
  /// browser launched by the tool. Otherwise, use the DWDS WebSocket
  /// connection.
  late final bool useDwdsWebSocketConnection = !_toolLaunchesChromium;

  @override
  // Web uses a different plugin registry.
  bool get generateDartPluginRegistry => false;

  @override
  bool get reloadIsRestart => debuggingOptions.webConfig.useWasm;
  @override
  bool get supportsDetach => stopAppDuringCleanup;

  ConnectionResult? _connectionResult;
  StreamSubscription<vmservice.Event>? _stdOutSub;
  StreamSubscription<vmservice.Event>? _stdErrSub;
  StreamSubscription<vmservice.Event>? _serviceSub;
  StreamSubscription<vmservice.Event>? _extensionEventSub;
  var _exited = false;
  var _isRestarting = false;
  WipConnection? _wipConnection;
  ChromiumLauncher? _chromiumLauncher;

  FlutterVmService get _vmService {
    if (_instance != null) {
      return _instance!;
    }
    final vmservice.VmService? service = _connectionResult?.vmService;
    final Uri websocketUri = Uri.parse(_connectionResult!.debugConnection!.uri);
    final Uri httpUri = _httpUriFromWebsocketUri(websocketUri);
    return _instance ??= FlutterVmService(service!, wsAddress: websocketUri, httpAddress: httpUri);
  }

  FlutterVmService? _instance;

  @override
  Future<void> cleanupAfterSignal() async {
    await _cleanup();
  }

  @override
  Future<void> cleanupAtFinish() async {
    await _cleanup();
  }

  Future<void> _cleanup() async {
    if (_exited) {
      return;
    }
    await _stdOutSub?.cancel();
    await _stdErrSub?.cancel();
    await _serviceSub?.cancel();
    await _extensionEventSub?.cancel();

    if (stopAppDuringCleanup) {
      await flutterDevice!.device!.stopApp(null);
    }

    _registeredMethodsForService.clear();
    try {
      _generatedEntrypointDirectory?.deleteSync(recursive: true);
    } on FileSystemException {
      // Best effort to clean up temp dirs.
      logger.printTrace(
        'Failed to clean up temp directory: ${_generatedEntrypointDirectory!.path}',
      );
    }
    _exited = true;
  }

  Future<void> _cleanupAndExit() async {
    await _cleanup();
    appFinished();
  }

  @override
  Future<void> stopEchoingDeviceLog() async {
    // Do nothing for ResidentWebRunner
    await flutterDevice!.stopEchoingDeviceLog();
  }

  @override
  Future<int> run({
    Completer<DebugConnectionInfo>? connectionInfoCompleter,
    Completer<void>? appStartedCompleter,
    String? route,
  }) async {
    final ApplicationPackage? package = await applicationPackageFactory.getPackageForPlatform(
      TargetPlatform.web_javascript,
      buildInfo: debuggingOptions.buildInfo,
    );
    if (package == null) {
      logger.printStatus('This application is not configured to build on the web.');
      logger.printStatus('To add web support to a project, run `flutter create .`.');
    }
    final String modeName = debuggingOptions.buildInfo.mode.friendlyName;
    logger.printStatus(
      'Launching ${getDisplayPath(target, fileSystem)} '
      'on ${flutterDevice!.device!.displayName} in $modeName mode...',
    );
    if (flutterDevice!.device is ChromiumDevice) {
      _chromiumLauncher = (flutterDevice!.device! as ChromiumDevice).chromeLauncher;
    }

    try {
      return await asyncGuard(() async {
        final WebDebugConfig webConfig = debuggingOptions.webConfig;
        final WebDevServerConfig serverConfig =
            webConfig.devServerConfig ?? const WebDevServerConfig();
        validatePort(serverConfig.port);
        final ResidentCompiler? generator = flutterDevice!.generator;
        final ExpressionCompiler? expressionCompiler =
            webConfig.enableExpressionEvaluation && generator != null
            ? WebExpressionCompiler(generator, fileSystem: fileSystem)
            : null;

        flutterDevice!.developmentShaderCompiler.configureCompiler(TargetPlatform.web_javascript);

        flutterDevice!.devFS = WebDevFS(
          packagesFilePath: packagesFilePath,
          urlTunneller: _urlTunneller,
          buildInfo: debuggingOptions.buildInfo,
          enableDwds: supportsServiceProtocol,
          ddsConfig: DartDevelopmentServiceConfiguration(
            enable: debuggingOptions.enableDds,
            port: debuggingOptions.ddsPort,
            serveDevTools: debuggingOptions.enableDevTools,
            devToolsServerAddress: debuggingOptions.devToolsServerAddress,
          ),
          entrypoint: fileSystem.file(target).uri,
          expressionCompiler: expressionCompiler,
          chromiumLauncher: _chromiumLauncher,
          useLocalCanvasKit: debuggingOptions.buildInfo.useLocalCanvasKit,
          rootDirectory: fileSystem.directory(projectRootPath),
          useDwdsWebSocketConnection: useDwdsWebSocketConnection,
          toolContext: toolContext,
          webConfig: webConfig,
        );
        Uri url = await flutterDevice!.devFS!.create();
        if (serverConfig.https?.certKeyPath != null && serverConfig.https?.certPath != null) {
          url = url.replace(scheme: 'https');
        }
        if (debuggingOptions.buildInfo.isDebug && !webConfig.useWasm) {
          await runSourceGenerators();
          final UpdateFSReport report = await _updateDevFS(fullRestart: true, resetCompiler: true);
          sendDdcCompileAnalytics(
            deprecatedJsInterop: debuggingOptions.buildInfo.deprecatedJsInterop,
            command: 'run',
            succeeded: report.success,
            analytics: analytics,
          );
          if (!report.success) {
            logger.printError('Failed to compile application.');
            appFailedToStart();
            return 1;
          }
          flutterDevice!.generator!.accept();
          cacheInitialDillCompilation();
        } else {
          final webBuilder = WebBuilder(
            analytics: analytics,
            buildSystem: buildSystem,
            buildTargets: buildTargets,
            featureFlags: featureFlags,
            toolContext: toolContext,
          );
          await webBuilder.buildWeb(
            flutterProject,
            target,
            debuggingOptions.buildInfo,
            compilerConfigs: <WebCompilerConfig>[_compilerConfig],
            webDefines: webConfig.webDefines,
          );
        }
        final webDevFS = flutterDevice!.devFS! as WebDevFS;
        final bool useDebugExtension =
            flutterDevice!.device is WebServerDevice && debuggingOptions.startPaused;
        // Listen for connected apps early and then await this `Future` later
        // when we attach.
        final Future<ConnectionResult?>? connectDebug = supportsServiceProtocol
            ? webDevFS.connect(useDebugExtension)
            : null;
        // Unpause incoming HTTP requests now that:
        // 1. Initial compilation has finished and WebMemoryFS has received the
        //    compiled modules and merged metadata (preventing DWDS from memoizing
        //    an empty module list).
        // 2. `webDevFS.connect()` has begun listening for connected applications
        //    so early connections are not dropped.
        webDevFS.markReady();
        await flutterDevice!.device!.startApp(
          package,
          mainPath: target,
          debuggingOptions: debuggingOptions,
          platformArgs: <String, Object?>{...platformArgs, 'uri': url.toString()},
        );
        return attach(
          connectionInfoCompleter: connectionInfoCompleter,
          appStartedCompleter: appStartedCompleter,
          connectDebug: connectDebug,
        );
      });
    } on WebSocketException catch (error, stackTrace) {
      appFailedToStart();
      logger.printError(error.toString(), stackTrace: stackTrace);
      throwToolExit(kExitMessage);
    } on ChromeDebugException catch (error, stackTrace) {
      appFailedToStart();
      logger.printError(error.toString(), stackTrace: stackTrace);
      throwToolExit(kExitMessage);
    } on AppConnectionException catch (error, stackTrace) {
      appFailedToStart();
      logger.printError(error.toString(), stackTrace: stackTrace);
      throwToolExit(kExitMessage);
    } on SocketException catch (error, stackTrace) {
      appFailedToStart();
      logger.printError(error.toString(), stackTrace: stackTrace);
      throwToolExit(kExitMessage);
    } on HttpException catch (error, stackTrace) {
      appFailedToStart();
      logger.printError(error.toString(), stackTrace: stackTrace);
      throwToolExit(kExitMessage);
    } on TimeoutException catch (error, stackTrace) {
      appFailedToStart();
      logger.printError(
        'Failed to establish connection with the web debug service: $error',
        stackTrace: stackTrace,
      );
      throwToolExit('Failed to connect to the web debug service.');
    } on DartDevelopmentServiceException catch (error, stackTrace) {
      // The application may have started shutting down before DDS was able to finish establishing
      // its connection to DWDS. Don't treat this as an unhandled exception.
      appFailedToStart();
      if (error.errorCode != DartDevelopmentServiceException.failedToStartError) {
        logger.printError(error.message, stackTrace: stackTrace);
      }
      throwToolExit(kExitMessage);
    } on Exception {
      appFailedToStart();
      rethrow;
    }
  }

  WebCompilerConfig get _compilerConfig {
    if (debuggingOptions.webConfig.useWasm) {
      return WasmCompilerConfig(renderer: debuggingOptions.webConfig.renderer);
    }
    return JsCompilerConfig.run(
      nativeNullAssertions: debuggingOptions.webConfig.nativeNullAssertions,
      renderer: debuggingOptions.webConfig.renderer,
      deprecatedJsInterop: debuggingOptions.buildInfo.deprecatedJsInterop,
    );
  }

  /// Handles the no clients available scenario gracefully.
  OperationResult _handleNoClientsAvailable() {
    logger.printStatus(kNoClientConnectedMessage);
    return OperationResult.ok;
  }

  @override
  Future<OperationResult> restart({
    bool fullRestart = false,
    bool? pause = false,
    String? reason,
    bool benchmarkMode = false,
  }) async {
    if (_exited) {
      return OperationResult(1, 'Application has exited.');
    }
    if (_isRestarting) {
      return OperationResult(1, 'A restart is already in progress.');
    }
    _isRestarting = true;
    final SystemClock systemClock = toolContext.systemClock;
    final DateTime start = systemClock.now();
    final Status status;
    if (fullRestart) {
      status = logger.startProgress('Performing hot restart...', progressId: 'hot.restart');
    } else {
      status = logger.startProgress('Performing hot reload...', progressId: 'hot.reload');
    }

    final String targetPlatform = TargetPlatform.web_javascript.getName();
    final String sdkName;
    // Will be null if there is no report.
    final UpdateFSReport? report;
    // Both will be null when not assigned.
    Duration? reloadDuration;
    Duration? reassembleDuration;
    try {
      sdkName = await flutterDevice!.device!.sdkNameAndVersion;

      if (debuggingOptions.buildInfo.isDebug && !debuggingOptions.webConfig.useWasm) {
        await runSourceGenerators();
        // Don't reset the resident compiler for web, since the extra recompile is
        // wasteful.
        report = await _updateDevFS(fullRestart: fullRestart, resetCompiler: false);
        if (report.success) {
          flutterDevice!.generator!.accept();
        } else {
          await flutterDevice!.generator!.reject();
          if (report.hotReloadRejected) {
            // We cannot capture the reason why the reload was rejected as it may
            // contain user information.
            analytics.send(
              Event.hotRunnerInfo(
                label: 'reload-reject',
                targetPlatform: targetPlatform,
                sdkName: sdkName,
                emulator: false,
                fullRestart: fullRestart,
              ),
            );
          }
          return OperationResult(1, 'Failed to recompile application.', updateFSReport: report);
        }
      } else {
        report = null;
        try {
          final webBuilder = WebBuilder(
            analytics: analytics,
            buildSystem: buildSystem,
            buildTargets: buildTargets,
            featureFlags: featureFlags,
            toolContext: toolContext,
          );
          await webBuilder.buildWeb(
            flutterProject,
            target,
            debuggingOptions.buildInfo,
            compilerConfigs: <WebCompilerConfig>[_compilerConfig],
            webDefines: debuggingOptions.webConfig.webDefines,
          );
        } on ToolExit {
          return OperationResult(1, 'Failed to recompile application.');
        }
      }

      if (supportsServiceProtocol && _connectionResult == null) {
        return _handleNoClientsAvailable();
      }

      try {
        if (!_deviceIsDebuggable) {
          logger.printStatus('Recompile complete. Page requires refresh.');
        } else if (isRunningDebug) {
          if (fullRestart) {
            // If the hot-restart service extension method is registered, then use
            // it. Otherwise, default to calling "hotRestart" without a namespace.
            final String hotRestartMethod =
                _registeredMethodsForService['hotRestart'] ?? 'hotRestart';

            try {
              await _vmService.service.callMethod(hotRestartMethod);
            } on vmservice.RPCError catch (e) {
              // DWDS throws an RPC error with kIsolateCannotReload code when there are no
              // browser clients currently connected during a hot restart operation.

              // TODO(61757): Remove this temporary workaround once vm_service is fixed.
              // There's a bug in vm_service where it re-encodes RPCErrors as kServerError
              // instead of preserving the original error code. Until that's fixed, we need
              // to check for both kIsolateCannotReload and kServerError for this method.
              if (e.callingMethod == hotRestartMethod &&
                  (e.code == vmservice.RPCErrorKind.kIsolateCannotReload.code ||
                      e.code == vmservice.RPCErrorKind.kServerError.code)) {
                return _handleNoClientsAvailable();
              }
              // Re-throw other RPC errors
              rethrow;
            }
          } else {
            final DateTime reloadStart = systemClock.now();
            final vmservice.VM vm = await _vmService.service.getVM();
            final String hotReloadMethod =
                _registeredMethodsForService['reloadSources'] ?? 'reloadSources';

            // Check if there are any isolates available
            if (vm.isolates == null || vm.isolates!.isEmpty) {
              logger.printTrace('No isolates available for hot reload');
              return _handleNoClientsAvailable();
            }

            final String isolateId = vm.isolates!.first.id!;
            vmservice.ReloadReport report;
            try {
              report = await _vmService.service.reloadSources(isolateId);
            } on vmservice.RPCError catch (e) {
              // DWDS throws an RPC error with kIsolateCannotReload code when there are no
              // browser clients currently connected during a hot reload operation.
              if (e.callingMethod == hotReloadMethod &&
                  e.code == vmservice.RPCErrorKind.kIsolateCannotReload.code) {
                return _handleNoClientsAvailable();
              }
              // Re-throw other RPC errors
              rethrow;
            }

            reloadDuration = systemClock.now().difference(reloadStart);
            final contents = ReloadReportContents.fromReloadReport(report);
            final bool success = contents.success ?? false;
            if (!success) {
              // Rejections happen at compile-time for the web, so in theory,
              // nothing should go wrong here. However, if DWDS or the DDC runtime
              // has some internal error, we should still surface it to make
              // debugging easier.
              var reloadFailedMessage = 'Hot reload failed:';
              logger.printError(reloadFailedMessage);
              for (final ReasonForCancelling reason in contents.notices) {
                reloadFailedMessage += reason.toString();
                logger.printError(reason.toString());
              }
              return OperationResult(1, reloadFailedMessage);
            }
            if (_reloadLeavesAppPaused && pause != true) {
              await _resumeAfterReload(isolateId);
            }
            await evictDirtyAssets();
            String? failedReassemble;
            final DateTime reassembleStart = systemClock.now();
            await _vmService
                .flutterReassemble(isolateId: null)
                .then(
                  (Object? o) => o,
                  onError: (Object error, StackTrace stackTrace) {
                    failedReassemble = 'Reassembling failed: $error\n$stackTrace';
                    logger.printError(failedReassemble!);
                  },
                );
            reassembleDuration = systemClock.now().difference(reassembleStart);
            if (failedReassemble != null) {
              return OperationResult(1, failedReassemble!);
            }
          }
        } else {
          // On non-debug builds, a hard refresh is required to ensure the
          // up to date sources are loaded.
          await _wipConnection?.sendCommand('Page.reload', <String, Object>{
            'ignoreCache': !debuggingOptions.buildInfo.isDebug,
          });
        }
      } on Exception catch (err) {
        return OperationResult(1, err.toString(), fatal: true);
      }
    } finally {
      _isRestarting = false;
      status.stop();
    }

    final Duration elapsed = systemClock.now().difference(start);
    final String elapsedMS = getElapsedAsMilliseconds(elapsed);
    logger.printStatus('${fullRestart ? 'Restarted' : 'Reloaded'} application in $elapsedMS.');

    if (fullRestart) {
      for (final FlutterDevice? device in flutterDevices) {
        unawaited(device?.handleHotRestart());
      }
    }

    // Don't track restart times for dart2js builds or web-server devices.
    if (debuggingOptions.buildInfo.isDebug && _deviceIsDebuggable) {
      if (fullRestart) {
        analytics.send(
          Event.timing(
            workflow: 'hot',
            variableName: 'web-incremental-restart',
            elapsedMilliseconds: elapsed.inMilliseconds,
          ),
        );
        analytics.send(
          Event.hotRunnerInfo(
            label: 'restart',
            targetPlatform: targetPlatform,
            sdkName: sdkName,
            emulator: false,
            fullRestart: true,
            reason: reason,
            overallTimeInMs: elapsed.inMilliseconds,
            syncedBytes: report?.syncedBytes,
            invalidatedSourcesCount: report?.invalidatedSourcesCount,
            transferTimeInMs: report?.transferDuration.inMilliseconds,
            compileTimeInMs: report?.compileDuration.inMilliseconds,
            findInvalidatedTimeInMs: report?.findInvalidatedDuration.inMilliseconds,
            scannedSourcesCount: report?.scannedSourcesCount,
          ),
        );
      } else {
        analytics.send(
          Event.timing(
            workflow: 'hot',
            variableName: 'reload',
            elapsedMilliseconds: elapsed.inMilliseconds,
          ),
        );
        analytics.send(
          Event.hotRunnerInfo(
            label: 'reload',
            targetPlatform: targetPlatform,
            sdkName: sdkName,
            emulator: false,
            fullRestart: false,
            reason: reason,
            overallTimeInMs: elapsed.inMilliseconds,
            syncedBytes: report?.syncedBytes,
            invalidatedSourcesCount: report?.invalidatedSourcesCount,
            transferTimeInMs: report?.transferDuration.inMilliseconds,
            compileTimeInMs: report?.compileDuration.inMilliseconds,
            findInvalidatedTimeInMs: report?.findInvalidatedDuration.inMilliseconds,
            scannedSourcesCount: report?.scannedSourcesCount,
            reassembleTimeInMs: reassembleDuration?.inMilliseconds,
            reloadVMTimeInMs: reloadDuration?.inMilliseconds,
          ),
        );
      }
    }
    return OperationResult.ok;
  }

  // Flutter web projects need to include a generated main entrypoint to call the
  // appropriate bootstrap method and inject plugins.
  // Keep this in sync with build_system/targets/web.dart.
  Future<Uri> _generateEntrypoint(Uri mainUri, PackageConfig? packageConfig) async {
    File? result = _generatedEntrypointDirectory?.childFile('web_entrypoint.dart');
    if (_generatedEntrypointDirectory == null) {
      _generatedEntrypointDirectory ??= fileSystem.systemTempDirectory.createTempSync(
        'flutter_tools.',
      )..createSync();
      result = _generatedEntrypointDirectory!.childFile('web_entrypoint.dart');

      // Generates the generated_plugin_registrar
      await injectBuildTimePluginFilesForWebPlatform(
        flutterProject,
        destination: _generatedEntrypointDirectory!,
        logger: logger,
        templateRenderer: const MustacheTemplateRenderer(),
      );
      // The below works because `injectBuildTimePluginFiles` is configured to write
      // the web_plugin_registrant.dart file alongside the generated main.dart
      const generatedImport = 'web_plugin_registrant.dart';

      Uri? importedEntrypoint = packageConfig!.toPackageUriForWorkspace(mainUri);
      // Special handling for entrypoints that are not under lib, such as test scripts.
      if (importedEntrypoint == null) {
        final String parent = fileSystem.file(mainUri).parent.path;
        flutterDevices.first.generator!
          ..addFileSystemRoot(parent)
          ..addFileSystemRoot(fileSystem.directory('test').absolute.path);
        importedEntrypoint = Uri(
          scheme: 'org-dartlang-app',
          host: '',
          path: '/${mainUri.pathSegments.last}',
        );
      }
      final LanguageVersion languageVersion = determineLanguageVersion(
        fileSystem.file(mainUri),
        packageConfig[flutterProject.manifest.appName],
        cache.flutterRoot,
      );

      final String entrypoint = main_dart.generateMainDartFile(
        importedEntrypoint.toString(),
        languageVersion: languageVersion,
        pluginRegistrantEntrypoint: generatedImport,
      );

      result.writeAsStringSync(entrypoint);
    }
    return result!.absolute.uri;
  }

  Future<UpdateFSReport> _updateDevFS({
    required bool fullRestart,
    required bool resetCompiler,
  }) async {
    final bool isFirstUpload = !assetBundle.wasBuiltOnce();
    final bool rebuildBundle = assetBundle.needsBuild(
      manifestPath: flutterProject.pubspecFile.path,
    );
    if (rebuildBundle) {
      logger.printTrace('Updating assets');
      final int result = await assetBundle.build(
        flutterHookResult: await dartBuilder?.runHooks(
          targetPlatform: TargetPlatform.web_javascript,
          environment: environment,
          logger: logger,
        ),
        manifestPath: flutterProject.pubspecFile.path,
        packageConfigPath: debuggingOptions.buildInfo.packageConfigPath,
        targetPlatform: TargetPlatform.web_javascript,
      );
      if (result != 0) {
        return UpdateFSReport();
      }
    }
    final projectFileInvalidator = ProjectFileInvalidator(
      fileSystem: fileSystem,
      platform: platform,
      logger: logger,
    );
    final InvalidationResult invalidationResult = await projectFileInvalidator.findInvalidated(
      lastCompiled: flutterDevice!.devFS!.lastCompiled,
      urisToMonitor: flutterDevice!.devFS!.sources,
      packagesPath: packagesFilePath,
      packageConfig:
          flutterDevice!.devFS!.lastPackageConfig ?? debuggingOptions.buildInfo.packageConfig,
    );
    final Status devFSStatus = logger.startProgress(
      'Waiting for connection from debug service on '
      '${flutterDevice!.device!.displayName}...',
    );
    final UpdateFSReport report = await flutterDevice!.devFS!.update(
      mainUri: await _generateEntrypoint(
        fileSystem.file(mainPath).absolute.uri,
        invalidationResult.packageConfig,
      ),
      target: target,
      bundle: assetBundle,
      bundleFirstUpload: isFirstUpload,
      generator: flutterDevice!.generator!,
      fullRestart: fullRestart,
      resetCompiler: resetCompiler,
      dillOutputPath: dillOutputPath,
      pathToReload: getReloadPath(resetCompiler: resetCompiler, swap: false),
      invalidatedFiles: invalidationResult.uris!,
      packageConfig: invalidationResult.packageConfig!,
      trackWidgetCreation: debuggingOptions.buildInfo.trackWidgetCreation,
      shaderCompiler: flutterDevice!.developmentShaderCompiler,
    );
    devFSStatus.stop();
    logger.printTrace('Synced ${getSizeAsPlatformMB(report.syncedBytes)}.');
    return report;
  }

  @override
  Future<int> attach({
    Completer<DebugConnectionInfo>? connectionInfoCompleter,
    Completer<void>? appStartedCompleter,
    Future<ConnectionResult?>? connectDebug,
    bool needsFullRestart = true,
  }) async {
    if (_chromiumLauncher != null && _toolLaunchesChromium) {
      final Chromium chrome = await _chromiumLauncher!.connectedInstance;
      final ChromeTab? chromeTab = await getChromeTabGuarded(
        chrome.chromeConnection,
        (ChromeTab chromeTab) {
          return !chromeTab.url.startsWith('chrome-extension');
        },
        retryFor: const Duration(seconds: 5),
        onIoError: (Object error, StackTrace stackTrace) {
          // We were unable to unable to communicate with Chrome.
          logger.printError(error.toString(), stackTrace: stackTrace);
        },
      );
      if (chromeTab == null) {
        appFailedToStart();
        throwToolExit('Failed to connect to Chrome instance.');
      }
      _wipConnection = await chromeTab.connect();
    }
    if (supportsServiceProtocol) {
      assert(connectDebug != null);
      unawaited(
        connectDebug!.then((connectionResult) async {
          _connectionResult = connectionResult;
          final DebugConnection debugConnection = connectionResult!.debugConnection!;
          unawaited(debugConnection.onDone.whenComplete(_cleanupAndExit));

          void onLogEvent(vmservice.Event event) {
            final String message = processVmServiceMessage(event);
            logger.printStatus(message);
          }

          // This flag is needed to manage breakpoints properly.
          if (debuggingOptions.startPaused && debuggingOptions.debuggingEnabled) {
            try {
              final vmservice.Response result = await _vmService.service.setFlag(
                'pause_isolates_on_start',
                'true',
              );
              if (result is! vmservice.Success) {
                logger.printError('setFlag failure: $result');
              }
            } on Exception catch (e) {
              logger.printError(
                'Failed to set pause_isolates_on_start=true, proceeding. '
                'Error: $e',
              );
            }
          }

          _stdOutSub = _vmService.service.onStdoutEvent.listen(onLogEvent);
          _stdErrSub = _vmService.service.onStderrEvent.listen(onLogEvent);
          _serviceSub = _vmService.service.onServiceEvent.listen(_onServiceEvent);
          try {
            await _vmService.service.streamListen(vmservice.EventStreams.kStdout);
          } on vmservice.RPCError {
            // It is safe to ignore this error because we expect an error to be
            // thrown if we're already subscribed.
          }
          try {
            await _vmService.service.streamListen(vmservice.EventStreams.kStderr);
          } on vmservice.RPCError {
            // It is safe to ignore this error because we expect an error to be
            // thrown if we're already subscribed.
          }
          try {
            await _vmService.service.streamListen(vmservice.EventStreams.kService);
          } on vmservice.RPCError {
            // It is safe to ignore this error because we expect an error to be
            // thrown if we're already subscribed.
          }
          try {
            await _vmService.service.streamListen(vmservice.EventStreams.kIsolate);
          } on vmservice.RPCError {
            // It is safe to ignore this error because we expect an error to be
            // thrown if we're not already subscribed.
          }
          final Device device = flutterDevice!.device!;
          await setUpVmService(
            reloadSources: (String isolateId, {bool? force, bool? pause}) async {
              await restart(pause: pause);
            },
            device: device,
            flutterProject: flutterProject,
            flutterVersion: flutterVersion,
            printStructuredErrorLogMethod: printStructuredErrorLog,
            vmService: _vmService.service,
          );

          final Uri websocketUri = Uri.parse(debugConnection.uri);
          flutterDevice!.vmService = _vmService;
          if (debugConnection.devToolsUri != null) {
            (flutterDevice!.device! as WebDevice).devToolsUri = Uri.parse(
              debugConnection.devToolsUri!,
            );
          }

          // Run main immediately if the app is not started paused or if there
          // is no debugger attached. Otherwise, runMain when a resume event
          // is received.
          if (!debuggingOptions.startPaused || !supportsServiceProtocol) {
            _connectionResult!.appConnection!.runMain();
          } else {
            late StreamSubscription<void> resumeSub;
            resumeSub = _vmService.service.onDebugEvent.listen((vmservice.Event event) {
              if (event.type == vmservice.EventKind.kResume) {
                _connectionResult!.appConnection!.runMain();
                resumeSub.cancel();
              }
            });
          }

          if (debuggingOptions.vmserviceOutFile != null) {
            fileSystem.file(debuggingOptions.vmserviceOutFile)
              ..createSync(recursive: true)
              ..writeAsStringSync(websocketUri.toString());
          }
          // TODO(bkonyi): consider removing this log message and using only the standard VM
          // service message instead.
          logger.printStatus('Debug service listening on $websocketUri');
          final connectionInfo = DebugConnectionInfo(
            wsUri: websocketUri,
            devToolsUri: debugConnection.devToolsUri?.toUri(),
            dtdUri: debugConnection.dtdUri?.toUri(),
          );
          printDebuggerList(connectionInfo: connectionInfo);
          connectionInfoCompleter?.complete(connectionInfo);
        }),
      );
    } else {
      connectionInfoCompleter?.complete(DebugConnectionInfo());
    }

    appStartedCompleter?.complete();
    if (stayResident) {
      await waitForAppToFinish();
    } else {
      await stopEchoingDeviceLog();
      await exitApp();
    }
    await cleanupAtFinish();
    return 0;
  }

  @override
  Future<void> exitApp() async {
    if (stopAppDuringCleanup) {
      await flutterDevice!.exitApps();
    }
    appFinished();
  }

  void _onServiceEvent(vmservice.Event e) {
    if (e.kind == vmservice.EventKind.kServiceRegistered) {
      final String serviceName = e.service!;
      _registeredMethodsForService[serviceName] = e.method!;
    }

    if (e.kind == vmservice.EventKind.kServiceUnregistered) {
      final String serviceName = e.service!;
      _registeredMethodsForService.remove(serviceName);
    }
  }
}

Uri _httpUriFromWebsocketUri(Uri websocketUri) {
  const wsPath = '/ws';
  String path = websocketUri.path;
  if (path.endsWith(wsPath)) {
    path = path.substring(0, path.length - wsPath.length);
  }
  return websocketUri.replace(scheme: 'http', path: path);
}
