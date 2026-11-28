// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../application_package.dart';
import '../artifacts.dart';
import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/utils.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../bundle_builder.dart';
import '../cache.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../device.dart';
import '../device_port_forwarder.dart';
import '../features.dart';
import '../project.dart';
import '../protocol_discovery.dart';
import '../version.dart';
import '../vmservice.dart';
import '../windows/visual_studio.dart';
import 'custom_device_config.dart';
import 'custom_device_workflow.dart';

/// Replace all occurrences of `${someName}` with the value found for that
/// name inside replacementValues or additionalReplacementValues.
///
/// The replacement value is first looked for in [replacementValues] and then
/// [additionalReplacementValues]. If no value is found, an empty string will be
/// substituted instead.
List<String> interpolateCommand(
  List<String> command,
  Map<String, String> replacementValues, {
  Map<String, String> additionalReplacementValues = const <String, String>{},
}) {
  return interpolateStringList(
    command,
    Map<String, String>.of(additionalReplacementValues)..addAll(replacementValues),
  );
}

/// A log reader that can listen to a process' stdout / stderr or another log line
/// Stream.
class CustomDeviceLogReader extends DeviceLogReader {
  CustomDeviceLogReader(this.name);

  /// The name of the device this log reader is associated with.
  @override
  final String name;

  @visibleForTesting
  final logLinesController = StreamController<String>.broadcast();

  @visibleForTesting
  final subscriptions = <StreamSubscription<String>>[];

  /// Listen to [process]' stdout and stderr, decode them using [encoding]
  /// and add each decoded line to [logLines].
  ///
  /// However, [logLines] will not be done when the [process]' stdout and stderr
  /// streams are done. So [logLines] will still be alive after the process has
  /// finished.
  ///
  /// See [CustomDeviceLogReader.dispose] to end the [logLines] stream.
  void listenToProcessOutput(Process process, {Encoding encoding = systemEncoding}) {
    final Converter<List<int>, String> decoder = encoding.decoder;

    subscriptions.add(
      process.stdout
          .transform<String>(decoder)
          .transform<String>(const LineSplitter())
          .listen(logLinesController.add),
    );

    subscriptions.add(
      process.stderr
          .transform<String>(decoder)
          .transform<String>(const LineSplitter())
          .listen(logLinesController.add),
    );
  }

  /// Add all lines emitted by [lines] to this [CustomDeviceLogReader]s [logLines]
  /// stream.
  ///
  /// Similar to [listenToProcessOutput], [logLines] will not be marked as done
  /// when the argument stream is done.
  ///
  /// Useful when you want to combine the contents of multiple log readers.
  void listenToLinesStream(Stream<String> lines) {
    subscriptions.add(lines.listen(logLinesController.add));
  }

  /// Dispose this log reader, freeing all associated resources and marking
  /// [logLines] as done.
  @override
  Future<void> dispose() async {
    final futures = <Future<void>>[
      for (final StreamSubscription<String> subscription in subscriptions) subscription.cancel(),
      logLinesController.close(),
    ];
    await Future.wait(futures);
  }

  @override
  Stream<String> get logLines => logLinesController.stream;

  @override
  Future<void> provideVmService(FlutterVmService connectedVmService) async {}
}

/// A [DevicePortForwarder] that uses commands to forward / unforward a port.
class CustomDevicePortForwarder extends DevicePortForwarder {
  CustomDevicePortForwarder({
    required this._deviceName,
    required this._forwardPortCommand,
    required this._forwardPortSuccessRegex,
    this.numTries,
    required ProcessManager processManager,
    required Logger logger,
    this._additionalReplacementValues = const <String, String>{},
  }) : _processManager = processManager,
       _processUtils = ProcessUtils(processManager: processManager, logger: logger);

  final String _deviceName;
  final List<String> _forwardPortCommand;
  final RegExp _forwardPortSuccessRegex;
  final ProcessManager _processManager;
  final ProcessUtils _processUtils;
  final int? numTries;
  final Map<String, String> _additionalReplacementValues;
  final _forwardedPorts = <ForwardedPort>[];

  @override
  Future<void> dispose() async {
    // copy the list so we don't modify it concurrently
    await Future.wait(List<ForwardedPort>.of(_forwardedPorts).map(unforward));
  }

  Future<ForwardedPort?> tryForward(int devicePort, int hostPort) async {
    final List<String> interpolated = interpolateCommand(_forwardPortCommand, <String, String>{
      'devicePort': '$devicePort',
      'hostPort': '$hostPort',
    }, additionalReplacementValues: _additionalReplacementValues);

    // launch the forwarding command
    final Process process = await _processUtils.start(interpolated);

    final completer = Completer<ForwardedPort?>();

    // Read the outputs of the process; if we find a line that matches
    // the configs forwardPortSuccessRegex, we complete with a successfully
    // forwarded port.
    // If that regex never matches, this will potentially run forever
    // and the forwarding will never complete.
    final reader = CustomDeviceLogReader(_deviceName)..listenToProcessOutput(process);
    final StreamSubscription<String> logLinesSubscription = reader.logLines.listen((String line) {
      if (_forwardPortSuccessRegex.hasMatch(line) && !completer.isCompleted) {
        completer.complete(ForwardedPort.withContext(hostPort, devicePort, process));
      }
    });

    // if the process exits (even with exitCode == 0), that is considered
    // a port forwarding failure and we complete with a null value.
    unawaited(
      process.exitCode.whenComplete(() {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }),
    );

    unawaited(
      completer.future.whenComplete(() {
        unawaited(logLinesSubscription.cancel());
        unawaited(reader.dispose());
      }),
    );

    return completer.future;
  }

  @override
  Future<int> forward(int devicePort, {int? hostPort}) async {
    int actualHostPort = (hostPort == 0 || hostPort == null) ? devicePort : hostPort;
    var tries = 0;

    while ((numTries == null) || (tries < numTries!)) {
      // when the desired host port is already forwarded by this Forwarder,
      // choose another one
      while (_forwardedPorts.any((ForwardedPort port) => port.hostPort == actualHostPort)) {
        actualHostPort += 1;
      }

      final ForwardedPort? port = await tryForward(devicePort, actualHostPort);

      if (port != null) {
        _forwardedPorts.add(port);
        return actualHostPort;
      } else {
        // null value means the forwarding failed (for whatever reason)
        // increase port by one and try again
        actualHostPort += 1;
        tries += 1;
      }
    }

    throwToolExit('Forwarding port for custom device $_deviceName failed after $tries tries.');
  }

  @override
  List<ForwardedPort> get forwardedPorts => List<ForwardedPort>.unmodifiable(_forwardedPorts);

  @override
  Future<void> unforward(ForwardedPort forwardedPort) async {
    assert(_forwardedPorts.contains(forwardedPort));

    // since a forwarded port represents a running process launched with
    // the forwardPortCommand, unforwarding is as easy as killing the process
    final int? pid = forwardedPort.context?.pid;
    if (pid != null) {
      _processManager.killPid(pid);
    }
    _forwardedPorts.remove(forwardedPort);
  }
}

/// A combination of [ApplicationPackage] and a [CustomDevice]. Can only start,
/// stop this specific app package with this specific device. Useful because we
/// often need to store additional context to an app that is running on a device,
/// like any forwarded ports we need to unforward later, the process we need to
/// kill to stop the app, maybe other things in the future.
class CustomDeviceAppSession {
  CustomDeviceAppSession({
    required this.name,
    required this._device,
    required this._appPackage,
    required Logger logger,
    required ProcessManager processManager,
  }) : _logger = logger,
       _processManager = processManager,
       _processUtils = ProcessUtils(processManager: processManager, logger: logger),
       logReader = CustomDeviceLogReader(name);

  final String name;
  final CustomDevice _device;
  final ApplicationPackage _appPackage;
  final Logger _logger;
  final ProcessManager _processManager;
  final ProcessUtils _processUtils;
  final CustomDeviceLogReader logReader;

  Process? _process;
  int? _forwardedHostPort;

  /// Get the engine options for the given [debuggingOptions],
  /// [traceStartup] and [route].
  ///
  /// [debuggingOptions] and [route] can be null.
  ///
  /// For example, `_getEngineOptions(null, false, null)` will return
  /// `['enable-dart-profiling=true']`
  List<String> _getEngineOptions(
    DebuggingOptions debuggingOptions,
    bool traceStartup,
    String? route,
  ) {
    return <String>[
      if (traceStartup) 'trace-startup=true',
      if (route != null) 'route=$route',
      if (debuggingOptions.enableDartProfiling) 'enable-dart-profiling=true',
      if (debuggingOptions.profileStartup) 'profile-startup=true',
      if (debuggingOptions.enableSoftwareRendering) 'enable-software-rendering=true',
      if (debuggingOptions.skiaDeterministicRendering) 'skia-deterministic-rendering=true',
      if (debuggingOptions.traceSkia) 'trace-skia=true',
      if (debuggingOptions.traceAllowlist != null)
        'trace-allowlist=${debuggingOptions.traceAllowlist}',
      if (debuggingOptions.traceSystrace) 'trace-systrace=true',
      if (debuggingOptions.traceToFile != null) 'trace-to-file=${debuggingOptions.traceToFile}',
      if (debuggingOptions.endlessTraceBuffer) 'endless-trace-buffer=true',
      if (debuggingOptions.profileMicrotasks) 'profile-microtasks=true',
      if (debuggingOptions.purgePersistentCache) 'purge-persistent-cache=true',
      if (debuggingOptions.debuggingEnabled) ...<String>[
        if (debuggingOptions.deviceVmServicePort != null)
          'vm-service-port=${debuggingOptions.deviceVmServicePort}',
        if (debuggingOptions.buildInfo.isDebug) ...<String>[
          'enable-checked-mode=true',
          'verify-entry-points=true',
        ],
        if (debuggingOptions.startPaused) 'start-paused=true',
        if (debuggingOptions.disableServiceAuthCodes) 'disable-service-auth-codes=true',
        if (debuggingOptions.disableServiceOriginCheck) 'disable-service-origin-check=true',
        if (debuggingOptions.dartFlags.isNotEmpty) 'dart-flags=${debuggingOptions.dartFlags}',
        if (debuggingOptions.useTestFonts) 'use-test-fonts=true',
        if (debuggingOptions.verboseSystemLogs) 'verbose-logging=true',
      ],
    ];
  }

  /// Get the engine options for the given [debuggingOptions],
  /// [traceStartup] and [route].
  ///
  /// [debuggingOptions] and [route] can be null.
  ///
  /// For example, `_getEngineOptionsForCmdline(null, false, null)` will return
  /// `--enable-dart-profiling=true`
  String _getEngineOptionsForCmdline(
    DebuggingOptions debuggingOptions,
    bool traceStartup,
    String? route,
  ) {
    return _getEngineOptions(
      debuggingOptions,
      traceStartup,
      route,
    ).map((String e) => '--$e').join(' ');
  }

  /// Start the app on the device.
  /// Needs the app to be installed on the device and not running already.
  ///
  /// ipv6 may not be respected since it depends on the device config whether
  /// it uses ipv6 or ipv4.
  Future<LaunchResult> start({
    String? mainPath,
    String? route,
    required DebuggingOptions debuggingOptions,
    Map<String, Object?> platformArgs = const <String, Object>{},
    bool prebuiltApplication = false,
    String? userIdentifier,
    Map<String, String> additionalReplacementValues = const <String, String>{},
  }) async {
    final bool traceStartup = platformArgs['trace-startup'] as bool? ?? false;
    final String? packageName = _appPackage.name;
    if (packageName == null) {
      throwToolExit('Could not start app, name for $_appPackage is unknown.');
    }
    final List<String> interpolated = interpolateCommand(
      _device._config.runDebugCommand,
      <String, String>{
        'remotePath': '/tmp/',
        'appName': packageName,
        'engineOptions': _getEngineOptionsForCmdline(debuggingOptions, traceStartup, route),
      },
      additionalReplacementValues: additionalReplacementValues,
    );

    final Process process = await _processUtils.start(interpolated);
    assert(_process == null);
    _process = process;

    final discovery = ProtocolDiscovery.vmService(
      logReader,
      portForwarder: _device._config.usesPortForwarding ? _device.portForwarder : null,
      logger: _logger,
      ipv6: debuggingOptions.ipv6,
    );

    // We need to make the discovery listen to the logReader before the logReader
    // listens to the process output since logReader.lines is a broadcast stream
    // and events may be discarded.
    // Whether that actually happens is another thing since this is all executed
    // in the same microtask AFAICT but this way we're on the safe side.
    logReader.listenToProcessOutput(process);

    final Uri? vmServiceUri = await discovery.uri;
    await discovery.cancel();

    if (_device._config.usesPortForwarding) {
      _forwardedHostPort = vmServiceUri?.port;
    }

    return LaunchResult.succeeded(vmServiceUri: vmServiceUri);
  }

  void _maybeUnforwardPort() {
    if (_forwardedHostPort != null) {
      final ForwardedPort forwardedPort = _device.portForwarder.forwardedPorts.singleWhere((
        ForwardedPort forwardedPort,
      ) {
        return forwardedPort.hostPort == _forwardedHostPort;
      });

      _forwardedHostPort = null;
      _device.portForwarder.unforward(forwardedPort);
    }
  }

  /// Stop the app on the device.
  /// Returns false if the app is not yet running. Also unforwards any
  /// forwarded ports.
  Future<bool> stop() async {
    if (_process == null) {
      return false;
    }

    _maybeUnforwardPort();
    final bool result = _processManager.killPid(_process!.pid);
    _process = null;
    return result;
  }

  Future<void> dispose() async {
    if (_process != null) {
      _maybeUnforwardPort();
      _processManager.killPid(_process!.pid);
      _process = null;
    }

    await logReader.dispose();
  }
}

/// A device that uses user-configured actions for the common device methods.
/// The exact actions are defined by the contents of the [CustomDeviceConfig]
/// used to construct it.
class CustomDevice extends Device {
  CustomDevice({
    required this._config,
    required this._analytics,
    required this._buildSystem,
    required this._buildTargets,
    required this._featureFlags,
    required ToolContext super.toolContext,
  }) : _globalLogReader = CustomDeviceLogReader(_config.label),
       super(
         _config.id,
         category: Category.mobile,
         ephemeral: true,
         logger: toolContext.logger,
         platformType: PlatformType.custom,
       );

  final CustomDeviceConfig _config;
  final Analytics _analytics;
  final BuildSystem _buildSystem;
  final BuildTargets _buildTargets;
  final FeatureFlags _featureFlags;
  final _sessions = <ApplicationPackage, CustomDeviceAppSession>{};
  final CustomDeviceLogReader _globalLogReader;
  Process? _globalLogReaderProcess;

  @override
  late final DevicePortForwarder portForwarder = _createPortForwarder();

  DevicePortForwarder _createPortForwarder() {
    if (!_config.usesPortForwarding) {
      return const NoOpDevicePortForwarder();
    }
    final ToolContext(:Logger logger, :ProcessManager processManager) = toolContext;
    return CustomDevicePortForwarder(
      deviceName: _config.label,
      forwardPortCommand: _config.forwardPortCommand!,
      forwardPortSuccessRegex: _config.forwardPortSuccessRegex!,
      processManager: processManager,
      logger: logger,
    );
  }

  CustomDeviceAppSession _getOrCreateAppSession(ApplicationPackage app) {
    return _sessions.putIfAbsent(app, () {
      final ToolContext(:Logger logger, :ProcessManager processManager) = toolContext;

      /// create a new session and add its logging to the global log reader.
      /// (needed bc it's possible the infra requests a global log in [getLogReader]
      final session = CustomDeviceAppSession(
        name: name,
        device: this,
        appPackage: app,
        logger: logger,
        processManager: processManager,
      );

      _globalLogReader.listenToLinesStream(session.logReader.logLines);

      return session;
    });
  }

  /// Tries to ping the device using the ping command given in the config.
  /// All string interpolation occurrences inside the ping command will be replaced
  /// using the entries in [replacementValues].
  ///
  /// If the process finishes with an exit code != 0, false will be returned and
  /// the error (with the process' stdout and stderr) will be logged using
  /// [Logger.printError].
  ///
  /// If [timeout] is not null and the process doesn't finish in time,
  /// it will be killed with a SIGTERM, false will be returned and the timeout
  /// will be reported in the log using [Logger.printTrace]. If [timeout]
  /// is null, it's treated as if it's an infinite timeout.
  Future<bool> tryPing({
    Duration? timeout,
    Map<String, String> replacementValues = const <String, String>{},
  }) async {
    final List<String> interpolated = interpolateCommand(_config.pingCommand, replacementValues);
    final ToolContext(:Logger logger, :ProcessUtils processUtils) = toolContext;

    final RunResult result;
    try {
      result = await processUtils.run(interpolated, timeout: timeout);
    } on ProcessException catch (e) {
      logger.printTrace('Error pinging custom device $id: $e');
      return false;
    }

    if (result.exitCode != 0) {
      return false;
    }

    // If the user doesn't configure a ping success regex, any ping with exitCode zero
    // is good enough. Otherwise we check if either stdout or stderr have a match of
    // the pingSuccessRegex.
    final RegExp? pingSuccessRegex = _config.pingSuccessRegex;
    return pingSuccessRegex == null ||
        pingSuccessRegex.hasMatch(result.stdout) ||
        pingSuccessRegex.hasMatch(result.stderr);
  }

  /// Tries to execute the configs postBuild command using [appName] for the
  /// `${appName}` and [localPath] for the `${localPath}` interpolations,
  /// any additional string interpolation occurrences will be replaced using the
  /// entries in [additionalReplacementValues].
  ///
  /// Calling this when the config doesn't have a configured postBuild command
  /// is an error.
  ///
  /// If [timeout] is not null and the process doesn't finish in time, it
  /// will be killed with a SIGTERM, false will be returned and the timeout
  /// will be reported in the log using [Logger.printError]. If [timeout]
  /// is null, it's treated as if it's an infinite timeout.
  Future<bool> _tryPostBuild({
    required String appName,
    required String localPath,
    Duration? timeout,
    Map<String, String> additionalReplacementValues = const <String, String>{},
  }) async {
    assert(_config.postBuildCommand != null);

    final List<String> interpolated = interpolateCommand(
      _config.postBuildCommand!,
      <String, String>{'appName': appName, 'localPath': localPath},
      additionalReplacementValues: additionalReplacementValues,
    );
    final ToolContext(:Logger logger, :ProcessUtils processUtils) = toolContext;

    try {
      await processUtils.run(interpolated, throwOnError: true, timeout: timeout);
      return true;
    } on ProcessException catch (e) {
      logger.printError('Error executing postBuild command for custom device $id: $e');
      return false;
    }
  }

  /// Tries to execute the configs uninstall command.
  ///
  /// [appName] is the name of the app to be installed.
  ///
  /// If [timeout] is not null and the process doesn't finish in time, it
  /// will be killed with a SIGTERM, false will be returned and the timeout
  /// will be reported in the log using [Logger.printError]. If [timeout]
  /// is null, it's treated as if it's an infinite timeout.
  Future<bool> tryUninstall({
    required String appName,
    Duration? timeout,
    Map<String, String> additionalReplacementValues = const <String, String>{},
  }) async {
    final List<String> interpolated = interpolateCommand(_config.uninstallCommand, <String, String>{
      'appName': appName,
    }, additionalReplacementValues: additionalReplacementValues);
    final ToolContext(:Logger logger, :ProcessUtils processUtils) = toolContext;

    try {
      await processUtils.run(interpolated, throwOnError: true, timeout: timeout);
      return true;
    } on ProcessException catch (e) {
      logger.printError('Error executing uninstall command for custom device $id: $e');
      return false;
    }
  }

  /// Tries to install the app to the custom device.
  ///
  /// [localPath] is the file / directory on the local device that will be
  /// copied over to the target custom device. This is substituted for any occurrence
  /// of `${localPath}` in the custom device configs `install` command.
  ///
  /// [appName] is the name of the app to be installed. Substituted for any occurrence
  /// of `${appName}` in the custom device configs `install` command.
  Future<bool> tryInstall({
    required String localPath,
    required String appName,
    Duration? timeout,
    Map<String, String> additionalReplacementValues = const <String, String>{},
  }) async {
    final List<String> interpolated = interpolateCommand(_config.installCommand, <String, String>{
      'localPath': localPath,
      'appName': appName,
    }, additionalReplacementValues: additionalReplacementValues);
    final ToolContext(:Logger logger, :ProcessUtils processUtils) = toolContext;

    try {
      await processUtils.run(interpolated, throwOnError: true, timeout: timeout);

      return true;
    } on ProcessException catch (e) {
      logger.printError('Error executing install command for custom device $id: $e');
      return false;
    }
  }

  @override
  void clearLogs() {}

  @override
  Future<void> dispose() async {
    await Future.wait(<Future<void>>[
      for (final CustomDeviceAppSession session in _sessions.values) session.dispose(),
    ]);
    _sessions.clear();
    _globalLogReaderProcess?.kill();
    _globalLogReaderProcess = null;
  }

  @override
  Future<String?> get emulatorId async => null;

  @override
  FutureOr<DeviceLogReader> getLogReader({
    ApplicationPackage? app,
    bool includePastLogs = false,
  }) async {
    if (app != null) {
      return _getOrCreateAppSession(app).logReader;
    }

    if (_config.supportsReadingLogs && _globalLogReaderProcess == null) {
      // launch the readLogs command
      _globalLogReaderProcess = await toolContext.processUtils.start(_config.readLogsCommand!);
      _globalLogReader.listenToProcessOutput(_globalLogReaderProcess!);
    }

    return _globalLogReader;
  }

  @override
  Future<bool> installApp(ApplicationPackage app, {String? userIdentifier}) async {
    final String? appName = app.name;
    if (appName == null || !await tryUninstall(appName: appName)) {
      return false;
    }

    final ToolContext(:Config config, :FileSystem fs) = toolContext;
    final bool result = await tryInstall(
      localPath: getAssetBuildDirectory(config, fs),
      appName: appName,
    );

    return result;
  }

  @override
  Future<bool> isAppInstalled(ApplicationPackage app, {String? userIdentifier}) async {
    return false;
  }

  @override
  Future<bool> isLatestBuildInstalled(ApplicationPackage app) async {
    return false;
  }

  @override
  Future<bool> get isLocalEmulator async => false;

  @override
  bool get supportsScreenshot => _config.supportsScreenshotting;

  @override
  Future<void> takeScreenshot(File outputFile) async {
    if (!supportsScreenshot) {
      throw UnsupportedError('Screenshotting is not supported for this device.');
    }

    final List<String> interpolated = interpolateCommand(
      _config.screenshotCommand!,
      <String, String>{},
    );

    final RunResult result = await toolContext.processUtils.run(interpolated, throwOnError: true);
    await outputFile.writeAsBytes(base64Decode(result.stdout));
  }

  @override
  Future<bool> isSupported() async {
    return true;
  }

  @override
  bool isSupportedForProject(FlutterProject flutterProject) {
    return true;
  }

  @override
  FutureOr<bool> supportsRuntimeMode(BuildMode buildMode) {
    return buildMode == BuildMode.debug;
  }

  @override
  String get name => _config.label;

  @override
  Future<String> get sdkNameAndVersion => Future<String>.value(_config.sdkNameAndVersion);

  @override
  Future<LaunchResult> startApp(
    ApplicationPackage package, {
    String? mainPath,
    String? route,
    required DebuggingOptions debuggingOptions,
    Map<String, Object?> platformArgs = const <String, Object>{},
    bool prebuiltApplication = false,
    bool ipv6 = false,
    String? userIdentifier,
    BundleBuilder? bundleBuilder,
  }) async {
    final TargetPlatform platform = await targetPlatform;
    final ToolContext(
      :Artifacts artifacts,
      :Config config,
      :FlutterVersion flutterVersion,
      :FileSystem fs,
    ) = toolContext;

    final additionalReplacementValues = <String, String>{
      'buildMode': debuggingOptions.buildInfo.modeName,
      'icuDataPath': artifacts.getArtifactPath(Artifact.icuData, platform: platform),
      'engineRevision': artifacts.usesLocalArtifacts ? 'local' : flutterVersion.engineRevision,
    };

    if (!prebuiltApplication) {
      final String assetBundleDir = getAssetBuildDirectory(config, fs);

      bundleBuilder ??= BundleBuilder(
        context: _LegacyBundleBuilderContext(
          analytics: _analytics,
          buildSystem: _buildSystem,
          buildTargets: _buildTargets,
          featureFlags: _featureFlags,
          toolContext: toolContext,
          visualStudio: VisualStudio(context: toolContext),
        ),
      );

      // this just builds the asset bundle, it's the same as `flutter build bundle`
      await bundleBuilder.build(
        platform: platform,
        buildInfo: debuggingOptions.buildInfo,
        mainPath: mainPath,
        assetDirPath: assetBundleDir,
      );

      // if we have a post build step (needed for some embedders), execute it
      if (_config.postBuildCommand != null) {
        final String? packageName = package.name;
        if (packageName == null) {
          throwToolExit('Could not start app, name for $package is unknown.');
        }
        await _tryPostBuild(
          appName: packageName,
          localPath: assetBundleDir,
          additionalReplacementValues: additionalReplacementValues,
        );
      }
    }

    // install the app on the device
    // (will invoke the uninstall and then the install command internally)
    await installApp(package, userIdentifier: userIdentifier);

    // finally launch the app
    return _getOrCreateAppSession(package).start(
      mainPath: mainPath,
      route: route,
      debuggingOptions: debuggingOptions,
      platformArgs: platformArgs,
      prebuiltApplication: prebuiltApplication,
      userIdentifier: userIdentifier,
      additionalReplacementValues: additionalReplacementValues,
    );
  }

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async {
    if (app == null) {
      return false;
    }
    return _getOrCreateAppSession(app).stop();
  }

  @override
  Future<TargetPlatform> get targetPlatform async => _config.platform ?? TargetPlatform.linux_arm64;

  @override
  Future<CpuArch> get cpuArch async {
    // Custom devices only support Linux target platforms (see
    // CustomDeviceConfig), so the arch is derived from that.
    return switch (_config.platform) {
      TargetPlatform.linux_x64 => CpuArch.x64,
      _ => CpuArch.arm64,
    };
  }

  @override
  Future<bool> uninstallApp(ApplicationPackage app, {String? userIdentifier}) async {
    final String? appName = app.name;
    if (appName == null) {
      return false;
    }
    return tryUninstall(appName: appName);
  }
}

/// A [PollingDeviceDiscovery] that'll try to ping all enabled devices in the
/// [ToolContext.customDevicesConfig] and report the ones that were actually
/// reachable.
class CustomDevices extends PollingDeviceDiscovery {
  /// Create a custom device discovery that pings all enabled devices in the
  /// given [ToolContext.customDevicesConfig].
  CustomDevices({
    required FeatureFlags featureFlags,
    required this._analytics,
    required this._buildSystem,
    required this._buildTargets,
    required ToolContext super.toolContext,
  }) : _featureFlags = featureFlags,
       _customDeviceWorkflow = CustomDeviceWorkflow(featureFlags: featureFlags),
       super('custom devices');

  final CustomDeviceWorkflow _customDeviceWorkflow;
  final Analytics _analytics;
  final BuildSystem _buildSystem;
  final BuildTargets _buildTargets;
  final FeatureFlags _featureFlags;

  @override
  bool get supportsPlatform => true;

  @override
  bool get canListAnything => _customDeviceWorkflow.canListDevices;

  List<CustomDevice> get _enabledCustomDevices {
    return toolContext.customDevicesConfig
        .tryGetDevices()
        .where((CustomDeviceConfig element) => element.enabled)
        .map(
          (CustomDeviceConfig config) => CustomDevice(
            config: config,
            analytics: _analytics,
            buildSystem: _buildSystem,
            buildTargets: _buildTargets,
            featureFlags: _featureFlags,
            toolContext: toolContext,
          ),
        )
        .toList();
  }

  @override
  Future<List<Device>> pollingGetDevices({
    Duration? timeout,
    bool forWirelessDiscovery = false,
  }) async {
    if (!canListAnything) {
      return const <Device>[];
    }

    final List<CustomDevice> devices = _enabledCustomDevices;

    // maps any custom device to whether its reachable or not.
    final pingedDevices = Map<CustomDevice, bool>.fromIterables(
      devices,
      await Future.wait(devices.map((CustomDevice e) => e.tryPing(timeout: timeout))),
    );

    // remove all the devices we couldn't reach.
    pingedDevices.removeWhere((_, bool value) => !value);

    // return only the devices.
    return pingedDevices.keys.toList();
  }

  @override
  Future<List<String>> getDiagnostics() async => const <String>[];

  @override
  List<String> get wellKnownIds => const <String>[];
}

/// Transitional bridge adapting [ToolContext] to [BundleBuilderContext].
class _LegacyBundleBuilderContext implements BundleBuilderContext {
  _LegacyBundleBuilderContext({
    required this.analytics,
    required this.buildSystem,
    required this.buildTargets,
    required this.featureFlags,
    required this._toolContext,
    required this.visualStudio,
  });

  @override
  final Analytics analytics;
  @override
  final BuildSystem buildSystem;
  @override
  final BuildTargets buildTargets;
  @override
  final FeatureFlags featureFlags;
  final ToolContext _toolContext;
  @override
  final VisualStudio visualStudio;

  @override
  Artifacts get artifacts => _toolContext.artifacts;
  @override
  Cache get cache => _toolContext.cache;
  @override
  Config get config => _toolContext.config;
  @override
  FlutterVersion get flutterVersion => _toolContext.flutterVersion;
  @override
  FileSystem get fs => _toolContext.fs;
  @override
  Logger get logger => _toolContext.logger;
  @override
  Platform get platform => _toolContext.platform;
  @override
  ProcessManager get processManager => _toolContext.processManager;
  @override
  FlutterProjectFactory get projectFactory => _toolContext.projectFactory;
}
