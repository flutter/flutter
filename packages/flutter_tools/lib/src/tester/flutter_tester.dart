// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:process/process.dart';

import '../application_package.dart';
import '../artifacts.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../bundle.dart';
import '../bundle_builder.dart';
import '../context/tool_context.dart';
import '../desktop_device.dart';
import '../devfs.dart';
import '../device.dart';
import '../device_port_forwarder.dart';
import '../features.dart';
import '../native_assets.dart';
import '../project.dart';
import '../protocol_discovery.dart';
import '../reporting/analytics_provider.dart';
import '../version.dart';

/// Dependencies required by [FlutterTesterDevice] and [FlutterTesterDevices].
abstract interface class FlutterTesterDeviceContext
    implements
        AnalyticsProvider,
        ArtifactsProvider,
        BuildSystemProvider,
        BuildTargetsProvider,
        ConfigProvider,
        FeatureFlagsProvider,
        FileSystemProvider,
        FlutterProjectFactoryProvider,
        FlutterVersionProvider,
        LoggerProvider,
        NativeAssetsBuilderProvider,
        PlatformProvider,
        ProcessManagerProvider,
        // TODO(chingjun): Remove once BundleBuilder no longer requires ToolContext.
        ToolContextProvider {}

class FlutterTesterApp extends ApplicationPackage {
  factory FlutterTesterApp.fromCurrentDirectory(FileSystem fileSystem) {
    return FlutterTesterApp._(fileSystem.currentDirectory);
  }

  FlutterTesterApp._(Directory directory) : _directory = directory, super(id: directory.path);

  final Directory _directory;

  @override
  String get name => _directory.basename;
}

/// The device interface for running on the flutter_tester shell.
///
/// Normally this is only used as the runner for `flutter test`, but it can
/// also be used as a regular device when `--show-test-device` is provided
/// to the flutter command.
class FlutterTesterDevice extends Device {
  FlutterTesterDevice(super.id, {required this._context})
    : super(logger: _context.logger, platformType: null, category: null, ephemeral: false);

  final FlutterTesterDeviceContext _context;

  Process? _process;
  final DevicePortForwarder _portForwarder = const NoOpDevicePortForwarder();

  @override
  Future<bool> get isLocalEmulator async => false;

  @override
  Future<String?> get emulatorId async => null;

  @override
  String get name => 'Flutter test device';

  @override
  DevicePortForwarder get portForwarder => _portForwarder;

  @override
  Future<String> get sdkNameAndVersion async =>
      'Flutter ${_context.flutterVersion.frameworkRevisionShort}';

  @override
  bool supportsRuntimeMode(BuildMode buildMode) => buildMode == BuildMode.debug;

  @override
  bool get supportsFlavors => true;

  @override
  Future<TargetPlatform> get targetPlatform async => TargetPlatform.tester;

  @override
  Future<CpuArch> get cpuArch async => CpuArch.unknown;

  @override
  void clearLogs() {}

  final _logReader = DesktopLogReader();

  @override
  DeviceLogReader getLogReader({ApplicationPackage? app, bool includePastLogs = false}) {
    return _logReader;
  }

  @override
  Future<bool> installApp(ApplicationPackage app, {String? userIdentifier}) async => true;

  @override
  Future<bool> isAppInstalled(ApplicationPackage app, {String? userIdentifier}) async => false;

  @override
  Future<bool> isLatestBuildInstalled(ApplicationPackage app) async => false;

  @override
  Future<bool> isSupported() async => true;

  @override
  Future<LaunchResult> startApp(
    ApplicationPackage? package, {
    String? mainPath,
    String? route,
    required DebuggingOptions debuggingOptions,
    Map<String, Object?> platformArgs = const <String, Object>{},
    bool prebuiltApplication = false,
    String? userIdentifier,
  }) async {
    final FlutterTesterDeviceContext(
      :Artifacts artifacts,
      :Config config,
      :FileSystem fs,
      :FlutterProjectFactory projectFactory,
      :Logger logger,
      :TestCompilerNativeAssetsBuilder? nativeAssetsBuilder,
      :Platform platform,
      :ProcessManager processManager,
    ) = _context;
    final BuildInfo buildInfo = debuggingOptions.buildInfo;
    if (!buildInfo.isDebug) {
      logger.printError('This device only supports debug mode.');
      return LaunchResult.failed();
    }

    final Directory assetDirectory = fs.systemTempDirectory.createTempSync('flutter_tester.');
    final String applicationKernelFilePath = getKernelPathForTransformerOptions(
      fs.path.join(assetDirectory.path, 'flutter-tester-app.dill'),
      trackWidgetCreation: buildInfo.trackWidgetCreation,
    );

    // Build assets and perform initial compilation.
    final FlutterProject project = projectFactory.fromDirectory(fs.currentDirectory);
    await BundleBuilder(
      analytics: _context.analytics,
      buildSystem: _context.buildSystem,
      buildTargets: _context.buildTargets,
      featureFlags: _context.featureFlags,
      toolContext: _context.toolContext,
    ).build(
      project: project,
      buildInfo: buildInfo,
      mainPath: mainPath,
      applicationKernelFilePath: applicationKernelFilePath,
      platform: TargetPlatform.tester,
      assetDirPath: assetDirectory.path,
    );

    final command = <String>[
      artifacts.getArtifactPath(Artifact.flutterTester),
      '--run-forever',
      '--non-interactive',
      // A local engine's icudtl.dat may not sit beside flutter_tester (a
      // Bazel build directory maps it); name the artifact.
      if (_artifacts.localEngineInfo != null)
        '--icu-data-file-path=${_artifacts.getArtifactPath(Artifact.icuData)}',
      if (debuggingOptions.enableDartProfiling) '--enable-dart-profiling',
      '--packages=${debuggingOptions.buildInfo.packageConfigPath}',
      '--flutter-assets-dir=${assetDirectory.path}',
      if (debuggingOptions.startPaused) '--start-paused',
      if (debuggingOptions.disableServiceAuthCodes) '--disable-service-auth-codes',
      if (debuggingOptions.disableServiceOriginCheck) '--disable-service-origin-check',
      if (debuggingOptions.hostVmServicePort != null)
        '--vm-service-port=${debuggingOptions.hostVmServicePort}',
      applicationKernelFilePath,
    ];

    ProtocolDiscovery? vmServiceDiscovery;
    try {
      logger.printTrace(command.join(' '));
      _process = await processManager.start(
        command,
        environment: <String, String>{
          'FLUTTER_TEST': 'true',
          if (platform.isWindows && nativeAssetsBuilder != null)
            'PATH':
                '${nativeAssetsBuilder.windowsBuildDirectory(project, config: config)};${platform.environment['PATH']}',
        },
      );
      if (!debuggingOptions.debuggingEnabled) {
        return LaunchResult.succeeded();
      }

      _logReader.listenToProcessOutput(_process!);
      vmServiceDiscovery = ProtocolDiscovery.vmService(
        SingleLaunchLogReader(_logReader.logLines, _process!.exitCode),
        hostPort: debuggingOptions.hostVmServicePort,
        devicePort: debuggingOptions.deviceVmServicePort,
        ipv6: debuggingOptions.ipv6,
        logger: logger,
      );

      final Uri? vmServiceUri = await vmServiceDiscovery.uri;
      if (vmServiceUri != null) {
        return LaunchResult.succeeded(vmServiceUri: vmServiceUri);
      }
      logger.printError(
        'Failed to launch $package: '
        'The log reader failed unexpectedly.',
      );
    } on Exception catch (error) {
      logger.printError('Failed to launch $package: $error');
    } finally {
      await vmServiceDiscovery?.cancel();
    }
    return LaunchResult.failed();
  }

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async {
    _process?.kill();
    _process = null;
    return true;
  }

  @override
  Future<bool> uninstallApp(ApplicationPackage app, {String? userIdentifier}) async => true;

  @override
  bool isSupportedForProject(FlutterProject flutterProject) => true;

  @override
  DevFSWriter createDevFSWriter(ApplicationPackage? app, String? userIdentifier) =>
      LocalDevFSWriter(fileSystem: _context.fs);

  @override
  Future<void> dispose() async {
    await Future.wait(<Future<void>>[_logReader.dispose(), _portForwarder.dispose()]);
  }
}

class FlutterTesterDevices extends PollingDeviceDiscovery {
  FlutterTesterDevices({required FlutterTesterDeviceContext context})
    : _testerDevice = FlutterTesterDevice(kTesterDeviceId, context: context),
      super('Flutter tester');

  static const kTesterDeviceId = 'flutter-tester';

  static bool showFlutterTesterDevice = false;

  final FlutterTesterDevice _testerDevice;

  @override
  bool get canListAnything => true;

  @override
  bool get supportsPlatform => true;

  @override
  Future<List<Device>> pollingGetDevices({
    Duration? timeout,
    bool forWirelessDiscovery = false,
  }) async {
    return showFlutterTesterDevice ? <Device>[_testerDevice] : <Device>[];
  }

  @override
  List<String> get wellKnownIds => const <String>[kTesterDeviceId];
}
