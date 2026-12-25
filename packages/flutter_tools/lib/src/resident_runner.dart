// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import 'android/android_device.dart';
import 'android/application_package.dart';
import 'application_package.dart';
import 'artifacts.dart';
import 'asset.dart';
import 'base/command_help.dart';
import 'base/common.dart';
import 'base/config.dart';
import 'base/dds.dart';
import 'base/file_system.dart';
import 'base/io.dart' as io;
import 'base/logger.dart';
import 'base/os.dart';
import 'base/platform.dart';
import 'base/process.dart';
import 'base/signals.dart';
import 'base/terminal.dart';
import 'base/time.dart';
import 'base/utils.dart';
import 'base/version.dart';
import 'build_info.dart';
import 'build_system/build_system.dart';
import 'build_system/build_targets.dart';
import 'build_system/tools/shader_compiler.dart';
import 'bundle.dart';
import 'cache.dart';
import 'compile.dart';
import 'devfs.dart';
import 'device.dart';
import 'experimental/extension_device_manager.dart';
import 'features.dart' show FeatureFlags;
import 'hook_runner.dart' show FlutterHookRunner;
import 'ios/application_package.dart';
import 'ios/devices.dart';
import 'macos/xcode.dart';
import 'project.dart';
import 'run_cold.dart';
import 'run_hot.dart';
import 'version.dart';
import 'vmservice.dart';
import 'web/compile.dart';
import 'windows/visual_studio.dart';

const kNoClientConnectedMessage = 'Recompile complete. No client connected.';

/// Dependencies required by [FlutterDevice].
abstract interface class FlutterDeviceContext
    implements
        DevFSContext,
        FlutterProjectFactoryProvider,
        FlutterVersionProvider,
        PlatformProvider,
        ShutdownHooksProvider {}

/// Dependencies required by [Device.createFlutterDevice] and web-backed
/// [FlutterDevice] implementations.
abstract interface class FlutterDeviceFactoryContext
    implements FlutterDeviceContext, WebDevFSContext {}

/// Dependencies required by [ResidentRunner].
abstract interface class ResidentRunnerContext
    implements
        ApplicationPackageFactoryProvider,
        AssetBundleFactoryProvider,
        OperatingSystemUtilsProvider,
        OutputPreferencesProvider,
        SystemClockProvider,
        VisualStudioProvider,
        WebCompileContext,
        XcodeProvider {}

class FlutterDevice {
  FlutterDevice(
    this.device, {
    required this.buildInfo,
    required this.context,
    required this.developmentShaderCompiler,
    required this.generator,
    required this.targetPlatform,
    @visibleForTesting this.logFlushDelay = const Duration(milliseconds: 500),
    this.userIdentifier,
    @visibleForTesting this._vmServiceConnector = connectToVmService,
  });

  static const _kDevFsDestroyTimeout = Duration(milliseconds: 250);

  final Duration logFlushDelay;

  /// Creates the [DevelopmentShaderCompiler] and optional [ResidentCompiler]
  /// for [device] and [buildInfo].
  static Future<
    ({
      DevelopmentShaderCompiler developmentShaderCompiler,
      ResidentCompiler? generator,
      TargetPlatform targetPlatform,
    })
  >
  createCompilers(
    Device device, {
    required BuildInfo buildInfo,
    required FlutterDeviceContext context,
    bool createGenerator = true,
    ResidentCompilerFactory residentCompilerFactory = const ResidentCompilerFactory(),
    TargetModel? targetModelOverride,
  }) async {
    final FlutterDeviceContext(
      :Artifacts artifacts,
      :Config config,
      :FileSystem fs,
      :Logger logger,
      :Platform platform,
      :ProcessManager processManager,
      :ShutdownHooks shutdownHooks,
    ) = context;

    final TargetPlatform targetPlatform = await device.targetPlatform;
    final developmentShaderCompiler = DevelopmentShaderCompiler(
      shaderCompiler: ShaderCompiler(
        artifacts: artifacts,
        logger: logger,
        processManager: processManager,
        fileSystem: fs,
        platform: platform,
      ),
      fileSystem: fs,
      logger: logger,
    );
    final ResidentCompiler? generator = createGenerator
        ? residentCompilerFactory.create(
            artifacts: artifacts,
            processManager: processManager,
            logger: logger,
            fileSystem: fs,
            platform: platform,
            shutdownHooks: shutdownHooks,
            config: config,
            targetPlatform: targetPlatform,
            buildInfo: buildInfo,
            targetModelOverride: targetModelOverride,
          )
        : null;
    return (
      developmentShaderCompiler: developmentShaderCompiler,
      generator: generator,
      targetPlatform: targetPlatform,
    );
  }

  /// Creates a standard [FlutterDevice] backed by the default [ResidentCompiler]
  /// and [DevelopmentShaderCompiler].
  static Future<FlutterDevice> createDefault(
    Device device, {
    required BuildInfo buildInfo,
    required FlutterDeviceContext context,
    ResidentCompilerFactory residentCompilerFactory = const ResidentCompilerFactory(),
    TargetModel? targetModelOverride,
    String? userIdentifier,
  }) async {
    final (
      :DevelopmentShaderCompiler developmentShaderCompiler,
      :ResidentCompiler? generator,
      :TargetPlatform targetPlatform,
    ) = await createCompilers(
      device,
      buildInfo: buildInfo,
      context: context,
      residentCompilerFactory: residentCompilerFactory,
      targetModelOverride: targetModelOverride,
    );
    return FlutterDevice(
      device,
      buildInfo: buildInfo,
      context: context,
      developmentShaderCompiler: developmentShaderCompiler,
      generator: generator,
      targetPlatform: targetPlatform,
      userIdentifier: userIdentifier,
    );
  }

  final TargetPlatform targetPlatform;
  final Device? device;
  final ResidentCompiler? generator;
  final BuildInfo buildInfo;
  @protected
  final FlutterDeviceContext context;
  final String? userIdentifier;
  final DevelopmentShaderCompiler developmentShaderCompiler;
  final VMServiceConnector _vmServiceConnector;

  DevFSWriter? devFSWriter;
  Future<Uri>? vmServiceUri;
  FlutterVmService? vmService;
  DevFS? devFS;
  ApplicationPackage? package;
  StreamSubscription<String>? _loggingSubscription;

  /// Whether this device is waiting for a VM Service URI.
  bool get isWaitingForVmService => vmService == null && vmServiceUri != null;

  /// If the [reloadSources] parameter is not null the 'reloadSources' service
  /// will be registered.
  /// The 'reloadSources' service can be used by other Service Protocol clients
  /// connected to the VM (e.g. VmService) to request a reload of the source
  /// code of the running application (a.k.a. HotReload).
  /// The 'compileExpression' service can be used to compile user-provided
  /// expressions requested during debugging of the application.
  /// This ensures that the reload process follows the normal orchestration of
  /// the Flutter Tools and not just the VM internal service.
  Future<void> connect({
    required Uri vmServiceUri,
    ReloadSources? reloadSources,
    Restart? restart,
    CompileExpression? compileExpression,
    PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
    required DebuggingOptions debuggingOptions,
  }) async {
    final FlutterDeviceContext(
      :Artifacts artifacts,
      :FlutterVersion flutterVersion,
      :FileSystem fs,
      :Logger logger,
      :FlutterProjectFactory projectFactory,
    ) = context;
    this.vmServiceUri ??= Future<Uri>.value(vmServiceUri);
    // FYI, this message is used as a sentinel in tests.
    logger.printTrace('Connecting to service protocol: $vmServiceUri');
    var existingDds = false;
    FlutterVmService? service;
    if (debuggingOptions.enableDds) {
      const kMaxAttempts = 3;
      for (var attempts = 1; attempts <= kMaxAttempts; ++attempts) {
        // First check if the VM service is actually listening on vmServiceUri as
        // this may not be the case when scraping logcat for URIs. If this URI is
        // from an old application instance, we shouldn't try and start DDS.
        try {
          service = await _vmServiceConnector(vmServiceUri, logger: logger);
          await service.dispose();
          break;
        } on vm_service.RPCError catch (e) {
          if (!e.isConnectionDisposedException) {
            logger.printTrace('Fail to connect to service protocol: $vmServiceUri: $e');
            rethrow;
          }
          // It's possible (but unlikely) that two DDS instances can try and start at the same
          // time (e.g., a "flutter run" is initiated while an existing "flutter attach" is
          // waiting for a target to attach to). This can lead to the initial VM service connection
          // failing for one of the processes when the VM service disconnects it after the other
          // instance successfully invoked the "_yieldControlToDDS" RPC.
          //
          // To handle this, we retry connecting to the VM service, which should successfully
          // be redirected to the DDS instance.
          //
          // See https://github.com/flutter/flutter/issues/169265 for details.
          if (attempts == kMaxAttempts) {
            logger.printTrace(
              'Failed to make initial connection to VM Service (attempt $attempts of $kMaxAttempts).',
            );
            logger.printTrace('Fail to connect to service protocol: $vmServiceUri: $e');
            throw Exception('failed to connect to $vmServiceUri $e');
          }
          // Exponential backoff.
          final int backoffPeriod = (1 << (attempts - 1)) * 100;
          logger.printTrace(
            'Failed to make initial connection to VM Service (attempt $attempts of $kMaxAttempts). '
            'Retrying in ${backoffPeriod}ms...',
          );
          await Future<void>.delayed(Duration(milliseconds: backoffPeriod));
        } on Exception catch (e) {
          logger.printTrace('Fail to connect to service protocol: $vmServiceUri: $e');
          rethrow;
        }
      }

      for (var attempts = 1; attempts <= kMaxAttempts; ++attempts) {
        // This try block is meant to catch errors that occur during DDS startup
        // (e.g., failure to bind to a port, failure to connect to the VM service,
        // attaching to a VM service with existing clients, etc.).
        try {
          await device!.dds.startDartDevelopmentServiceFromDebuggingOptions(
            vmServiceUri,
            artifacts: artifacts,
            debuggingOptions: debuggingOptions,
            appName:
                'Kind: Flutter - Device: ${device!.displayName} - '
                'Package: ${projectFactory.fromDirectory(fs.currentDirectory).manifest.appName}',
          );
          break;
        } on DartDevelopmentServiceException catch (e) {
          if (e.errorCode == DartDevelopmentServiceException.existingDdsInstanceError) {
            existingDds = true;
            break;
          }
          // It's possible (but unlikely) that two DDS instances can try and start at the same
          // time (e.g., a "flutter run" is initiated while an existing "flutter attach" is
          // waiting for a target to attach to). This leads to DDS failing to initialize for
          // one of the processes when the VM service disconnects it after the other instance
          // successfully invoked the "_yieldControlToDDS" RPC.
          //
          // To handle this, we retry to start DDS after a short delay, which should result in
          // an existingDdsInstanceError if the failure to start was due to a startup race.
          //
          // See https://github.com/flutter/flutter/issues/169265 for details.
          if (attempts == kMaxAttempts) {
            logger.printTrace('Failed to start DDS (attempt $attempts of $kMaxAttempts).');
            logger.printTrace('Fail to connect to service protocol: $vmServiceUri: $e');
            throw Exception('failed to connect to $vmServiceUri $e');
          }
          // Exponential backoff.
          final int backoffPeriod = (1 << (attempts - 1)) * 100;
          logger.printTrace(
            'Failed to start DDS (attempt $attempts of $kMaxAttempts). '
            'Retrying in ${backoffPeriod}ms...',
          );
          await Future<void>.delayed(Duration(milliseconds: backoffPeriod));
        } on ToolExit {
          rethrow;
        } on Exception catch (e) {
          logger.printTrace('Fail to connect to service protocol: $vmServiceUri: $e');
          throw Exception('failed to connect to $vmServiceUri $e');
        }
      }
    }
    // This second try block handles cases where the VM service connection goes down
    // before flutter_tools connects to DDS. The DDS `done` future completes when DDS
    // shuts down, including after an error. If `done` completes before `connectToVmService`,
    // something went wrong that caused DDS to shutdown early.
    try {
      service = await Future.any<dynamic>(<Future<dynamic>>[
        _vmServiceConnector(
          debuggingOptions.enableDds ? (device!.dds.uri ?? vmServiceUri) : vmServiceUri,
          reloadSources: reloadSources,
          restart: restart,
          compileExpression: compileExpression,
          flutterProject: projectFactory.fromDirectory(fs.currentDirectory),
          flutterVersion: flutterVersion,
          printStructuredErrorLogMethod: printStructuredErrorLogMethod,
          device: device,
          logger: logger,
        ),
        if (!existingDds)
          device!.dds.done.whenComplete(() => throw Exception('DDS shut down too early')),
      ]) as FlutterVmService?;
    } on Exception catch (exception) {
      logger.printTrace('Fail to connect to service protocol: $vmServiceUri: $exception');
      rethrow;
    }
    logger.printTrace('Successfully connected to service protocol: $vmServiceUri');

    vmService = service;
    if (debuggingOptions.enableDds && !existingDds) {
      // Don't await this as service extensions won't return if the target
      // isolate is paused on start.
      unawaited(device!.dds.invokeServiceExtensions(this));
    }
    if ((existingDds || !debuggingOptions.enableDds) &&
        debuggingOptions.devToolsServerAddress != null) {
      // Don't await this as service extensions won't return if the target
      // isolate is paused on start.
      unawaited(
        device!.dds.maybeCallDevToolsUriServiceExtension(
          device: this,
          uri: debuggingOptions.devToolsServerAddress,
        ),
      );
    }

    await (await device!.getLogReader(app: package)).provideVmService(vmService!);
  }

  Future<void> exitApps({
    @visibleForTesting Duration timeoutDelay = const Duration(seconds: 10),
  }) async {
    // TODO(zanderso): https://github.com/flutter/flutter/issues/83127
    // When updating `flutter attach` to support running without a device,
    // this will need to be changed to fall back to io exit.
    await device!.stopApp(package, userIdentifier: userIdentifier);
  }

  Future<Uri?> setupDevFS(String fsName, Directory rootDirectory) {
    // One devFS per device. Shared by all running instances.
    devFS = DevFS(vmService!, fsName, rootDirectory, buildMode: buildInfo.mode, context: context);
    return devFS!.create();
  }

  Future<void> startEchoingDeviceLog(DebuggingOptions debuggingOptions) async {
    final Logger logger = context.logger;
    if (_loggingSubscription != null) {
      return;
    }
    final Stream<String> logStream;
    if (device is IOSDevice) {
      logStream = (device! as IOSDevice)
          .getLogReader(app: package as IOSApp?, usingCISystem: debuggingOptions.usingCISystem)
          .logLines;
    } else if (device is AndroidDevice) {
      logStream = (await (device! as AndroidDevice).getLogReader(
        app: package,
        adbLogFiltering: debuggingOptions.adbLogFiltering,
      )).logLines;
    } else {
      logStream = (await device!.getLogReader(app: package)).logLines;
    }
    _loggingSubscription = logStream.listen(
      (String line) {
        if (!line.contains(kVMServiceMessageRegExp)) {
          logger.printStatus(line, wrap: false);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        logger.printTrace('Error on device log stream: $error\n$stackTrace');
      },
    );
  }

  Future<void> stopEchoingDeviceLog() async {
    if (_loggingSubscription == null) {
      return;
    }
    await _loggingSubscription!.cancel();
    _loggingSubscription = null;
  }

  Future<int> runHot({required HotRunner hotRunner, String? route}) async {
    final FlutterDeviceContext(
      :FileSystem fs,
      :Logger logger,
      :FlutterProjectFactory projectFactory,
    ) = context;
    final prebuiltMode = hotRunner.applicationBinary != null;
    final String modeName = hotRunner.debuggingOptions.buildInfo.mode.friendlyName;
    logger.printStatus(
      'Launching ${getDisplayPath(hotRunner.mainPath, fs)} '
      'on ${device!.displayName} in $modeName mode...',
    );

    package = await hotRunner.applicationPackageFactory.getPackageForDevice(
      device!,
      buildInfo: hotRunner.debuggingOptions.buildInfo,
      applicationBinary: hotRunner.applicationBinary,
    );
    final ApplicationPackage? applicationPackage = package;

    if (applicationPackage == null) {
      if (device case final ExtensionBackedDevice extensionDevice) {
        logger.printError(
          'No application found for ${await extensionDevice.targetPlatformDisplayName}.',
        );
        return 1;
      }
      final TargetPlatform targetPlatform = await device!.targetPlatform;
      var message = 'No application found for $targetPlatform.';
      final String? hint = await getMissingPackageHintForPlatform(
        targetPlatform,
        fileSystem: fs,
        projectFactory: projectFactory,
      );
      if (hint != null) {
        message += '\n$hint';
      }
      logger.printError(message);
      return 1;
    }
    devFSWriter = device!.createDevFSWriter(applicationPackage, userIdentifier);

    final platformArgs = <String, dynamic>{};

    await startEchoingDeviceLog(hotRunner.debuggingOptions);

    // Start the application.
    final Future<LaunchResult> futureResult = device!.startApp(
      applicationPackage,
      mainPath: hotRunner.mainPath,
      debuggingOptions: hotRunner.debuggingOptions,
      platformArgs: platformArgs,
      route: route,
      prebuiltApplication: prebuiltMode,
      userIdentifier: userIdentifier,
    );

    final LaunchResult result = await futureResult;

    if (!result.started) {
      logger.printError('Error launching application on ${device!.displayName}.');
      await stopEchoingDeviceLog();
      return 2;
    }
    await _updatePackageAfterBuild(
      hotRunner.applicationPackageFactory,
      buildInfo: hotRunner.debuggingOptions.buildInfo,
      prebuiltApplication: prebuiltMode,
    );
    if (result.hasVmService) {
      vmServiceUri = Future<Uri>.value(result.vmServiceUri!);
    }
    return 0;
  }

  Future<int> runCold({required ColdRunner coldRunner, String? route}) async {
    final FlutterDeviceContext(
      :FileSystem fs,
      :Logger logger,
      :FlutterProjectFactory projectFactory,
    ) = context;
    package = await coldRunner.applicationPackageFactory.getPackageForDevice(
      device!,
      buildInfo: coldRunner.debuggingOptions.buildInfo,
      applicationBinary: coldRunner.applicationBinary,
    );
    final ApplicationPackage? applicationPackage = package;

    if (applicationPackage == null) {
      if (device case final ExtensionBackedDevice extensionDevice) {
        logger.printError(
          'No application found for ${await extensionDevice.targetPlatformDisplayName}.',
        );
        return 1;
      }
      final TargetPlatform targetPlatform = await device!.targetPlatform;
      var message = 'No application found for $targetPlatform.';
      final String? hint = await getMissingPackageHintForPlatform(
        targetPlatform,
        fileSystem: fs,
        projectFactory: projectFactory,
      );
      if (hint != null) {
        message += '\n$hint';
      }
      logger.printError(message);
      return 1;
    }

    devFSWriter = device!.createDevFSWriter(applicationPackage, userIdentifier);

    final String modeName = coldRunner.debuggingOptions.buildInfo.mode.friendlyName;
    final prebuiltMode = coldRunner.applicationBinary != null;
    logger.printStatus(
      'Launching ${getDisplayPath(coldRunner.mainPath, fs)} '
      'on ${device!.displayName} in $modeName mode...',
    );

    final platformArgs = <String, dynamic>{};
    platformArgs['trace-startup'] = coldRunner.traceStartup;

    await startEchoingDeviceLog(coldRunner.debuggingOptions);

    final LaunchResult result = await device!.startApp(
      applicationPackage,
      mainPath: coldRunner.mainPath,
      debuggingOptions: coldRunner.debuggingOptions,
      platformArgs: platformArgs,
      route: route,
      prebuiltApplication: prebuiltMode,
      userIdentifier: userIdentifier,
    );

    if (!result.started) {
      logger.printError('Error running application on ${device!.displayName}.');
      await stopEchoingDeviceLog();
      return 2;
    }
    await _updatePackageAfterBuild(
      coldRunner.applicationPackageFactory,
      buildInfo: coldRunner.debuggingOptions.buildInfo,
      prebuiltApplication: prebuiltMode,
    );
    if (result.hasVmService) {
      vmServiceUri = Future<Uri>.value(result.vmServiceUri!);
    }
    return 0;
  }

  /// Resolves [package] again once [Device.startApp] has built the app.
  ///
  /// Before an Android app is first built, its ID comes from the project and
  /// lacks a flavor's `applicationIdSuffix`. [AndroidDevice.startApp] builds
  /// the APK and launches the ID read from it, so [exitApps] has to stop that
  /// ID too.
  Future<void> _updatePackageAfterBuild(
    ApplicationPackageFactory applicationPackageFactory, {
    required BuildInfo buildInfo,
    required bool prebuiltApplication,
  }) async {
    if (prebuiltApplication || package is! AndroidApk) {
      return;
    }
    package =
        await applicationPackageFactory.getPackageForDevice(device!, buildInfo: buildInfo) ??
        package;
  }

  Future<UpdateFSReport> updateDevFS({
    required Uri mainUri,
    String? target,
    AssetBundle? bundle,
    bool bundleFirstUpload = false,
    bool bundleDirty = false,
    bool fullRestart = false,
    required String pathToReload,
    required String dillOutputPath,
    required List<Uri> invalidatedFiles,
    required PackageConfig packageConfig,
  }) async {
    final FlutterDeviceContext(
      :FileSystem fs,
      :Logger logger,
      :FlutterProjectFactory projectFactory,
    ) = context;
    final Status devFSStatus = logger.startProgress(
      'Syncing files to device ${device!.displayName}...',
      progressId: 'devFS.update',
    );
    UpdateFSReport report;
    try {
      report = await devFS!.update(
        mainUri: mainUri,
        target: target,
        bundle: bundle,
        bundleFirstUpload: bundleFirstUpload,
        generator: generator!,
        fullRestart: fullRestart,
        resetCompiler: fullRestart,
        dillOutputPath: dillOutputPath,
        trackWidgetCreation: buildInfo.trackWidgetCreation,
        pathToReload: pathToReload,
        invalidatedFiles: invalidatedFiles,
        packageConfig: packageConfig,
        devFSWriter: devFSWriter,
        shaderCompiler: developmentShaderCompiler,
        dartPluginRegistrant: projectFactory
            .fromDirectory(fs.currentDirectory)
            .dartPluginRegistrant,
      );
    } on DevFSException {
      devFSStatus.cancel();
      return UpdateFSReport();
    }
    devFSStatus.stop();
    logger.printTrace('Synced ${getSizeAsPlatformMB(report.syncedBytes)}.');
    return report;
  }

  Future<void> updateReloadStatus(bool wasReloadSuccessful) async {
    if (wasReloadSuccessful) {
      generator?.accept();
    } else {
      await generator?.reject();
    }
  }

  Future<void> handleHotRestart() async {
    await device?.dds.handleHotRestart(this);
  }

  /// Whether this device establishes its VM Service connection asynchronously
  /// after [runHot] completes rather than returning a synchronous VM Service URI.
  bool get defersServiceProtocolConnection => false;

  /// Prepares any device-owned resources (such as a custom DevFS) before
  /// [HotRunner] runs source generators and the initial DevFS update.
  Future<void> prepareHotLaunch({required HotRunner hotRunner}) async {}

  /// Begins listening for and attaching a deferred debug connection after
  /// [runHot] has launched the application.
  void attachDeferredConnection({
    required HotRunner hotRunner,
    required void Function(DebugConnectionInfo) onConnected,
    required void Function() onDisconnected,
    ReloadSources? reloadSources,
  }) {}

  /// Translates device-specific startup or debug-connection exceptions into a
  /// [ToolExit], or rethrows [error] with [stackTrace] when unhandled.
  Never handleConnectionException(Exception error, StackTrace stackTrace) {
    Error.throwWithStackTrace(error, stackTrace);
  }

  /// Whether [HotRunner] should invoke [reloadDeviceSources] even when
  /// [ProjectFileInvalidator] reports zero invalidated Dart source files.
  bool get alwaysReloadSources => false;

  /// The `Event.timing` `variableName` recorded on a successful hot restart.
  String get hotRestartTimingVariableName => 'restart';

  /// Whether this device supports restarting the application under a runner
  /// configured with [hotMode].
  ///
  /// Defaults to requiring [hotMode], a debug build, [supportsDebugRuntime],
  /// and [Device.supportsHotRestart]. Subclasses (such as web) may override
  /// this to allow full rebuild-and-reload restarts when [hotMode] is `false`.
  bool supportsRestart({required bool hotMode}) =>
      hotMode && buildInfo.isDebug && supportsDebugRuntime && (device?.supportsHotRestart ?? false);

  /// Performs a device-specific restart when non-null (`true` if an active
  /// client was restarted, `false` if no client was connected), or returns
  /// `null` to use [HotRunner]'s standard VM isolate restart flow.
  ///
  /// Subclasses that return `true` from [supportsRestart] when `hotMode` is
  /// `false` must return a non-null result when called by [ColdRunner].
  Future<bool?> performRestart({required ResidentRunner runner}) async => null;

  /// Reloads sources for all active isolates on this device, or returns `null`
  /// when recompilation succeeded while no client is connected.
  Future<List<Future<vm_service.ReloadReport>>?> reloadDeviceSources(
    String entryPath, {
    bool? pause = false,
  }) async {
    final deviceEntryUri = '${devFS!.baseUri!.resolve(entryPath)}';
    final vm_service.VM vm = await vmService!.service.getVM();
    return <Future<vm_service.ReloadReport>>[
      for (final vm_service.IsolateRef isolateRef in vm.isolates!)
        vmService!.service.reloadSources(isolateRef.id!, pause: pause, rootLibUri: deviceEntryUri),
    ];
  }

  /// Whether this device supports the Flutter performance overlay.
  bool get supportsPerformanceOverlay => true;

  /// Whether this device supports capturing screenshots through the VM Service
  /// when native device screenshots are unavailable.
  bool get supportsVmServiceScreenshot => false;

  /// Captures a PNG screenshot over the VM Service, or returns `null` when
  /// unavailable or when the RPC fails.
  Future<Uint8List?> takeVmServiceScreenshot() async => null;

  /// Whether this device supports VM debug and profile runtime capabilities
  /// (false for static compilation targets such as WebAssembly).
  bool get supportsDebugRuntime => true;

  /// Whether this device exposes the VM Service protocol in profile mode.
  bool get supportsProfileServiceProtocol => true;

  /// Whether this device uses the shared Dart plugin registry during source
  /// generation.
  bool get usesSharedDartPluginRegistry => true;

  /// Whether this device supports reloading shaders and shader bundles during
  /// hot reload.
  bool get supportsShaderReload => true;

  /// Whether this device's VM Service supports querying an isolate's pause
  /// event via `getIsolatePauseEvent`.
  bool get supportsIsolatePauseEventLookup => true;

  /// Whether this device should run under [HotRunner] instead of [ColdRunner]
  /// given whether hot reload was requested via [hotMode].
  bool usesHotRunner({required bool hotMode}) => hotMode;

  /// Launches DevTools in a browser for this device, returning whether the
  /// launch is supported and succeeded.
  bool launchDevToolsInBrowser() => device!.dds.launchDevToolsInBrowser(this);

  /// Returns the extra front-end compiler options used to compute the cached
  /// initial dill path for [buildInfo].
  List<String> extraFrontEndOptionsForCache(BuildInfo buildInfo) => buildInfo.extraFrontEndOptions;

  /// Invokes the Flutter service extension [method] with [params] on the first
  /// available Flutter view for this device.
  Future<void> invokeExtensionRpcOnFirstView(
    String method, {
    required Map<String, Object?> params,
  }) async {
    final List<FlutterView> views = await vmService!.getFlutterViews();
    if (views.isEmpty) {
      return;
    }
    await vmService!.invokeFlutterExtensionRpcRaw(
      method,
      args: params,
      isolateId: views.first.uiIsolate!.id,
    );
  }

  /// Configures the asset directory path on this device's VM Service before
  /// dirty assets are evicted and reloaded.
  Future<void> confirmAssetDirectory(List<FlutterView> views) async {
    final DevFS? currentDevFS = devFS;
    if (currentDevFS == null || currentDevFS.hasSetAssetDirectory) {
      return;
    }
    final FlutterDeviceContext(:Config config, :FileSystem fs, :Logger logger, :Platform platform) =
        context;
    final Uri deviceAssetsDirectoryUri = currentDevFS.baseUri!.resolveUri(
      fs.path.toUri(getAssetBuildDirectory(config, fs)),
    );
    final List<FlutterView> activeViews = views
        .where((FlutterView view) => view.uiIsolate != null)
        .toList();
    await Future.wait<void>(
      activeViews.map<Future<void>>(
        (FlutterView view) => vmService!.setAssetDirectory(
          assetsDirectory: deviceAssetsDirectoryUri,
          uiIsolateId: view.uiIsolate!.id,
          viewId: view.id,
          windows:
              (targetPlatform == TargetPlatform.tester && platform.isWindows) ||
              targetPlatform.os == .windows,
        ),
      ),
    );
    for (final view in activeViews) {
      logger.printTrace('Set asset directory in $view.');
    }
    currentDevFS.hasSetAssetDirectory = true;
  }

  /// Destroys and clears [devFS], timing out and tracing any errors so exit
  /// paths cannot hang on a disconnected device.
  Future<void> destroyDevFS() async {
    final DevFS? currentDevFS = devFS;
    devFS = null;
    if (currentDevFS == null) {
      return;
    }
    // Cleanup the devFS, but don't wait indefinitely.
    // We ignore any errors, because it's not clear what we would do anyway.
    await currentDevFS
        .destroy()
        .timeout(_kDevFsDestroyTimeout)
        .then<void>(
          (Object? _) {},
          onError: (Object? error, StackTrace stackTrace) {
            context.logger.printTrace('Ignored error while cleaning up DevFS: $error\n$stackTrace');
          },
        );
  }

  /// Releases resources owned by this [FlutterDevice], including its [devFS]
  /// and underlying [device].
  @mustCallSuper
  Future<void> dispose() async {
    await destroyDevFS();
    await device?.dispose();
  }
}

/// A subset of the [ResidentRunner] for delegating to attached flutter devices.
abstract class ResidentHandlers {
  List<FlutterDevice?> get flutterDevices;

  /// Whether the resident runner has hot reload and restart enabled.
  bool get hotMode;

  /// Whether the resident runner is connect to the device's VM Service.
  bool get supportsServiceProtocol;

  /// The application is running in debug mode.
  bool get isRunningDebug;

  /// The application is running in profile mode.
  bool get isRunningProfile;

  /// The application is running in release mode.
  bool get isRunningRelease;

  /// The resident runner should stay resident after establishing a connection with the
  /// application.
  bool get stayResident;

  /// Whether all of the connected devices support hot restart.
  ///
  /// To prevent scenarios where only a subset of devices are hot restarted,
  /// the runner requires that all attached devices can support hot restart
  /// before enabling it.
  bool get supportsRestart;

  /// Whether all of the connected devices support hot reload.
  bool get canHotReload;

  /// Whether an application can be detached without being stopped.
  bool get supportsDetach;

  /// Whether a hot reload should be treated as a hot restart.
  ///
  /// This is used by platforms like web where hot reload must always perform
  /// a full restart instead of updating code in-place.
  bool get reloadIsRestart;

  @protected
  Logger get logger;

  @protected
  FileSystem? get fileSystem;

  /// Called to print help to the terminal.
  ///
  /// If [details] is true, prints out extra help information.
  void printHelp({required bool details});

  /// Perform a hot reload or hot restart of all attached applications.
  ///
  /// If [fullRestart] is true, a hot restart is performed. Otherwise a hot reload
  /// is run instead. On web devices, this only performs a hot restart regardless of
  /// the value of [fullRestart].
  Future<OperationResult> restart({bool fullRestart = false, bool pause = false, String? reason}) {
    final mode = isRunningProfile
        ? 'profile'
        : isRunningRelease
        ? 'release'
        : 'this';
    throw Exception('${fullRestart ? 'Restart' : 'Reload'} is not supported in $mode mode');
  }

  /// Dump the application's current widget tree to the terminal.
  Future<bool> debugDumpApp() => _debugDumpTree(
    (FlutterVmService vmService, String isolateId) =>
        vmService.flutterDebugDumpApp(isolateId: isolateId),
  );

  /// Dump the application's current render tree to the terminal.
  Future<bool> debugDumpRenderTree() => _debugDumpTree(
    (FlutterVmService vmService, String isolateId) =>
        vmService.flutterDebugDumpRenderTree(isolateId: isolateId),
  );

  /// Dump the application's current layer tree to the terminal.
  Future<bool> debugDumpLayerTree() async {
    if (!isRunningDebug) {
      return false;
    }
    return _debugDumpTree(
      (FlutterVmService vmService, String isolateId) =>
          vmService.flutterDebugDumpLayerTree(isolateId: isolateId),
    );
  }

  /// Dump the application's current focus tree to the terminal.
  Future<bool> debugDumpFocusTree() async {
    if (!isRunningDebug) {
      return false;
    }
    return _debugDumpTree(
      (FlutterVmService vmService, String isolateId) =>
          vmService.flutterDebugDumpFocusTree(isolateId: isolateId),
    );
  }

  /// Dump the application's current semantics tree to the terminal.
  ///
  /// If semantics are not enabled, nothing is returned.
  Future<bool> debugDumpSemanticsTreeInTraversalOrder() => _debugDumpTree(
    (FlutterVmService vmService, String isolateId) =>
        vmService.flutterDebugDumpSemanticsTreeInTraversalOrder(isolateId: isolateId),
  );

  /// Dump the application's current semantics tree to the terminal.
  ///
  /// If semantics are not enabled, nothing is returned.
  Future<bool> debugDumpSemanticsTreeInInverseHitTestOrder() => _debugDumpTree(
    (FlutterVmService vmService, String isolateId) =>
        vmService.flutterDebugDumpSemanticsTreeInInverseHitTestOrder(isolateId: isolateId),
  );

  /// Returns whether at least one Flutter view was dumped.
  Future<bool> _debugDumpTree(
    Future<String> Function(FlutterVmService vmService, String isolateId) dumpCall,
  ) async {
    if (!supportsServiceProtocol) {
      return false;
    }
    var dumped = false;
    for (final FlutterDevice? device in flutterDevices) {
      if (device?.vmService case final vmService?) {
        final List<FlutterView> views = await vmService.getFlutterViews();
        for (final view in views) {
          if (view.uiIsolate?.id case final isolateId?) {
            final String data = await dumpCall(vmService, isolateId);
            logger.printStatus(data);
            dumped = true;
          }
        }
      }
    }
    return dumped;
  }

  /// Toggle the "paint size" debugging feature.
  Future<bool> debugToggleDebugPaintSizeEnabled() async {
    if (!supportsServiceProtocol || !isRunningDebug) {
      return false;
    }
    for (final FlutterDevice? device in flutterDevices) {
      final List<FlutterView> views = await device!.vmService!.getFlutterViews();
      for (final view in views) {
        await device.vmService!.flutterToggleDebugPaintSizeEnabled(isolateId: view.uiIsolate!.id!);
      }
    }
    return true;
  }

  /// Toggle the performance overlay.
  ///
  /// Devices where [FlutterDevice.supportsPerformanceOverlay] is false are skipped.
  Future<bool> debugTogglePerformanceOverlayOverride() async {
    if (!supportsServiceProtocol) {
      return false;
    }
    for (final FlutterDevice? device in flutterDevices) {
      if (!device!.supportsPerformanceOverlay) {
        continue;
      }
      final List<FlutterView> views = await device.vmService!.getFlutterViews();
      for (final view in views) {
        await device.vmService!.flutterTogglePerformanceOverlayOverride(
          isolateId: view.uiIsolate!.id!,
        );
      }
    }
    return true;
  }

  /// Toggle the widget inspector.
  Future<bool> debugToggleWidgetInspector() async {
    if (!supportsServiceProtocol) {
      return false;
    }
    for (final FlutterDevice? device in flutterDevices) {
      final List<FlutterView> views = await device!.vmService!.getFlutterViews();
      for (final view in views) {
        await device.vmService!.flutterToggleWidgetInspector(isolateId: view.uiIsolate!.id!);
      }
    }
    return true;
  }

  /// Toggle the "invert images" debugging feature.
  Future<bool> debugToggleInvertOversizedImages() async {
    if (!supportsServiceProtocol || !isRunningDebug) {
      return false;
    }
    for (final FlutterDevice? device in flutterDevices) {
      final List<FlutterView> views = await device!.vmService!.getFlutterViews();
      for (final view in views) {
        await device.vmService!.flutterToggleInvertOversizedImages(isolateId: view.uiIsolate!.id!);
      }
    }
    return true;
  }

  /// Toggle the "profile widget builds" debugging feature.
  Future<bool> debugToggleProfileWidgetBuilds() async {
    if (!supportsServiceProtocol) {
      return false;
    }
    for (final FlutterDevice? device in flutterDevices) {
      final List<FlutterView> views = await device!.vmService!.getFlutterViews();
      for (final view in views) {
        await device.vmService!.flutterToggleProfileWidgetBuilds(isolateId: view.uiIsolate!.id!);
      }
    }
    return true;
  }

  /// Toggle the operating system brightness (light or dark).
  Future<bool> debugToggleBrightness() async {
    if (!supportsServiceProtocol) {
      return false;
    }
    final List<FlutterView> views = await flutterDevices.first!.vmService!.getFlutterViews();
    final Brightness? current = await flutterDevices.first!.vmService!.flutterBrightnessOverride(
      isolateId: views.first.uiIsolate!.id!,
    );
    final Brightness next = switch (current) {
      Brightness.light => Brightness.dark,
      Brightness.dark || null => Brightness.light,
    };
    for (final FlutterDevice? device in flutterDevices) {
      final List<FlutterView> views = await device!.vmService!.getFlutterViews();
      for (final view in views) {
        await device.vmService!.flutterBrightnessOverride(
          isolateId: view.uiIsolate!.id!,
          brightness: next,
        );
      }
      logger.printStatus('Changed brightness to $next.');
    }
    return true;
  }

  /// Rotate the application through different `defaultTargetPlatform` values.
  Future<bool> debugTogglePlatform() async {
    if (!supportsServiceProtocol || !isRunningDebug) {
      return false;
    }
    final FlutterVmService? vmService = flutterDevices.firstOrNull?.vmService;
    if (vmService == null) {
      logger.printStatus('Platform toggle is not supported for this device.', emphasis: true);
      return false;
    }
    final List<FlutterView> views = await vmService.getFlutterViews();
    final String from = await vmService.flutterPlatformOverride(
      isolateId: views.first.uiIsolate!.id!,
    );
    final String to = nextPlatform(from);
    for (final FlutterDevice? device in flutterDevices) {
      final List<FlutterView> views = await device!.vmService!.getFlutterViews();
      for (final view in views) {
        await device.vmService!.flutterPlatformOverride(
          platform: to,
          isolateId: view.uiIsolate!.id!,
        );
      }
    }
    logger.printStatus('Switched operating system to $to');
    return true;
  }

  /// Take a screenshot on the provided [device].
  ///
  /// If the device has a connected vmservice, this method will attempt to hide
  /// and restore the debug banner before taking the screenshot.
  ///
  /// If the device type does not support a "native" screenshot, then this
  /// will fallback to a rasterizer screenshot from the engine. This has the
  /// downside of being unable to display the contents of platform views.
  ///
  /// This method will return without writing the screenshot file if any
  /// RPC errors are encountered, printing them to stderr. This is true even
  /// if an error occurs after the data has already been received, such as
  /// from restoring the debug banner.
  Future<void> screenshot(FlutterDevice device) async {
    if (!device.device!.supportsScreenshot &&
        !(supportsServiceProtocol && device.supportsVmServiceScreenshot)) {
      return;
    }
    final Status status = logger.startProgress(
      'Taking screenshot for ${device.device!.displayName}...',
    );
    final File outputFile = getUniqueFile(fileSystem!.currentDirectory, 'flutter', 'png');

    try {
      bool result;
      if (device.device!.supportsScreenshot) {
        result = await _toggleDebugBanner(device, () => device.device!.takeScreenshot(outputFile));
      } else {
        assert(supportsServiceProtocol);
        result = await _toggleDebugBanner(device, () async {
          final Uint8List? bytes = await device.takeVmServiceScreenshot();
          if (bytes == null) {
            throw Exception('Failed to take screenshot');
          }
          outputFile.writeAsBytesSync(bytes);
        });
      }
      if (!result) {
        return;
      }
      final int sizeKB = outputFile.lengthSync() ~/ 1024;
      status.stop();
      logger.printStatus(
        'Screenshot written to ${fileSystem!.path.relative(outputFile.path)} (${sizeKB}kB).',
      );
    } on Exception catch (error) {
      status.cancel();
      logger.printError('Error taking screenshot: $error');
    }
  }

  Future<bool> _toggleDebugBanner(FlutterDevice device, Future<void> Function() cb) async {
    var views = <FlutterView>[];
    if (supportsServiceProtocol) {
      views = await device.vmService!.getFlutterViews();
    }

    Future<bool> setDebugBanner(bool value) async {
      try {
        for (final view in views) {
          await device.vmService!.flutterDebugAllowBanner(value, isolateId: view.uiIsolate!.id!);
        }
        return true;
      } on vm_service.RPCError catch (error) {
        logger.printError('Error communicating with Flutter on the device: $error');
        return false;
      }
    }

    if (!await setDebugBanner(false)) {
      return false;
    }
    var succeeded = true;
    try {
      await cb();
    } finally {
      if (!await setDebugBanner(true)) {
        succeeded = false;
      }
    }
    return succeeded;
  }

  /// Remove sigusr signal handlers.
  Future<void> cleanupAfterSignal();

  /// Tear down the runner and leave the application running.
  Future<void> detach();

  /// Tear down the runner and exit the application.
  Future<void> exit();

  /// Run any source generators, such as localizations.
  ///
  /// These are automatically run during hot restart, but can be
  /// triggered manually to see the updated generated code.
  Future<void> runSourceGenerators();
}

// Shared code between different resident application runners.
abstract class ResidentRunner extends ResidentHandlers {
  ResidentRunner(
    this.flutterDevices, {
    required this.context,
    required this.debuggingOptions,
    required this.target,
    this.dartBuilder,
    String? dillOutputPath,
    this.hotMode = true,
    this.machine = false,
    String? projectRootPath,
    this.stayResident = true,
  }) : mainPath = context.fs.file(target).absolute.path,
       packagesFilePath = debuggingOptions.buildInfo.packageConfigPath,
       projectRootPath = projectRootPath ?? context.fs.currentDirectory.path,
       _dillOutputPath = dillOutputPath,
       artifactDirectory = dillOutputPath == null
           ? context.fs.systemTempDirectory.createTempSync('flutter_tool.')
           : context.fs.file(dillOutputPath).parent,
       assetBundle = context.assetBundleFactory.createBundle(),
       commandHelp = CommandHelp(
         logger: context.logger,
         terminal: context.terminal,
         platform: context.platform,
         outputPreferences: context.outputPreferences,
       ) {
    if (!artifactDirectory.existsSync()) {
      artifactDirectory.createSync(recursive: true);
    }
  }

  /// The injected dependencies used by this runner.
  @protected
  final ResidentRunnerContext context;

  @override
  Logger get logger => context.logger;

  @override
  FileSystem get fileSystem => context.fs;

  @protected
  Platform get platform => context.platform;
  @protected
  Terminal get terminal => context.terminal;
  @protected
  OutputPreferences get outputPreferences => context.outputPreferences;
  @protected
  Artifacts get artifacts => context.artifacts;
  @protected
  Config get config => context.config;
  @protected
  Cache get cache => context.cache;
  @protected
  FlutterVersion get flutterVersion => context.flutterVersion;
  @protected
  ProcessManager get processManager => context.processManager;
  @protected
  OperatingSystemUtils get osUtils => context.os;
  Analytics get analytics => context.analytics;
  ApplicationPackageFactory get applicationPackageFactory => context.applicationPackageFactory;
  BuildTargets get buildTargets => context.buildTargets;
  BuildSystem get buildSystem => context.buildSystem;
  FeatureFlags get featureFlags => context.featureFlags;
  WebCompileContext get webCompileContext => context;
  @protected
  Xcode get xcode => context.xcode;

  @override
  final List<FlutterDevice> flutterDevices;

  final String target;
  final DebuggingOptions debuggingOptions;

  @override
  final bool stayResident;
  final String? _dillOutputPath;

  /// The parent location of the incremental artifacts.
  final Directory artifactDirectory;
  final String packagesFilePath;
  final String projectRootPath;
  final String mainPath;
  final AssetBundle assetBundle;

  final CommandHelp commandHelp;
  final bool machine;

  var _exited = false;
  var _detached = false;
  var _finished = Completer<int>();
  BuildResult? _lastBuild;

  late final _environment = Environment(
    artifacts: artifacts,
    logger: logger,
    cacheDir: cache.getRoot(),
    engineVersion: flutterVersion.engineRevision,
    fileSystem: fileSystem,
    flutterRootDir: fileSystem.directory(cache.flutterRoot),
    outputDir: fileSystem.directory(getBuildDirectory(config, fileSystem)),
    processManager: processManager,
    platform: platform,
    analytics: analytics,
    androidSdkBuilder: null,
    featureFlags: featureFlags,
    projectFactory: context.projectFactory,
    visualStudio: context.visualStudio,
    xcode: xcode,
    projectDir: fileSystem.directory(projectRootPath),
    packageConfigPath: debuggingOptions.buildInfo.packageConfigPath,
    generateDartPluginRegistry: generateDartPluginRegistry,
    defines: <String, String>{
      // Needed for Dart plugin registry generation.
      kTargetFile: mainPath,
      kBuildMode: debuggingOptions.buildInfo.mode.cliName,
    },
  );

  Environment get environment => _environment;

  /// Can dispatch [FlutterHookRunner.runHooks] to get new assets from the hooks.
  final FlutterHookRunner? dartBuilder;

  @override
  bool hotMode;

  /// Returns true if every device is waiting on a VM Service URI.
  bool get isWaitingForVmService {
    return flutterDevices.every((FlutterDevice? device) {
      return device!.isWaitingForVmService;
    });
  }

  String get dillOutputPath =>
      _dillOutputPath ?? fileSystem.path.join(artifactDirectory.path, 'app.dill');
  String getReloadPath({bool resetCompiler = false, required bool swap}) {
    if (!resetCompiler) {
      return 'main.dart.incremental.dill';
    }
    return 'main.dart${swap ? '.swap' : ''}.dill';
  }

  /// Whether the app being instrumented by the runner should be stopped during
  /// cleanup.
  ///
  /// A detached app can happen one of two ways:
  /// - [run] is used, and then the created application is manually [detach]ed;
  /// - [attach] is used to explicitly connect to an already running app.
  @protected
  @visibleForTesting
  bool stopAppDuringCleanup = true;

  bool get debuggingEnabled => debuggingOptions.debuggingEnabled;

  @override
  bool get isRunningDebug =>
      debuggingOptions.buildInfo.isDebug &&
      flutterDevices.every((FlutterDevice device) => device.supportsDebugRuntime);

  @override
  bool get isRunningProfile =>
      debuggingOptions.buildInfo.isProfile &&
      flutterDevices.every((FlutterDevice device) => device.supportsDebugRuntime);

  @override
  bool get isRunningRelease => debuggingOptions.buildInfo.isRelease;

  @override
  bool get supportsServiceProtocol =>
      isRunningDebug ||
      (isRunningProfile &&
          flutterDevices.any((FlutterDevice device) => device.supportsProfileServiceProtocol));

  bool get trackWidgetCreation => debuggingOptions.buildInfo.trackWidgetCreation;

  /// True if the shared Dart plugin registry should be generated during source
  /// generation.
  bool get generateDartPluginRegistry =>
      flutterDevices.any((FlutterDevice device) => device.usesSharedDartPluginRegistry);

  // Returns the Uri of the first connected device for mobile,
  // and only connected device for web.
  //
  // Would be null if there is no device connected or
  // there is no devFS associated with the first device.
  Uri? get uri => flutterDevices.first.devFS?.baseUri;

  /// Returns `true` if the resident runner exited after invoking [exit].
  bool get exited => _exited;

  @override
  bool get supportsRestart =>
      flutterDevices.every((FlutterDevice? device) => device!.supportsRestart(hotMode: hotMode));

  @override
  bool get canHotReload => hotMode;

  /// Whether the hot reload support is implemented as hot restart.
  @override
  bool get reloadIsRestart => false;

  /// Start the app and keep the process running during its lifetime.
  ///
  /// Returns the exit code that we should use for the flutter tool process; 0
  /// for success, 1 for user error (e.g. bad arguments), 2 for other failures.
  Future<int> run({
    Completer<DebugConnectionInfo>? connectionInfoCompleter,
    Completer<void>? appStartedCompleter,
    String? route,
  });

  /// Connect to a flutter application.
  ///
  /// [needsFullRestart] defaults to `true`, and controls if the frontend server should
  /// compile a full dill. This should be set to `false` if this is called in [ResidentRunner.run], since that method already performs an initial compilation.
  Future<int> attach({
    Completer<DebugConnectionInfo>? connectionInfoCompleter,
    Completer<void>? appStartedCompleter,
    bool needsFullRestart = true,
  });

  @override
  Future<void> runSourceGenerators() async {
    final compositeTarget = CompositeTarget(<Target>[
      buildTargets.generateLocalizationsTarget,
      buildTargets.dartPluginRegistrantTarget,
    ]);

    _lastBuild = await buildSystem.buildIncremental(compositeTarget, _environment, _lastBuild);
    if (!_lastBuild!.success) {
      for (final ExceptionMeasurement exceptionMeasurement in _lastBuild!.exceptions.values) {
        logger.printError(
          exceptionMeasurement.exception.toString(),
          stackTrace: logger.isVerbose ? exceptionMeasurement.stackTrace : null,
        );
      }
    }
    logger.printTrace('complete');
  }

  @protected
  void writeVmServiceFile() {
    if (debuggingOptions.vmserviceOutFile != null) {
      try {
        final address = flutterDevices.first.vmService?.wsAddress.toString();
        if (address == null) {
          return;
        }
        final File vmserviceOutFile = fileSystem.file(debuggingOptions.vmserviceOutFile);
        vmserviceOutFile.createSync(recursive: true);
        vmserviceOutFile.writeAsStringSync(address);
      } on FileSystemException {
        logger.printError(
          'Failed to write vmservice-out-file at ${debuggingOptions.vmserviceOutFile}',
        );
      }
    }
  }

  @override
  Future<void> exit() async {
    if (_exited || _detached) {
      return;
    }
    _exited = true;
    await stopEchoingDeviceLog();
    await preExit();
    await exitApp(); // calls appFinished
    await shutdownDartDevelopmentService();
  }

  @override
  @mustCallSuper
  Future<void> detach() async {
    _detached = true;
    stopAppDuringCleanup = false;

    await stopEchoingDeviceLog();
    await preExit();
    appFinished();
  }

  Future<void> stopEchoingDeviceLog() async {
    await Future.wait<void>(
      flutterDevices.map<Future<void>>((FlutterDevice? device) => device!.stopEchoingDeviceLog()),
    );
  }

  Future<void> shutdownDartDevelopmentService() async {
    try {
      await Future.wait<void>(
        flutterDevices.map<Future<void>>((FlutterDevice device) async {
          final DartDevelopmentService? dds = device.device?.dds;
          if (dds != null) {
            try {
              await dds.shutdown();
            } on Object catch (error) {
              logger.printTrace('Warning: Failed to shut down DDS for device: $error');
            }
          }
        }),
      ).timeout(const Duration(seconds: 10));
    } on TimeoutException {
      logger.printTrace('Warning: shutdownDartDevelopmentService timed out.');
    }
  }

  @protected
  void cacheInitialDillCompilation() {
    if (_dillOutputPath != null) {
      return;
    }
    logger.printTrace('Caching compiled dill');
    final ResidentRunnerContext(:Config config, :FileSystem fs) = context;
    final File outputDill = fs.file(dillOutputPath);
    if (outputDill.existsSync()) {
      final FlutterDevice? firstDevice = flutterDevices.firstOrNull;
      final TargetModel targetModel = TargetModel.fromTargetPlatform(firstDevice?.targetPlatform);
      final BuildInfo buildInfo = debuggingOptions.buildInfo;
      final String copyPath = getDefaultCachedKernelPath(
        trackWidgetCreation: trackWidgetCreation,
        dartDefines: buildInfo.dartDefines,
        // Must match the options the resident compiler uses to compute the
        // path it initializes from.
        extraFrontEndOptions:
            firstDevice?.extraFrontEndOptionsForCache(buildInfo) ?? buildInfo.extraFrontEndOptions,
        config: config,
        fileSystem: fs,
        targetModel: targetModel,
      );
      fs.file(copyPath).parent.createSync(recursive: true);
      outputDill.copySync(copyPath);
    }
  }

  void printStructuredErrorLog(vm_service.Event event) {
    if (event.extensionKind == 'Flutter.Error' && !machine) {
      final Map<String, Object?>? json = event.extensionData?.data;
      if (json != null && json.containsKey('renderedErrorText')) {
        final int errorsSinceReload;
        if (json.containsKey('errorsSinceReload') && json['errorsSinceReload'] is int) {
          errorsSinceReload = json['errorsSinceReload']! as int;
        } else {
          errorsSinceReload = 0;
        }
        if (errorsSinceReload == 0) {
          // We print a blank line around the first error, to more clearly emphasize it
          // in the output. (Other errors don't get this.)
          logger.printStatus('');
        }
        logger.printStatus('${json['renderedErrorText']}');
        if (errorsSinceReload == 0) {
          logger.printStatus('');
        }
      } else {
        logger.printError(
          'Received an invalid ${logger.terminal.bolden("Flutter.Error")} message from app: $json',
        );
      }
    }
  }

  /// If the [reloadSources] parameter is not null the 'reloadSources' service
  /// will be registered.
  //
  // Failures should be indicated by completing the future with an error, using
  // a string as the error object, which will be used by the caller (attach())
  // to display an error message.
  Future<void> connectToServiceProtocol({
    ReloadSources? reloadSources,
    Restart? restart,
    CompileExpression? compileExpression,
  }) async {
    if (!debuggingOptions.debuggingEnabled) {
      throw Exception('The service protocol is not enabled.');
    }
    _finished = Completer<int>();
    // Listen for service protocol connection to close.
    for (final FlutterDevice? device in flutterDevices) {
      if (device == null) {
        continue;
      }
      try {
        if (device.vmServiceUri == null) {
          throw Exception('VM Service URI info not available.');
        }
        final Uri vmServiceUri = await device.vmServiceUri!;
        await device.connect(
          vmServiceUri: vmServiceUri,
          debuggingOptions: debuggingOptions,
          reloadSources: reloadSources,
          restart: restart,
          compileExpression: compileExpression,
          printStructuredErrorLogMethod: printStructuredErrorLog,
        );
      } catch (error) {
        // Allow time for buffered/async log messages (e.g. engine crash logs) to arrive and flush.
        await Future<void>.delayed(device.logFlushDelay);
        rethrow;
      }
      await device.vmService!.getFlutterViews();

      // This hooks up callbacks for when the connection stops in the future.
      // We don't want to wait for them. We don't handle errors in those callbacks'
      // futures either because they just print to logger and is not critical.
      unawaited(
        device.vmService!.service.onDone
            .then<void>(_serviceProtocolDone, onError: _serviceProtocolError)
            .whenComplete(onServiceDisconnected),
      );
    }
  }

  Future<void> _serviceProtocolDone(dynamic object) async {
    logger.printTrace('Service protocol connection closed.');
  }

  Future<void> _serviceProtocolError(Object error, StackTrace stack) {
    logger.printTrace('Service protocol connection closed with an error: $error\n$stack');
    return Future<void>.error(error, stack);
  }

  @protected
  void onServiceDisconnected() {
    if (_exited) {
      // User requested the application exit.
      return;
    }
    if (_finished.isCompleted) {
      return;
    }
    logger.printStatus('Lost connection to device.');

    if (debuggingOptions.buildInfo.isProfile) {
      final List<FlutterDevice> iosDevices = flutterDevices
          .where((FlutterDevice device) => device.device is IOSDevice)
          .toList();
      if (iosDevices.isNotEmpty) {
        final bool iosProfileDebugger;
        if (debuggingOptions.iosProfileDebugger case final bool override) {
          iosProfileDebugger = override;
        } else {
          final Version? xcodeVersion = xcode.currentVersion;
          iosProfileDebugger = xcodeVersion == null || xcodeVersion.major < 26;
        }
        if (!iosProfileDebugger) {
          for (final _ in iosDevices) {
            logger.printStatus(
              'If the application crashed, you can attach a debugger to get a more complete '
              'stack trace by running again with the "--ios-profile-debugger" flag.',
            );
          }
        }
      }
    }

    _finished.complete(0);
  }

  @protected
  void appFinished() {
    if (_finished.isCompleted) {
      return;
    }
    logger.printStatus('Application finished.');
    _finished.complete(0);
  }

  void appFailedToStart() {
    if (!_finished.isCompleted) {
      _finished.complete(1);
    }
  }

  Future<int> waitForAppToFinish() async {
    final int exitCode = await _finished.future;
    await cleanupAtFinish();
    return exitCode;
  }

  @mustCallSuper
  Future<void> preExit() async {
    // If _dillOutputPath is null, the tool created a temporary directory for
    // the dill.
    if (_dillOutputPath == null && artifactDirectory.existsSync()) {
      artifactDirectory.deleteSync(recursive: true);
    }
  }

  late final Future<void> _exitAppFuture = _exitApp();

  Future<void> exitApp() => _exitAppFuture;

  Future<void> _exitApp() async {
    final futures = <Future<void>>[
      for (final FlutterDevice? device in flutterDevices) device!.exitApps(),
    ];
    await Future.wait(futures);
    appFinished();
  }

  bool get reportedDebuggers => _reportedDebuggers;
  var _reportedDebuggers = false;

  /// Prints connection information for various services and tools.
  ///
  /// [connectionInfo] should be provided if the [DartDevelopmentService] for
  /// the target device if not set (e.g., web targets).
  void printDebuggerList({DebugConnectionInfo? connectionInfo}) {
    for (final FlutterDevice? device in flutterDevices) {
      if (device!.vmService == null) {
        continue;
      }
      // Caution: This log line is parsed by device lab tests.
      logger.printStatus(
        'A Dart VM Service on ${device.device!.name} is available at: '
        '${device.vmService!.httpAddress}',
      );
      // DWDS hosts its own DDS, so the instance associated with the device won't actually be
      // active for web targets. Use the connectionInfo to get the DTD URI instead.
      // See https://github.com/flutter/flutter/issues/182052
      final Uri? dtdUri = connectionInfo?.dtdUri ?? device.device!.dds.dtdUri;
      if (debuggingOptions.printDtd && dtdUri != null) {
        logger.printStatus('The Dart Tooling Daemon is available at: $dtdUri');
      }
      final Uri? devToolsUri = device.device!.devToolsUri;
      if (devToolsUri != null) {
        /// Convert a [URI] with query parameters into a display format instead
        /// of the default URI encoding.
        String urlToDisplayString(Uri uri) {
          final base = StringBuffer(uri.withoutQueryParameters().toString());
          if (uri.hasQuery) {
            base.write(
              '?${uri.queryParameters.keys.map((String key) => '$key=${uri.queryParameters[key]}').join('&')}',
            );
          }
          return base.toString();
        }

        logger.printStatus(
          'The Flutter DevTools debugger and profiler '
          'on ${device.device!.name} is available at: ${urlToDisplayString(devToolsUri)}',
        );
      }
    }
    _reportedDebuggers = true;
  }

  @override
  void printHelp({required bool details}) {
    logger.printStatus('Flutter run key commands.');
    // Don't print the command in the case where the runner implements reload as
    // restart since it's misleading.
    if (canHotReload && !reloadIsRestart) {
      commandHelp.r.print();
    }
    if (supportsRestart) {
      commandHelp.R.print();
    }
    if (details) {
      printHelpDetails();
      commandHelp.hWithDetails.print();
    } else {
      commandHelp.hWithoutDetails.print();
    }
    if (supportsDetach) {
      commandHelp.d.print();
    }
    commandHelp.c.print();
    commandHelp.q.print();
    logger.printStatus('');
    printDebuggerList();
  }

  void printHelpDetails() {
    if (flutterDevices.any((FlutterDevice? d) => d!.device!.supportsScreenshot)) {
      commandHelp.s.print();
    }
    if (supportsServiceProtocol) {
      if (isRunningDebug) {
        commandHelp.v.print();
        commandHelp.w.print();
        commandHelp.t.print();
        commandHelp.L.print();
        commandHelp.f.print();
        commandHelp.S.print();
        commandHelp.U.print();
        commandHelp.i.print();
        commandHelp.p.print();
        commandHelp.I.print();
        commandHelp.o.print();
        commandHelp.b.print();
      } else {
        commandHelp.v.print();
        commandHelp.S.print();
        commandHelp.U.print();
      }
      // Performance related features: `P` should precede `a`, which should precede `M`.
      commandHelp.P.print();
      commandHelp.a.print();
      if (isRunningDebug) {
        commandHelp.g.print();
      }
    }
  }

  @internal
  Future<void> evictDirtyAssets() async {
    final futures = <Future<void>>[];
    for (final FlutterDevice device in flutterDevices) {
      final DevFS? devFS = device.devFS;
      if (devFS == null) {
        continue;
      }
      if (devFS.assetPathsToEvict.isEmpty && devFS.shaderPathsToEvict.isEmpty) {
        continue;
      }
      final FlutterVmService? vmService = device.vmService;
      if (vmService == null) {
        continue;
      }
      final List<FlutterView> views = await vmService.getFlutterViews();

      final FlutterView? firstViewWithIsolate = views
          .where((FlutterView v) => v.uiIsolate != null)
          .firstOrNull;
      final vm_service.IsolateRef? firstUiIsolate = firstViewWithIsolate?.uiIsolate;
      if (firstUiIsolate == null) {
        continue;
      }

      // 1. Delegate platform-specific asset directory setup to the device.
      await device.confirmAssetDirectory(views);

      // 2. Perform font manifest reloading if it was updated.
      if (devFS.didUpdateFontManifest) {
        futures.add(
          vmService.reloadAssetFonts(
            isolateId: firstUiIsolate.id!,
            viewId: firstViewWithIsolate!.id,
          ),
        );
      }

      // 3. Perform the standard, cross-platform eviction calls.
      final bool supportsShaderReload = device.supportsShaderReload;
      for (final String assetPath in devFS.assetPathsToEvict) {
        // Flutter GPU shader bundles reload the compiled ShaderLibrary in place
        // via the `ext.ui.gpu.reinitializeShaderLibrary` extension. It is
        // registered lazily on the first `ShaderLibrary.fromAsset` and the engine
        // no-ops if nothing is registered at the asset key, so dispatch is gated
        // only by the `.shaderbundle` suffix. Devices without shader reload
        // support fall back to generic asset eviction.
        if (supportsShaderReload && assetPath.endsWith('.shaderbundle')) {
          futures.add(
            vmService.flutterReinitializeShaderLibrary(assetPath, isolateId: firstUiIsolate.id!),
          );
        } else {
          futures.add(vmService.flutterEvictAsset(assetPath, isolateId: firstUiIsolate.id!));
        }
      }
      if (supportsShaderReload) {
        for (final String assetPath in devFS.shaderPathsToEvict) {
          futures.add(vmService.flutterEvictShader(assetPath, isolateId: firstUiIsolate.id!));
        }
      }

      devFS.assetPathsToEvict.clear();
      devFS.shaderPathsToEvict.clear();
      devFS.didUpdateFontManifest = false;
    }
    await Future.wait<void>(futures);
  }

  @override
  Future<void> cleanupAfterSignal();

  /// Called right before we exit.
  Future<void> cleanupAtFinish();
}

class OperationResult {
  OperationResult(
    this.code,
    this.message, {
    this.fatal = false,
    this.noClientsConnected = false,
    this.updateFSReport,
    this.extraTimings = const <OperationResultExtraTiming>[],
  });

  /// The result of the operation; a non-zero code indicates a failure.
  final int code;

  /// A user facing message about the results of the operation.
  final String message;

  /// User facing extra timing information about the operation.
  final List<OperationResultExtraTiming> extraTimings;

  /// Whether this error should cause the runner to exit.
  final bool fatal;

  /// Whether recompilation succeeded while no client was connected.
  final bool noClientsConnected;

  final UpdateFSReport? updateFSReport;

  bool get isOk => code == 0;

  static final ok = OperationResult(0, '');
}

class OperationResultExtraTiming {
  const OperationResultExtraTiming(this.description, this.timeInMs);

  /// A user facing short description of this timing.
  final String description;

  /// The time this operation took in milliseconds.
  final int timeInMs;
}

Future<String?> getMissingPackageHintForPlatform(
  TargetPlatform platform, {
  required FileSystem fileSystem,
  required FlutterProjectFactory projectFactory,
}) async {
  switch (platform.os) {
    case .android:
      final FlutterProject project = projectFactory.fromDirectory(fileSystem.currentDirectory);
      final String manifestPath = fileSystem.path.relative(project.android.appManifestFile.path);
      return 'Is your project missing an $manifestPath?\nConsider running "flutter create ." to create one.';
    case .ios:
      return 'Is your project missing an ios/Runner/Info.plist?\nConsider running "flutter create ." to create one.';
    case .macos || .fuchsia || .linux || .tester || .web || .windows:
      return null;
    case .unsupported:
      TargetPlatform.throwUnsupportedTarget();
  }
}

/// Redirects terminal commands to the correct resident runner methods.
class TerminalHandler {
  TerminalHandler(
    this.residentRunner, {
    required this._logger,
    required this._terminal,
    required this._signals,
    required this._processInfo,
    required this._reportReady,
    this._pidFile,
  });

  final Logger _logger;
  final Terminal _terminal;
  final Signals _signals;
  final io.ProcessInfo _processInfo;
  final bool _reportReady;
  final String? _pidFile;

  final ResidentHandlers residentRunner;
  var _processingUserRequest = false;
  StreamSubscription<void>? subscription;
  File? _actualPidFile;

  @visibleForTesting
  String? lastReceivedCommand;

  /// This is only a buffer logger in unit tests
  @visibleForTesting
  BufferLogger get logger => _logger as BufferLogger;

  /// Maps non-Latin keyboard layout characters to their Latin equivalents
  /// based on physical key positions.
  ///
  /// This allows users with non-Latin keyboard layouts to use terminal commands
  /// without switching layouts. The mappings are based on the physical position
  /// of keys on the keyboard, not their linguistic equivalents.
  ///
  /// Currently supports:
  /// - Cyrillic (Russian ЙЦУКЕН layout) → QWERTY Latin
  ///
  /// Contributors can add mappings for additional layouts (Arabic, Hebrew,
  /// Greek, etc.) by adding entries to this map.
  ///
  /// Related issues: #27021, #100456, #116658
  @visibleForTesting
  static const keyboardLayoutMappings = <String, String>{
    // Cyrillic (Russian ЙЦУКЕН) layout → QWERTY Latin
    // Maps based on physical key positions for terminal commands
    //
    // WARNING: Some Cyrillic characters look visually identical to Latin characters
    // but they are different Unicode code points! For example:
    // - 'р' (U+0440, Cyrillic) maps to 'h', NOT 'p' (it looks like Latin 'p' but isn't)
    // - 'с' (U+0441, Cyrillic) maps to 'c' (happens to look the same as Latin 'c')
    // - 'а' (U+0430, Cyrillic) maps to 'f', NOT 'a' (it looks like Latin 'a' but isn't)
    'к': 'r', 'К': 'R', // hot reload / hot restart
    'й': 'q', 'Й': 'Q', // quit
    'ц': 'w', 'Ц': 'W', // dump widget tree
    'р': 'h', 'Р': 'H', // help
    'ы': 's', 'Ы': 'S', // screenshot / semantics
    'в': 'd', 'В': 'D', // detach
    'а': 'f', 'А': 'F', // dump focus tree
    'ф': 'a', 'Ф': 'A', // toggle profile widget builds
    'п': 'g', 'П': 'G', // run source generators
    'ш': 'i', 'Ш': 'I', // widget inspector / invert images
    'д': 'l', 'Д': 'L', // dump layer tree
    'щ': 'o', 'Щ': 'O', // toggle platform
    'з': 'p', 'З': 'P', // debug paint / performance overlay
    'т': 'n', 'Т': 'N', // (reserved for future use)
    'е': 't', 'Е': 'T', // dump render tree
    'г': 'u', 'Г': 'U', // dump semantics (inverse hit test)
    'м': 'v', 'М': 'V', // open DevTools
    'с': 'c', 'С': 'C', // clear screen
    'и': 'b', 'И': 'B', // toggle brightness
    // Contributors can add mappings for other non-Latin layouts as needed.
    // Examples: Arabic, Hebrew, Greek keyboard layout mappings.
  };

  /// Maps a keyboard character to its Latin equivalent if a mapping exists.
  ///
  /// This method checks if the input character exists in [keyboardLayoutMappings]
  /// and returns the corresponding Latin character. If no mapping is found,
  /// it returns the original character unchanged.
  ///
  /// This enables users with non-Latin keyboard layouts (e.g., Cyrillic, Arabic)
  /// to use terminal commands without switching their keyboard layout.
  ///
  /// Examples:
  /// ```dart
  /// _mapKeyToLatin('к') // returns 'r' (hot reload)
  /// _mapKeyToLatin('r') // returns 'r' (no mapping needed)
  /// _mapKeyToLatin('й') // returns 'q' (quit)
  /// ```
  static String _mapKeyToLatin(String key) {
    return keyboardLayoutMappings[key] ?? key;
  }

  void setupTerminal() {
    if (!_logger.quiet) {
      _logger.printStatus('');
      residentRunner.printHelp(details: false);
    }
    _terminal.singleCharMode = true;
    subscription = _terminal.keystrokes.listen(processTerminalInput);
  }

  final _signalTokens = <io.ProcessSignal, Object>{};

  void _addSignalHandler(io.ProcessSignal signal, SignalHandler handler) {
    _signalTokens[signal] = _signals.addHandler(signal, handler);
  }

  void registerSignalHandlers() {
    assert(residentRunner.stayResident);
    _addSignalHandler(io.ProcessSignal.sigint, _cleanUp);
    _addSignalHandler(io.ProcessSignal.sigterm, _cleanUp);
    if (residentRunner.supportsServiceProtocol && residentRunner.supportsRestart) {
      _addSignalHandler(io.ProcessSignal.sigusr1, _handleSignal);
      _addSignalHandler(io.ProcessSignal.sigusr2, _handleSignal);
      if (_pidFile != null) {
        _logger.printTrace('Writing pid to: $_pidFile');
        _actualPidFile = _processInfo.writePidFile(_pidFile);
      }
    }
  }

  /// Unregisters terminal signal and keystroke handlers.
  void stop() {
    assert(residentRunner.stayResident);
    if (_actualPidFile != null) {
      try {
        _logger.printTrace('Deleting pid file (${_actualPidFile!.path}).');
        _actualPidFile!.deleteSync();
      } on FileSystemException catch (error) {
        _logger.printWarning(
          'Failed to delete pid file (${_actualPidFile!.path}): ${error.message}',
        );
      }
      _actualPidFile = null;
    }
    for (final MapEntry<io.ProcessSignal, Object> entry in _signalTokens.entries) {
      _signals.removeHandler(entry.key, entry.value);
    }
    _signalTokens.clear();
    subscription?.cancel();
  }

  /// Returns `true` if the input has been handled by this function.
  ///
  /// Supports both Latin and non-Latin keyboard layouts to allow developers
  /// to use terminal commands without switching layouts. Currently supports:
  /// - QWERTY (Latin, default)
  /// - ЙЦУКЕН (Cyrillic)
  ///
  /// This can be extended to support other layouts (AZERTY, QWERTZ, etc.) by
  /// adding entries to [keyboardLayoutMappings].
  Future<bool> _commonTerminalInputHandler(String character) async {
    _logger.printStatus(''); // the key the user tapped might be on this line
    // Map non-Latin characters to Latin equivalents based on physical key position
    character = _mapKeyToLatin(character);
    switch (character) {
      case 'a':
        return residentRunner.debugToggleProfileWidgetBuilds();
      case 'b':
        return residentRunner.debugToggleBrightness();
      case 'c':
        _logger.clear();
        return true;
      case 'd':
      case 'D':
        await residentRunner.detach();
        return true;
      case 'f':
        return residentRunner.debugDumpFocusTree();
      case 'g':
        await residentRunner.runSourceGenerators();
        return true;
      case 'h':
      case 'H':
      case '?':
        // help
        residentRunner.printHelp(details: true);
        return true;
      case 'i':
        return residentRunner.debugToggleWidgetInspector();
      case 'I':
        return residentRunner.debugToggleInvertOversizedImages();
      case 'L':
        return residentRunner.debugDumpLayerTree();
      case 'o':
      case 'O':
        return residentRunner.debugTogglePlatform();
      case 'p':
        return residentRunner.debugToggleDebugPaintSizeEnabled();
      case 'P':
        return residentRunner.debugTogglePerformanceOverlayOverride();
      case 'q':
      case 'Q':
        // exit
        await residentRunner.exit();
        return true;
      case 'r':
        // Allow hot reload if enabled. Also allow it if reloadIsRestart is true
        // (e.g., cold web modes), since in that case the reload will be
        // converted to a restart internally.
        if (!(residentRunner.canHotReload || residentRunner.reloadIsRestart)) {
          return false;
        }
        final OperationResult result = await residentRunner.restart();
        if (result.fatal) {
          throwToolExit(result.message);
        }
        if (!result.isOk) {
          _logger.printStatus('Try again after fixing the above error(s).', emphasis: true);
        }
        return true;
      case 'R':
        // If hot restart is not supported for all devices, ignore the command.
        if (!residentRunner.supportsRestart) {
          return false;
        }
        final OperationResult result = await residentRunner.restart(fullRestart: true);
        if (result.fatal) {
          throwToolExit(result.message);
        }
        if (!result.isOk) {
          _logger.printStatus('Try again after fixing the above error(s).', emphasis: true);
        }
        return true;
      case 's':
        for (final FlutterDevice? device in residentRunner.flutterDevices) {
          await residentRunner.screenshot(device!);
        }
        return true;
      case 'S':
        return residentRunner.debugDumpSemanticsTreeInTraversalOrder();
      case 't':
      case 'T':
        return residentRunner.debugDumpRenderTree();
      case 'U':
        return residentRunner.debugDumpSemanticsTreeInInverseHitTestOrder();
      case 'v':
      case 'V':
        if (residentRunner.flutterDevices.isEmpty) {
          return residentRunner.isRunningDebug;
        }
        return residentRunner.flutterDevices.fold<bool>(
          true,
          (bool s, FlutterDevice? device) => s && device!.launchDevToolsInBrowser(),
        );
      case 'w':
      case 'W':
        return residentRunner.debugDumpApp();
    }
    return false;
  }

  Future<void> processTerminalInput(String command) async {
    // When terminal doesn't support line mode, '\n' can sneak into the input.
    command = command.trim();
    if (_processingUserRequest) {
      _logger.printTrace('Ignoring terminal input: "$command" because we are busy.');
      return;
    }
    _processingUserRequest = true;
    try {
      lastReceivedCommand = command;
      await _commonTerminalInputHandler(command);
      // Catch all exception since this is doing cleanup and rethrowing.
    } catch (error, st) {
      // Don't print stack traces for known error types.
      if (error is! ToolExit) {
        _logger.printError('$error\n$st');
      }
      await _cleanUp(null);
      rethrow;
    } finally {
      _processingUserRequest = false;
      if (_reportReady) {
        _logger.printStatus('ready');
      }
    }
  }

  Future<void> _handleSignal(io.ProcessSignal signal) async {
    if (_processingUserRequest) {
      _logger.printTrace('Ignoring signal: "$signal" because we are busy.');
      return;
    }
    _processingUserRequest = true;

    final fullRestart = signal == io.ProcessSignal.sigusr2;

    try {
      await residentRunner.restart(fullRestart: fullRestart);
    } finally {
      _processingUserRequest = false;
    }
  }

  Future<void> _cleanUp(io.ProcessSignal? signal) async {
    _terminal.singleCharMode = false;
    await subscription?.cancel();
    await residentRunner.cleanupAfterSignal();
  }
}

class DebugConnectionInfo {
  DebugConnectionInfo({this.httpUri, this.wsUri, this.baseUri, this.dtdUri, this.devToolsUri});

  final Uri? httpUri;
  final Uri? wsUri;
  final String? baseUri;

  final Uri? dtdUri;
  final Uri? devToolsUri;
}

/// Returns the next platform value for the switcher.
///
/// These values must match what is available in
/// `packages/flutter/lib/src/foundation/platform.dart`.
String nextPlatform(String currentPlatform) {
  // The following lines are read by a script, which expects a certain format.
  // dart format off
  const platforms = <String>[
    'android',
    'iOS',
    'windows',
    'macOS',
    'linux',
    'fuchsia',
  ];
  // dart format on
  final int index = platforms.indexOf(currentPlatform);
  assert(index >= 0, 'unknown platform "$currentPlatform"');
  return platforms[(index + 1) % platforms.length];
}

/// A launcher for the devtools debugger and analysis tool.
abstract class DevtoolsLauncher {
  /// Serve Dart DevTools and return the host and port they are available on.
  ///
  /// This method must return a future that is guaranteed not to fail, because it
  /// will be used in unawaited contexts. It may, however, return null.
  Future<DevToolsServerAddress?> serve();

  /// Launch a Dart DevTools process, optionally targeting a specific VM Service
  /// URI if [vmServiceUri] is non-null.
  ///
  /// [additionalArguments] may be optionally specified and are passed directly
  /// to the devtools run command.
  ///
  /// This method must return a future that is guaranteed not to fail, because it
  /// will be used in unawaited contexts.
  Future<void> launch(Uri vmServiceUri, {List<String>? additionalArguments});

  Future<void> close();

  /// When measuring devtools memory via additional arguments, the launch process
  /// will technically never complete.
  ///
  /// Us this as an indicator that the process has started.
  Future<void>? processStart;

  /// Returns a future that completes when the DevTools server is ready.
  ///
  /// Completes when [devToolsUrl] is set. That can be set either directly, or
  /// by calling [serve].
  Future<void> get ready => _readyCompleter.future;
  var _readyCompleter = Completer<void>();

  Uri? get devToolsUrl => _devToolsUrl;
  Uri? _devToolsUrl;
  set devToolsUrl(Uri? value) {
    assert((_devToolsUrl == null) != (value == null));
    _devToolsUrl = value;
    if (_devToolsUrl != null) {
      _readyCompleter.complete();
    } else {
      _readyCompleter = Completer<void>();
    }
  }

  /// The Dart Tooling Daemon (DTD) URI for the DTD instance being hosted by
  /// DevTools server.
  ///
  /// This will be null if the DevTools server is not served through Flutter
  /// tools (e.g. if it is served from an IDE).
  Uri? get dtdUri => _dtdUri;
  Uri? _dtdUri;
  @protected
  set dtdUri(Uri? value) => _dtdUri = value;

  // TODO(bkonyi): remove when ready to serve DevTools from DDS.
  /// Whether to print the Dart Tooling Daemon URI.
  ///
  /// This will always return false when there is not a DTD instance being
  /// served from the DevTools server.
  bool get printDtdUri => _printDtdUri ?? false;
  bool? _printDtdUri;
  set printDtdUri(bool value) {
    _printDtdUri = value;
  }

  /// The URL of the current DevTools server.
  ///
  /// Returns null if [ready] is not complete.
  DevToolsServerAddress? get activeDevToolsServer {
    if (_devToolsUrl == null) {
      return null;
    }
    return DevToolsServerAddress(devToolsUrl!.host, devToolsUrl!.port);
  }
}

class DevToolsServerAddress {
  DevToolsServerAddress(this.host, this.port);

  final String host;
  final int port;

  Uri? get uri {
    return Uri(scheme: 'http', host: host, port: port);
  }
}

/// Provides access to [DevtoolsLauncher].
abstract interface class DevtoolsLauncherProvider {
  DevtoolsLauncher get devtoolsLauncher;
}
