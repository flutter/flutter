// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../application_package.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/template.dart';
import '../base/utils.dart';
import '../base/version.dart';
import '../build_info.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../darwin/darwin.dart';
import '../devfs.dart';
import '../device.dart';
import '../device_port_forwarder.dart';
import '../device_vm_service_discovery_for_attach.dart';
import '../features.dart';
import '../macos/cocoapods.dart';
import '../macos/xcode.dart';
import '../mdns_discovery.dart';
import '../project.dart';
import '../protocol_discovery.dart';
import '../vmservice.dart';
import 'application_package.dart';
import 'devices.dart';
import 'ios_workflow.dart';
import 'mac.dart';
import 'plist_parser.dart';
import 'xcodeproj.dart';

const iosSimulatorId = 'apple_ios_simulator';

class IOSSimulators extends PollingDeviceDiscovery {
  IOSSimulators({
    required this._iosSimulatorUtils,
    required this._iosWorkflow,
    required this._platform,
  }) : super('iOS simulators');

  final IOSSimulatorUtils _iosSimulatorUtils;
  final IOSWorkflow _iosWorkflow;
  final Platform _platform;

  @override
  bool get supportsPlatform => _platform.isMacOS;

  @override
  bool get canListAnything => _iosWorkflow.canListDevices;

  @override
  Future<List<Device>> pollingGetDevices({
    Duration? timeout,
    bool forWirelessDiscovery = false,
  }) async => _iosSimulatorUtils.getAttachedDevices();

  @override
  List<String> get wellKnownIds => const <String>[];
}

class IOSSimulatorUtils {
  IOSSimulatorUtils({
    required this._analytics,
    required this._cocoaPods,
    required this._featureFlags,
    required this._plistParser,
    required this._templateRenderer,
    required this._toolContext,
    required this._xcode,
    required this._xcodeProjectInterpreter,
    MDnsVmServiceDiscovery? mdnsVmServiceDiscovery,
  }) {
    final ToolContext(:Logger logger, :Platform platform, :ProcessManager processManager) =
        _toolContext;
    _mdnsVmServiceDiscovery =
        mdnsVmServiceDiscovery ??
        MDnsVmServiceDiscovery(analytics: _analytics, logger: logger, platform: platform);
    _simControl = SimControl(logger: logger, processManager: processManager, xcode: _xcode);
  }

  late final MDnsVmServiceDiscovery _mdnsVmServiceDiscovery;
  late final SimControl _simControl;
  final Xcode _xcode;
  final XcodeProjectInterpreter _xcodeProjectInterpreter;
  final Analytics _analytics;
  final CocoaPods _cocoaPods;
  final FeatureFlags _featureFlags;
  final PlistParser _plistParser;
  final TemplateRenderer _templateRenderer;
  final ToolContext _toolContext;

  Future<List<IOSSimulator>> getAttachedDevices() async {
    if (!_xcode.isInstalledAndMeetsVersionCheck) {
      return <IOSSimulator>[];
    }

    final ToolContext(:Logger logger, :OperatingSystemUtils os) = _toolContext;
    final CpuArch cpuArch = os.hostPlatform.cpuArch;

    final List<BootedSimDevice> connected = await _simControl.getConnectedDevices();
    return connected
        .map<IOSSimulator?>((BootedSimDevice device) {
          final BootedSimDevice(:String? udid, :String? name) = device;
          if (udid == null) {
            logger.printTrace('Could not parse simulator udid');
            return null;
          }
          if (name == null) {
            logger.printTrace('Could not parse simulator name');
            return null;
          }
          return IOSSimulator(
            udid,
            analytics: _analytics,
            cocoaPods: _cocoaPods,
            cpuArch: cpuArch,
            featureFlags: _featureFlags,
            mdnsVmServiceDiscovery: _mdnsVmServiceDiscovery,
            name: name,
            plistParser: _plistParser,
            simControl: _simControl,
            simulatorCategory: device.category,
            templateRenderer: _templateRenderer,
            toolContext: _toolContext,
            xcode: _xcode,
            xcodeProjectInterpreter: _xcodeProjectInterpreter,
          );
        })
        .whereType<IOSSimulator>()
        .toList();
  }

  Future<List<IOSSimulatorRuntime>> getAvailableIOSRuntimes() async {
    if (!_xcode.isInstalledAndMeetsVersionCheck || !_xcode.isSimctlInstalled) {
      return <IOSSimulatorRuntime>[];
    }

    return _simControl.listAvailableIOSRuntimes();
  }
}

/// A wrapper around the `simctl` command line tool.
class SimControl {
  SimControl({required Logger logger, required ProcessManager processManager, required this._xcode})
    : _logger = logger,
      _processUtils = ProcessUtils(processManager: processManager, logger: logger);

  final Logger _logger;
  final ProcessUtils _processUtils;
  final Xcode _xcode;

  /// Runs `simctl list --json` and returns the JSON of
  /// the corresponding section.
  Future<Map<String, Object?>> _listBootedDevices() async {
    // Sample output from `simctl list available booted --json`:
    //
    // {
    //   "devices" : {
    //     "com.apple.CoreSimulator.SimRuntime.iOS-14-0" : [
    //       {
    //         "lastBootedAt" : "2022-07-26T01:46:23Z",
    //         "dataPath" : "\/Users\/magder\/Library\/Developer\/CoreSimulator\/Devices\/9EC90A99-6924-472D-8CDD-4D8234AB4779\/data",
    //         "dataPathSize" : 1620578304,
    //         "logPath" : "\/Users\/magder\/Library\/Logs\/CoreSimulator\/9EC90A99-6924-472D-8CDD-4D8234AB4779",
    //         "udid" : "9EC90A99-6924-472D-8CDD-4D8234AB4779",
    //         "isAvailable" : true,
    //         "logPathSize" : 9740288,
    //         "deviceTypeIdentifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-11",
    //         "state" : "Booted",
    //         "name" : "iPhone 11"
    //       }
    //     ],
    //     "com.apple.CoreSimulator.SimRuntime.iOS-13-0" : [
    //
    //     ],
    //     "com.apple.CoreSimulator.SimRuntime.iOS-12-4" : [
    //
    //     ],
    //     "com.apple.CoreSimulator.SimRuntime.iOS-16-0" : [
    //
    //     ]
    //   }
    // }

    final command = <String>[
      ..._xcode.xcrunCommand(),
      'simctl',
      'list',
      'devices',
      'booted',
      'iOS',
      '--json',
    ];
    _logger.printTrace(command.join(' '));
    final RunResult results;
    try {
      results = await _processUtils.run(command);
    } on Exception catch (exception) {
      _logger.printError('Error executing simctl:\n$exception');
      return <String, Map<String, Object?>>{};
    }
    if (results.exitCode != 0) {
      _logger.printError('Error executing simctl: ${results.exitCode}\n${results.stderr}');
      return <String, Map<String, Object?>>{};
    }
    try {
      final Object? decodeResult = (json.decode(results.stdout) as Map<String, Object?>)['devices'];
      if (decodeResult is Map<String, Object?>) {
        return decodeResult;
      }
      _logger.printError('simctl returned unexpected JSON response: ${results.stdout}');
      return <String, Object>{};
    } on FormatException {
      // We failed to parse the simctl output, or it returned junk.
      // One known message is "Install Started" isn't valid JSON but is
      // returned sometimes.
      _logger.printError('simctl returned non-JSON response: ${results.stdout}');
      return <String, Object>{};
    }
  }

  /// Returns all the connected simulator devices.
  Future<List<BootedSimDevice>> getConnectedDevices() async {
    if (!await _xcode.isSimctlInstalledAsync()) {
      _logger.printTrace('Skipping iOS simulator discovery because simctl is not available.');
      return <BootedSimDevice>[];
    }

    final Map<String, Object?> devicesSection = await _listBootedDevices();

    return <BootedSimDevice>[
      for (final String deviceCategory in devicesSection.keys)
        if (devicesSection[deviceCategory] case final List<Object?> devicesData)
          for (final Object? data in devicesData.map<Map<String, Object?>?>(castStringKeyedMap))
            if (data is Map<String, Object?>) BootedSimDevice(deviceCategory, data),
    ];
  }

  Future<bool> isInstalled(String deviceId, String appId) {
    return _processUtils.exitsHappy(<String>[
      ..._xcode.xcrunCommand(),
      'simctl',
      'get_app_container',
      deviceId,
      appId,
    ]);
  }

  Future<RunResult> install(String deviceId, String appPath) async {
    RunResult result;
    try {
      result = await _processUtils.run(<String>[
        ..._xcode.xcrunCommand(),
        'simctl',
        'install',
        deviceId,
        appPath,
      ], throwOnError: true);
    } on ProcessException catch (exception) {
      throwToolExit(
        'Unable to install $appPath on $deviceId. This is sometimes caused by a malformed plist file:\n$exception',
      );
    }
    return result;
  }

  Future<RunResult> uninstall(String deviceId, String appId) async {
    RunResult result;
    try {
      result = await _processUtils.run(<String>[
        ..._xcode.xcrunCommand(),
        'simctl',
        'uninstall',
        deviceId,
        appId,
      ], throwOnError: true);
    } on ProcessException catch (exception) {
      throwToolExit('Unable to uninstall $appId from $deviceId:\n$exception');
    }
    return result;
  }

  Future<RunResult> launch(
    String deviceId,
    String appIdentifier, [
    List<String>? launchArgs,
  ]) async {
    RunResult result;
    try {
      result = await _processUtils.run(<String>[
        ..._xcode.xcrunCommand(),
        'simctl',
        'launch',
        deviceId,
        appIdentifier,
        ...?launchArgs,
      ], throwOnError: true);
    } on ProcessException catch (exception) {
      throwToolExit('Unable to launch $appIdentifier on $deviceId:\n$exception');
    }
    return result;
  }

  Future<RunResult> stopApp(String deviceId, String appIdentifier) async {
    RunResult result;
    try {
      result = await _processUtils.run(<String>[
        ..._xcode.xcrunCommand(),
        'simctl',
        'terminate',
        deviceId,
        appIdentifier,
      ], throwOnError: true);
    } on ProcessException catch (exception) {
      throwToolExit('Unable to terminate $appIdentifier on $deviceId:\n$exception');
    }
    return result;
  }

  Future<void> takeScreenshot(String deviceId, String outputPath) async {
    try {
      await _processUtils.run(<String>[
        ..._xcode.xcrunCommand(),
        'simctl',
        'io',
        deviceId,
        'screenshot',
        outputPath,
      ], throwOnError: true);
    } on ProcessException catch (exception) {
      _logger.printError('Unable to take screenshot of $deviceId:\n$exception');
    }
  }

  Future<Process> startRecordVideo(String deviceId, String outputPath) async {
    try {
      return await _processUtils.start(<String>[
        ..._xcode.xcrunCommand(),
        'simctl',
        'io',
        deviceId,
        'recordVideo',
        '--codec',
        'h264',
        '--force',
        outputPath,
      ]);
    } on ProcessException catch (exception) {
      throwToolExit('Unable to record video of $deviceId:\n$exception');
    }
  }

  /// Runs `simctl list runtimes available iOS --json` and returns all available iOS simulator runtimes.
  Future<List<IOSSimulatorRuntime>> listAvailableIOSRuntimes() async {
    final runtimes = <IOSSimulatorRuntime>[];
    final RunResult results = await _processUtils.run(<String>[
      ..._xcode.xcrunCommand(),
      'simctl',
      'list',
      'runtimes',
      'available',
      'iOS',
      '--json',
    ]);

    if (results.exitCode != 0) {
      _logger.printError('Error executing simctl: ${results.exitCode}\n${results.stderr}');
      return runtimes;
    }

    try {
      final Object? decodeResult =
          (json.decode(results.stdout) as Map<String, Object?>)['runtimes'];
      if (decodeResult is List<Object?>) {
        for (final Object? runtimeData in decodeResult) {
          if (runtimeData is Map<String, Object?>) {
            runtimes.add(IOSSimulatorRuntime.fromJson(runtimeData));
          }
        }
      }

      return runtimes;
    } on FormatException {
      // We failed to parse the simctl output, or it returned junk.
      // One known message is "Install Started" isn't valid JSON but is
      // returned sometimes.
      _logger.printError('simctl returned non-JSON response: ${results.stdout}');
      return runtimes;
    }
  }
}

class BootedSimDevice {
  BootedSimDevice(this.category, this.data);

  final String category;
  final Map<String, Object?> data;

  String? get name => data['name']?.toString();
  String? get udid => data['udid']?.toString();
}

class IOSSimulator extends Device {
  IOSSimulator(
    super.id, {
    required this._analytics,
    required this._cocoaPods,
    required this._cpuArch,
    required this._featureFlags,
    required this._mdnsVmServiceDiscovery,
    required this.name,
    required this._plistParser,
    required this._simControl,
    required this.simulatorCategory,
    required this._templateRenderer,
    required this.toolContext,
    required this._xcode,
    required this._xcodeProjectInterpreter,
  }) : super(
         category: Category.mobile,
         ephemeral: true,
         logger: toolContext.logger,
         platformType: PlatformType.ios,
       );

  @protected
  final ToolContext toolContext;

  @override
  final String name;

  final String simulatorCategory;

  final MDnsVmServiceDiscovery _mdnsVmServiceDiscovery;
  final SimControl _simControl;

  final CpuArch _cpuArch;
  final Analytics _analytics;
  final CocoaPods _cocoaPods;
  final FeatureFlags _featureFlags;
  final PlistParser _plistParser;
  final TemplateRenderer _templateRenderer;
  final Xcode _xcode;
  final XcodeProjectInterpreter _xcodeProjectInterpreter;

  @override
  DevFSWriter createDevFSWriter(ApplicationPackage? app, String? userIdentifier) {
    return LocalDevFSWriter(fileSystem: toolContext.fs);
  }

  @override
  Future<bool> get isLocalEmulator async => true;

  @override
  Future<String> get emulatorId async => iosSimulatorId;

  @override
  bool get supportsHotReload => true;

  @override
  bool get supportsHotRestart => true;

  @override
  bool get supportsFlavors => true;

  @override
  Future<bool> get supportsHardwareRendering async => false;

  @override
  bool supportsRuntimeMode(BuildMode buildMode) => buildMode == BuildMode.debug;

  @override
  Future<CpuArch> get cpuArch async => _cpuArch;

  final _logReaders = <IOSApp?, _IOSSimulatorLogReader>{};
  _IOSSimulatorDevicePortForwarder? _portForwarder;

  @override
  Future<bool> isAppInstalled(ApplicationPackage app, {String? userIdentifier}) {
    return _simControl.isInstalled(id, app.id);
  }

  @override
  Future<bool> isLatestBuildInstalled(ApplicationPackage app) async => false;

  @override
  Future<bool> installApp(covariant IOSApp app, {String? userIdentifier}) async {
    try {
      await _simControl.install(id, app.simulatorBundlePath);
      return true;
    } on Exception {
      return false;
    }
  }

  @override
  Future<bool> uninstallApp(ApplicationPackage app, {String? userIdentifier}) async {
    try {
      await _simControl.uninstall(id, app.id);
      return true;
    } on Exception {
      return false;
    }
  }

  @override
  Future<bool> isSupported() async {
    if (!toolContext.platform.isMacOS) {
      _supportMessage = 'iOS devices require a Mac host machine.';
      return false;
    }

    // Check if the device is part of a blocked category.
    // We do not yet support WatchOS or tvOS devices.
    final blocklist = RegExp(r'Apple (TV|Watch)', caseSensitive: false);
    if (blocklist.hasMatch(name)) {
      _supportMessage = 'Flutter does not support Apple TV or Apple Watch.';
      return false;
    }
    return true;
  }

  String? _supportMessage;

  @override
  Future<String> supportMessage() async {
    if (await isSupported()) {
      return 'Supported';
    }

    return _supportMessage ?? 'Unknown';
  }

  @override
  Future<LaunchResult> startApp(
    IOSApp package, {
    String? mainPath,
    String? route,
    required DebuggingOptions debuggingOptions,
    Map<String, Object?> platformArgs = const <String, Object?>{},
    bool prebuiltApplication = false,
    String? userIdentifier,
  }) async {
    final ToolContext(:FileSystem fs, :Logger logger) = toolContext;
    if (!prebuiltApplication && package is BuildableIOSApp) {
      logger.printTrace('Building ${package.name} for $id.');

      try {
        await _setupUpdatedApplicationBundle(package, debuggingOptions.buildInfo, mainPath);
      } on ToolExit catch (e) {
        logger.printError('${e.message}');
        return LaunchResult.failed();
      }
    } else {
      if (!await installApp(package)) {
        return LaunchResult.failed();
      }
    }

    // Prepare launch arguments.
    final List<String> launchArguments = debuggingOptions.getIOSLaunchArguments(
      EnvironmentType.simulator,
      route,
      platformArgs,
    );

    ProtocolDiscovery? vmServiceDiscovery;
    if (debuggingOptions.debuggingEnabled) {
      final _IOSSimulatorLogReader logReader = getLogReader(app: package);
      vmServiceDiscovery = ProtocolDiscovery.vmService(
        logReader,
        ipv6: debuggingOptions.ipv6,
        hostPort: debuggingOptions.hostVmServicePort,
        devicePort: debuggingOptions.deviceVmServicePort,
        logger: logger,
      );
      // Launch the app only after the log stream is ready; otherwise the
      // Dart VM Service URL it logs on startup can be missed.
      const warningDelay = Duration(seconds: 30);
      final timer = Timer(warningDelay, () {
        logger.printError(
          'The iOS simulator log stream did not start after ${warningDelay.inSeconds} seconds. '
          'This is taking much longer than expected...',
        );
      });
      await logReader._ready.future;
      timer.cancel();
    }

    // Launch the updated application in the simulator.
    try {
      // Use the built application's Info.plist to get the bundle identifier,
      // which should always yield the correct value and does not require
      // parsing the xcodeproj or configuration files.
      // See https://github.com/flutter/flutter/issues/31037 for more information.
      final String plistPath = fs.path.join(package.simulatorBundlePath, 'Info.plist');
      final String? bundleIdentifier = _plistParser.getValueFromFile<String>(
        plistPath,
        PlistParser.kCFBundleIdentifierKey,
      );
      if (bundleIdentifier == null) {
        logger.printError(
          'Invalid prebuilt iOS app. Info.plist does not contain bundle identifier',
        );
        return LaunchResult.failed();
      }

      await _simControl.launch(id, bundleIdentifier, launchArguments);
    } on Exception catch (error) {
      logger.printError('$error');
      return LaunchResult.failed();
    }

    if (!debuggingOptions.debuggingEnabled) {
      return LaunchResult.succeeded();
    }

    // Wait for the service protocol port here. This will complete once the
    // device has printed "Dart VM Service is listening on..."
    logger.printTrace('Waiting for VM Service port to be available...');

    try {
      final Uri? deviceUri = await vmServiceDiscovery?.uri;
      if (deviceUri != null) {
        return LaunchResult.succeeded(vmServiceUri: deviceUri);
      }
      logger.printError(
        'Error waiting for a debug connection: '
        'The log reader failed unexpectedly',
      );
    } on Exception catch (error) {
      logger.printError('Error waiting for a debug connection: $error');
    } finally {
      await vmServiceDiscovery?.cancel();
    }
    return LaunchResult.failed();
  }

  Future<void> _setupUpdatedApplicationBundle(
    BuildableIOSApp app,
    BuildInfo buildInfo,
    String? mainPath,
  ) async {
    final ToolContext(:FileSystem fs, :Logger logger, :ProcessUtils processUtils) = toolContext;
    // Step 1: Build the Xcode project.
    // The build mode for the simulator is always debug.
    assert(buildInfo.isDebug);

    final XcodeBuildResult buildResult = await buildXcodeProject(
      analytics: _analytics,
      app: app,
      buildInfo: buildInfo,
      featureFlags: _featureFlags,
      plistParser: _plistParser,
      templateRenderer: _templateRenderer,
      toolContext: toolContext,
      xcodeProjectInterpreter: _xcodeProjectInterpreter,
      targetOverride: mainPath,
      environmentType: EnvironmentType.simulator,
      deviceID: id,
      cocoaPods: _cocoaPods,
      xcode: _xcode,
    );
    if (!buildResult.success) {
      await diagnoseXcodeBuildFailure(
        buildResult,
        analytics: _analytics,
        fileSystem: fs,
        logger: logger,
        platform: FlutterDarwinPlatform.ios,
        processUtils: processUtils,
        project: app.project.parent,
        xcode: _xcode,
        device: this,
      );
      throwToolExit('Could not build the application for the simulator.');
    }

    // Step 2: Assert that the Xcode project was successfully built.
    final Directory bundle = fs.directory(app.simulatorBundlePath);
    final bool bundleExists = bundle.existsSync();
    if (!bundleExists) {
      throwToolExit('Could not find the built application bundle at ${bundle.path}.');
    }

    // Step 3: Install the updated bundle to the simulator.
    await _simControl.install(id, fs.path.absolute(bundle.path));
  }

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async {
    if (app == null) {
      return false;
    }
    return (await _simControl.stopApp(id, app.id)).exitCode == 0;
  }

  String get logFilePath {
    final ToolContext(:FileSystem fs, :FileSystemUtils fileSystemUtils, :Platform platform) =
        toolContext;
    final String? logPath = platform.environment['IOS_SIMULATOR_LOG_FILE_PATH'];
    return logPath != null
        ? logPath.replaceAll('%{id}', id)
        : fs.path.join(
            fileSystemUtils.homeDirPath!,
            'Library',
            'Logs',
            'CoreSimulator',
            id,
            'system.log',
          );
  }

  @override
  Future<TargetPlatform> get targetPlatform async => TargetPlatform.ios;

  @override
  Future<String> get sdkNameAndVersion async => simulatorCategory;

  final _iosSdkRegExp = RegExp(r'iOS( |-)(\d+)');

  Future<int> get sdkMajorVersion async {
    final Match? sdkMatch = _iosSdkRegExp.firstMatch(await sdkNameAndVersion);
    return int.parse(sdkMatch?.group(2) ?? '11');
  }

  @override
  _IOSSimulatorLogReader getLogReader({covariant IOSApp? app, bool includePastLogs = false}) {
    assert(!includePastLogs, 'Past log reading not supported on iOS simulators.');
    return _logReaders.putIfAbsent(
      app,
      () => _IOSSimulatorLogReader(this, app, logger: toolContext.logger),
    );
  }

  @override
  DevicePortForwarder get portForwarder =>
      _portForwarder ??= _IOSSimulatorDevicePortForwarder(this);

  @override
  void clearLogs() {
    final File logFile = toolContext.fs.file(logFilePath);
    if (logFile.existsSync()) {
      final RandomAccessFile randomFile = logFile.openSync(mode: FileMode.write);
      randomFile.truncateSync(0);
      randomFile.closeSync();
    }
  }

  Future<void> ensureLogsExists() async {
    if (await sdkMajorVersion < 11) {
      final File logFile = toolContext.fs.file(logFilePath);
      if (!logFile.existsSync()) {
        logFile.writeAsBytesSync(<int>[]);
      }
    }
  }

  @override
  VMServiceDiscoveryForAttach getVMServiceDiscoveryForAttach({
    String? appId,
    String? fuchsiaModule,
    int? filterDevicePort,
    int? expectedHostPort,
    required bool ipv6,
    required Logger logger,
  }) {
    final mdnsVMServiceDiscoveryForAttach = MdnsVMServiceDiscoveryForAttach(
      device: this,
      appId: appId,
      deviceVmservicePort: filterDevicePort,
      hostVmservicePort: expectedHostPort,
      mdnsVmServiceDiscovery: _mdnsVmServiceDiscovery,
      // Do not throw on error since DelegateVMServiceDiscoveryForAttach falls
      // back to log-based protocol discovery.
      throwOnError: false,
      useDeviceIPAsHost: false,
      usesIpv6: ipv6,
    );

    return DelegateVMServiceDiscoveryForAttach(<VMServiceDiscoveryForAttach>[
      mdnsVMServiceDiscoveryForAttach,
      super.getVMServiceDiscoveryForAttach(
        appId: appId,
        fuchsiaModule: fuchsiaModule,
        filterDevicePort: filterDevicePort,
        expectedHostPort: expectedHostPort,
        ipv6: ipv6,
        logger: logger,
      ),
    ]);
  }

  @override
  bool get supportsScreenshot => true;

  @override
  bool get supportsScreenRecording => true;

  @override
  Future<void> takeScreenshot(File outputFile) {
    return _simControl.takeScreenshot(id, outputFile.path);
  }

  @override
  Future<ScreenRecording> startScreenRecording(File outputFile, {Duration? duration}) async {
    final Process process = await _simControl.startRecordVideo(id, outputFile.path);
    unawaited(process.stdout.drain<void>());
    final stderrBuf = StringBuffer();
    final recordingStarted = Completer<void>();
    final Future<void> stderrFuture = process.stderr
        .transform(utf8AllowMalformed.decoder)
        .transform(const LineSplitter())
        .forEach((String line) {
          stderrBuf.writeln(line);
          if (!recordingStarted.isCompleted && line.contains('Recording started')) {
            recordingStarted.complete();
          }
        });

    Future<void> runRecording() async {
      if (duration != null) {
        // Wait for simctl to confirm recording started, with a timeout.
        try {
          await Future.any<void>(<Future<void>>[recordingStarted.future, process.exitCode])
              .timeout(const Duration(seconds: 10));
        } on TimeoutException {
          // Fall through; start the timer even if the confirmation line wasn't seen.
        }

        try {
          await process.exitCode.timeout(duration);
        } on TimeoutException {
          ProcessSignal.sigint.kill(process);
        }
      }
      final (int exitCode, _) = await (process.exitCode, stderrFuture).wait;
      const allowedExitCodes = <int>{0, 130, 143, -2, -15};
      if (!allowedExitCodes.contains(exitCode)) {
        throwToolExit('Screen recording failed (exit $exitCode): ${stderrBuf.toString().trim()}');
      }
    }

    return _IOSSimulatorScreenRecording(process, runRecording());
  }

  @override
  bool isSupportedForProject(FlutterProject flutterProject) {
    return flutterProject.ios.existsSync();
  }

  @override
  Future<void> dispose() async {
    await Future.wait(<Future<void>>[
      for (final DeviceLogReader logReader in _logReaders.values) logReader.dispose(),
    ]);
    await _portForwarder?.dispose();
  }

  Future<Process> _launchDeviceSystemLogTool() async {
    return toolContext.processUtils.start(<String>['tail', '-n', '0', '-F', logFilePath]);
  }

  Future<Process> _launchDeviceUnifiedLogging(String? appName) async {
    // Make NSPredicate concatenation easier to read.
    String orP(List<String> clauses) => '(${clauses.join(" OR ")})';
    String andP(List<String> clauses) => clauses.join(' AND ');
    String notP(String clause) => 'NOT($clause)';

    final String predicate = andP(<String>[
      'eventType = logEvent',
      if (appName != null) 'processImagePath ENDSWITH "$appName"',
      // Either from Flutter or Swift (maybe assertion or fatal error) or from the app itself.
      orP(<String>[
        'senderImagePath ENDSWITH "/Flutter"',
        'senderImagePath ENDSWITH "/libswiftCore.dylib"',
        'processImageUUID == senderImageUUID',
        'eventMessage CONTAINS "UIScene life cycle is required"',
        'eventMessage CONTAINS "`UIScene` lifecycle will soon be required"',
        'eventMessage CONTAINS "This process does not adopt UIScene lifecycle."',
      ]),
      // Filter out some messages that clearly aren't related to Flutter.
      notP('eventMessage CONTAINS ": could not find icon for representation -> com.apple."'),
      notP('eventMessage BEGINSWITH "assertion failed: "'),
      notP('eventMessage CONTAINS " libxpc.dylib "'),
    ]);

    return toolContext.processUtils.start(<String>[
      ..._xcode.xcrunCommand(),
      'simctl',
      'spawn',
      id,
      'log',
      'stream',
      '--style',
      'json',
      '--predicate',
      predicate,
    ]);
  }

  Future<Process?> _launchSystemLogTool() async {
    // Versions of iOS prior to 11 tail the simulator syslog file.
    if (await sdkMajorVersion < 11) {
      return toolContext.processUtils.start(<String>[
        'tail',
        '-n',
        '0',
        '-F',
        '/private/var/log/system.log',
      ]);
    }

    // For iOS 11 and later, all relevant detail is in the device log.
    return null;
  }
}

class _IOSSimulatorScreenRecording implements ScreenRecording {
  _IOSSimulatorScreenRecording(this._process, this.done);

  final Process _process;

  @override
  final Future<void> done;

  @override
  Future<void> stop() async {
    ProcessSignal.sigint.kill(_process);
    await done;
  }
}

class IOSSimulatorRuntime {
  IOSSimulatorRuntime._({
    this.bundlePath,
    this.buildVersion,
    this.platform,
    this.runtimeRoot,
    this.identifier,
    this.version,
    this.isInternal,
    this.isAvailable,
    this.name,
  });

  // Example:
  // {
  //   "bundlePath" : "\/Library\/Developer\/CoreSimulator\/Volumes\/iOS_21A5277g\/Library\/Developer\/CoreSimulator\/Profiles\/Runtimes\/iOS 17.0.simruntime",
  //   "buildversion" : "21A5277g",
  //   "platform" : "iOS",
  //   "runtimeRoot" : "\/Library\/Developer\/CoreSimulator\/Volumes\/iOS_21A5277g\/Library\/Developer\/CoreSimulator\/Profiles\/Runtimes\/iOS 17.0.simruntime\/Contents\/Resources\/RuntimeRoot",
  //   "identifier" : "com.apple.CoreSimulator.SimRuntime.iOS-17-0",
  //   "version" : "17.0",
  //   "isInternal" : false,
  //   "isAvailable" : true,
  //   "name" : "iOS 17.0",
  //   "supportedDeviceTypes" : [
  //     {
  //       "bundlePath" : "\/Applications\/Xcode.app\/Contents\/Developer\/Platforms\/iPhoneOS.platform\/Library\/Developer\/CoreSimulator\/Profiles\/DeviceTypes\/iPhone 8.simdevicetype",
  //       "name" : "iPhone 8",
  //       "identifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-8",
  //       "productFamily" : "iPhone"
  //     }
  //   ]
  // },
  factory IOSSimulatorRuntime.fromJson(Map<String, Object?> data) {
    return IOSSimulatorRuntime._(
      bundlePath: data['bundlePath']?.toString(),
      buildVersion: data['buildversion']?.toString(),
      platform: data['platform']?.toString(),
      runtimeRoot: data['runtimeRoot']?.toString(),
      identifier: data['identifier']?.toString(),
      version: Version.parse(data['version']?.toString()),
      isInternal: data['isInternal'] is bool? ? data['isInternal'] as bool? : null,
      isAvailable: data['isAvailable'] is bool? ? data['isAvailable'] as bool? : null,
      name: data['name']?.toString(),
    );
  }

  final String? bundlePath;
  final String? buildVersion;
  final String? platform;
  final String? runtimeRoot;
  final String? identifier;
  final Version? version;
  final bool? isInternal;
  final bool? isAvailable;
  final String? name;
}

/// Launches the device log reader process on the host and parses the syslog.
@visibleForTesting
Future<Process> launchDeviceSystemLogTool(IOSSimulator device) =>
    device._launchDeviceSystemLogTool();

/// Launches the device log reader process on the host and parses unified logging.
@visibleForTesting
Future<Process> launchDeviceUnifiedLogging(IOSSimulator device, String? appName) =>
    device._launchDeviceUnifiedLogging(appName);

@visibleForTesting
Future<Process?> launchSystemLogTool(IOSSimulator device) => device._launchSystemLogTool();

class _IOSSimulatorLogReader extends SharedIOSDeviceLogReader {
  _IOSSimulatorLogReader(this.device, IOSApp? app, {required this._logger})
    : _appName = app?.name?.replaceAll('.app', '') {
    final uisceneCrashInterceptor = LogInterceptor(
      identifier: 'uiscene_crash',
      pattern: RegExp(r'UIScene life\s?cycle is required'),
      action: (String message) {
        throwToolExit(kUISceneMigrationRequiredError);
      },
      excludeFromStream: false,
    );
    addLogInterceptor(uisceneCrashInterceptor);
  }

  final IOSSimulator device;
  final Logger _logger;

  final String? _appName;

  late final _linesController = StreamController<String>.broadcast(
    onListen: _start,
    onCancel: _stop,
  );

  /// Completes once the log stream is ready to deliver events, or has exited.
  ///
  /// `log stream` is ready once it prints its first line (a "Filtering the log
  /// data using ..." header).
  ///
  /// Recreated on every listen, since each one starts a new `log stream`.
  var _ready = Completer<void>();

  @override
  @visibleForTesting
  StreamController<String> get linesController => _linesController;

  // We log from two files: the device and the system log.
  Process? _deviceProcess;
  Process? _systemProcess;

  @override
  Stream<String> get logLines => _linesController.stream;

  @override
  String get name => device.name;

  Future<void> _start() async {
    // Use a local so that a previous process exiting late cannot complete it.
    _ready = Completer<void>();
    final Completer<void> ready = _ready;
    // Unified logging iOS 11 and greater (introduced in iOS 10).
    if (await device.sdkMajorVersion >= 11) {
      _deviceProcess = await launchDeviceUnifiedLogging(device, _appName);
      _deviceProcess?.stdout.transform(utf8LineDecoder).listen((String line) {
        if (!ready.isCompleted) {
          ready.complete();
        }
        _onUnifiedLoggingLine(line);
      });
      _deviceProcess?.stderr.transform(utf8LineDecoder).listen(_onUnifiedLoggingLine);
    } else {
      // Fall back to syslog parsing.
      await device.ensureLogsExists();
      _deviceProcess = await launchDeviceSystemLogTool(device);
      _deviceProcess?.stdout.transform(utf8LineDecoder).listen(_onSysLogDeviceLine);
      _deviceProcess?.stderr.transform(utf8LineDecoder).listen(_onSysLogDeviceLine);
    }

    // Track system.log crashes.
    // ReportCrash[37965]: Saved crash report for FlutterRunner[37941]...
    _systemProcess = await launchSystemLogTool(device);
    if (_systemProcess != null) {
      _systemProcess?.stdout.transform(utf8LineDecoder).listen(_onSystemLine);
      _systemProcess?.stderr.transform(utf8LineDecoder).listen(_onSystemLine);
    }

    // We don't want to wait for the process or its callback. Best effort
    // cleanup in the callback.
    unawaited(
      _deviceProcess?.exitCode.whenComplete(() {
        if (!ready.isCompleted) {
          ready.complete();
        }
        if (_linesController.hasListener) {
          _linesController.close();
        }
      }),
    );
  }

  // Match the log prefix (in order to shorten it):
  // * Xcode 8: Sep 13 15:28:51 cbracken-macpro localhost Runner[37195]: (Flutter) The Dart VM service is listening on http://127.0.0.1:57701/
  // * Xcode 9: 2017-09-13 15:26:57.228948-0700  localhost Runner[37195]: (Flutter) The Dart VM service is listening on http://127.0.0.1:57701/
  static final _mapRegex = RegExp(r'\S+ +\S+ +(?:\S+) (.+?(?=\[))\[\d+\]\)?: (\(.*?\))? *(.*)$');

  // Jan 31 19:23:28 --- last message repeated 1 time ---
  static final _lastMessageSingleRegex = RegExp(
    r'\S+ +\S+ +\S+ --- last message repeated 1 time ---$',
  );
  static final _lastMessageMultipleRegex = RegExp(
    r'\S+ +\S+ +\S+ --- last message repeated (\d+) times ---$',
  );

  static final _flutterRunnerRegex = RegExp(r' FlutterRunner\[\d+\] ');

  // Remember what we did with the last line, in case we need to process
  // a multiline record
  var _lastLineMatched = false;

  String? _filterDeviceLine(String string) {
    final Match? match = _mapRegex.matchAsPrefix(string);
    if (match != null) {
      // The category contains the text between the date and the PID. Depending on which version of iOS being run,
      // it can contain "hostname App Name" or just "App Name".
      final String? category = match.group(1);
      final String? tag = match.group(2);
      final String? content = match.group(3);

      // Filter out log lines from an app other than this one (category doesn't match the app name).
      // If the hostname is included in the category, check that it doesn't end with the app name.
      final String? appName = _appName;
      if (appName != null && category != null && !category.endsWith(appName)) {
        return null;
      }

      if (tag != null && tag != '(Flutter)') {
        return null;
      }

      // Filter out some messages that clearly aren't related to Flutter.
      if (string.contains(': could not find icon for representation -> com.apple.')) {
        return null;
      }

      // assertion failed: 15G1212 13E230: libxpc.dylib + 57882 [66C28065-C9DB-3C8E-926F-5A40210A6D1B]: 0x7d
      if (content != null &&
          content.startsWith('assertion failed: ') &&
          content.contains(' libxpc.dylib ')) {
        return null;
      }

      if (appName == null) {
        return '$category: $content';
      } else if (category != null && (category == appName || category.endsWith(' $appName'))) {
        return content;
      }

      return null;
    }

    if (string.startsWith('Filtering the log data using ')) {
      return null;
    }

    if (string.startsWith('Timestamp                       (process)[PID]')) {
      return null;
    }

    if (_lastMessageSingleRegex.matchAsPrefix(string) != null) {
      return null;
    }

    if (RegExp(r'assertion failed: .* libxpc.dylib .* 0x7d$').matchAsPrefix(string) != null) {
      return null;
    }

    // Starts with space(s) - continuation of the multiline message
    if (RegExp(r'\s+').matchAsPrefix(string) != null && !_lastLineMatched) {
      return null;
    }

    return string;
  }

  String? _lastLine;

  void _onSysLogDeviceLine(String line) {
    _logger.printTrace('[DEVICE LOG] $line');
    final Match? multi = _lastMessageMultipleRegex.matchAsPrefix(line);

    if (multi != null) {
      if (_lastLine != null) {
        int repeat = int.parse(multi.group(1)!);
        repeat = math.max(0, math.min(100, repeat));
        for (var i = 1; i < repeat; i++) {
          addLogToStream(_lastLine!);
        }
      }
    } else {
      _lastLine = _filterDeviceLine(line);
      if (_lastLine != null) {
        addLogToStream(_lastLine!);
        _lastLineMatched = true;
      } else {
        _lastLineMatched = false;
      }
    }
  }

  //   "eventMessage" : "flutter: 21",
  static final _unifiedLoggingEventMessageRegex = RegExp(r'.*"eventMessage" : (".*")');
  void _onUnifiedLoggingLine(String line) {
    // The log command predicate handles filtering, so every log eventMessage should be decoded and added.
    final Match? eventMessageMatch = _unifiedLoggingEventMessageRegex.firstMatch(line);
    if (eventMessageMatch != null) {
      final String message = eventMessageMatch.group(1)!;
      try {
        final Object? decodedJson = jsonDecode(message);
        if (decodedJson is String) {
          addLogToStream(decodedJson);
        }
      } on FormatException {
        _logger.printError('Logger returned non-JSON response: $message');
      }
    }
  }

  String _filterSystemLog(String string) {
    final Match? match = _mapRegex.matchAsPrefix(string);
    return match == null ? string : '${match.group(1)}: ${match.group(2)}';
  }

  void _onSystemLine(String line) {
    _logger.printTrace('[SYS LOG] $line');
    if (!_flutterRunnerRegex.hasMatch(line)) {
      return;
    }

    final String filteredLine = _filterSystemLog(line);

    addLogToStream(filteredLine);
  }

  void _stop() {
    _deviceProcess?.kill();
    _systemProcess?.kill();
  }

  @override
  Future<void> dispose() async {
    _stop();
  }

  @override
  Future<void> provideVmService(FlutterVmService connectedVmService) async {}
}

class _IOSSimulatorDevicePortForwarder extends DevicePortForwarder {
  _IOSSimulatorDevicePortForwarder(this.device);

  final IOSSimulator device;

  final _ports = <ForwardedPort>[];

  @override
  List<ForwardedPort> get forwardedPorts => _ports;

  @override
  Future<int> forward(int devicePort, {int? hostPort}) async {
    if (hostPort == null || hostPort == 0) {
      hostPort = devicePort;
    }
    assert(devicePort == hostPort);
    _ports.add(ForwardedPort(devicePort, hostPort));
    return hostPort;
  }

  @override
  Future<void> unforward(ForwardedPort forwardedPort) async {
    _ports.remove(forwardedPort);
  }

  @override
  Future<void> dispose() async {
    final portsCopy = List<ForwardedPort>.of(_ports);
    for (final port in portsCopy) {
      await unforward(port);
    }
  }
}

/// Provides access to [IOSSimulatorUtils].
abstract interface class IOSSimulatorUtilsProvider {
  IOSSimulatorUtils get iosSimulatorUtils;
}
