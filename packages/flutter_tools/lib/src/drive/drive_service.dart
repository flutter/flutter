// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/file.dart';
import 'package:meta/meta.dart';
import 'package:package_config/package_config_types.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../application_package.dart';
import '../artifacts.dart';
import '../asset.dart';
import '../base/common.dart';
import '../base/dds.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../context/tool_context.dart';
import '../device.dart';
import '../experimental/extension_device_manager.dart';
import '../features.dart' show FeatureFlags;
import '../hook_runner.dart' show FlutterHookRunner;
import '../project.dart';
import '../resident_runner.dart';
import '../version.dart';
import '../vmservice.dart';
import '../web/web_runner.dart';
import 'web_driver_service.dart';

class FlutterDriverFactory {
  FlutterDriverFactory({
    required this._analytics,
    required this._applicationPackageFactory,
    required this._assetBundleFactory,
    required this._buildSystem,
    required this._buildTargets,
    required this._dartSdkPath,
    required this._devtoolsLauncher,
    required this._featureFlags,
    required this._toolContext,
    this._flutterHookRunner,
    this._webRunnerFactory,
  });

  final Analytics _analytics;
  final ApplicationPackageFactory _applicationPackageFactory;
  final AssetBundleFactory _assetBundleFactory;
  final BuildSystem _buildSystem;
  final BuildTargets _buildTargets;
  final String _dartSdkPath;
  final DevtoolsLauncher _devtoolsLauncher;
  final FeatureFlags _featureFlags;
  final FlutterHookRunner? _flutterHookRunner;
  final ToolContext _toolContext;
  final WebRunnerFactory? _webRunnerFactory;

  /// Create a driver service for running `flutter drive`.
  DriverService createDriverService(bool web) {
    if (web) {
      return WebDriverService(
        analytics: _analytics,
        applicationPackageFactory: _applicationPackageFactory,
        assetBundleFactory: _assetBundleFactory,
        buildSystem: _buildSystem,
        buildTargets: _buildTargets,
        dartSdkPath: _dartSdkPath,
        featureFlags: _featureFlags,
        flutterHookRunner: _flutterHookRunner,
        toolContext: _toolContext,
        webRunnerFactory: _webRunnerFactory,
      );
    }
    return FlutterDriverService(
      applicationPackageFactory: _applicationPackageFactory,
      dartSdkPath: _dartSdkPath,
      devtoolsLauncher: _devtoolsLauncher,
      toolContext: _toolContext,
    );
  }
}

/// Immutable specification consolidating test execution and browser parameters
/// for [DriverService.startTest].
@immutable
class DriveTestSpecification {
  const DriveTestSpecification({
    required this.packageConfig,
    this.arguments = const <String>[],
    this.headless,
    this.chromeBinary,
    this.browserName,
    this.androidEmulator,
    this.driverPort,
    this.webBrowserFlags = const <String>[],
    this.browserDimension,
    this.profileMemory,
  });

  static final _browserDimensionDelimiter = RegExp('[,x@]');

  /// Splits a raw `--browser-dimension` value (`width x height[@dpr]`) into tokens.
  static List<String>? parseBrowserDimension(String? raw) => raw?.split(_browserDimensionDelimiter);

  final List<String> arguments;
  final PackageConfig packageConfig;
  final bool? headless;
  final String? chromeBinary;
  final String? browserName;
  final bool? androidEmulator;
  final int? driverPort;
  final List<String> webBrowserFlags;
  final List<String>? browserDimension;
  final String? profileMemory;
}

/// An interface for the `flutter driver` integration test operations.
abstract class DriverService {
  DriverService({required this.toolContext});

  @protected
  final ToolContext toolContext;

  /// Install and launch the application for the provided [device].
  Future<void> start(
    BuildInfo buildInfo,
    Device device,
    DebuggingOptions debuggingOptions, {
    File? applicationBinary,
    String? route,
    String? userIdentifier,
    String? mainPath,
    Map<String, Object> platformArgs = const <String, Object>{},
  });

  /// If --use-existing-app is provided, configured the correct VM Service URI.
  Future<void> reuseApplication(Uri vmServiceUri, Device device, DebuggingOptions debuggingOptions);

  /// Start the test file with the provided [spec] and current environment,
  /// returning the test process exit code.
  ///
  /// If [DriveTestSpecification.profileMemory] is provided, it will be treated
  /// as a file path to write a devtools memory profile.
  Future<int> startTest(String testFile, DriveTestSpecification spec);

  /// Stop the running application and uninstall it from the device.
  Future<void> stop({String? userIdentifier});

  /// Release the host-side resources, such as the device log reader, while
  /// leaving the application running.
  ///
  /// Called instead of [stop] when the application should keep running.
  Future<void> detach();
}

/// An implementation of the driver service that connects to mobile and desktop
/// applications.
class FlutterDriverService extends DriverService {
  FlutterDriverService({
    required this._applicationPackageFactory,
    required this._dartSdkPath,
    required this._devtoolsLauncher,
    required super.toolContext,
    @visibleForTesting this._logFlushDelay = const Duration(milliseconds: 500),
    @visibleForTesting this._vmServiceConnector = connectToVmService,
  });

  static const _kLaunchAttempts = 3;

  final ApplicationPackageFactory _applicationPackageFactory;
  final String _dartSdkPath;
  final DevtoolsLauncher _devtoolsLauncher;
  final VMServiceConnector _vmServiceConnector;
  final Duration _logFlushDelay;

  Device? _device;
  ApplicationPackage? _applicationPackage;
  DeviceLogReader? _logReader;
  late String _vmServiceUri;
  late FlutterVmService _vmService;

  @override
  Future<void> start(
    BuildInfo buildInfo,
    Device device,
    DebuggingOptions debuggingOptions, {
    File? applicationBinary,
    String? route,
    String? userIdentifier,
    Map<String, Object> platformArgs = const <String, Object>{},
    String? mainPath,
  }) async {
    if (buildInfo.isRelease) {
      throwToolExit(
        'Flutter Driver (non-web) does not support running in release mode.\n'
        '\n'
        'Use --profile mode for testing application performance.\n'
        'Use --debug (default) mode for testing correctness (with assertions).',
      );
    }
    _device = device;
    final ApplicationPackage? package = await _applicationPackageFactory.getPackageForDevice(
      device,
      buildInfo: buildInfo,
      applicationBinary: applicationBinary,
    );
    if (package == null) {
      if (device is ExtensionBackedDevice) {
        throwToolExit('No application found for ${await device.targetPlatformDisplayName}.');
      }
      final TargetPlatform targetPlatform = await device.targetPlatform;
      String? hint;
      if (applicationBinary == null) {
        final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
        hint = await getMissingPackageHintForPlatform(
          targetPlatform,
          fileSystem: fs,
          projectFactory: projectFactory,
        );
      }
      throwToolExit(<String>['No application found for $targetPlatform.', ?hint].join('\n'));
    }
    _applicationPackage = package;
    var attempt = 0;
    LaunchResult? result;
    var prebuiltApplication = applicationBinary != null;
    while (attempt < _kLaunchAttempts) {
      result = await device.startApp(
        package,
        mainPath: mainPath,
        route: route,
        debuggingOptions: debuggingOptions,
        platformArgs: platformArgs,
        userIdentifier: userIdentifier,
        prebuiltApplication: prebuiltApplication,
      );
      if (result.started) {
        break;
      }
      // On attempts past 1, assume the application is built correctly and re-use it.
      attempt += 1;
      prebuiltApplication = true;
      toolContext.logger.printError('Application failed to start on attempt: $attempt');
    }
    if (result == null || !result.started) {
      throwToolExit('Application failed to start. Will not run test. Quitting.', exitCode: 1);
    }
    return reuseApplication(result.vmServiceUri!, device, debuggingOptions);
  }

  @override
  Future<void> reuseApplication(
    Uri vmServiceUri,
    Device device,
    DebuggingOptions debuggingOptions,
  ) async {
    final ToolContext(:Artifacts artifacts, :FlutterVersion flutterVersion, :Logger logger) =
        toolContext;
    Uri uri;
    if (vmServiceUri.scheme == 'ws') {
      final List<String> segments = vmServiceUri.pathSegments.toList();
      segments.remove('ws');
      uri = vmServiceUri.replace(scheme: 'http', path: segments.join('/'));
    } else {
      uri = vmServiceUri;
    }
    _vmServiceUri = uri.toString();
    _device = device;

    final DeviceLogReader logReader = await device.getLogReader(app: _applicationPackage);
    _logReader = logReader;
    logReader.logLines.listen(logger.printStatus);

    try {
      if (debuggingOptions.enableDds) {
        try {
          await device.dds.startDartDevelopmentServiceFromDebuggingOptions(
            uri,
            artifacts: artifacts,
            appName:
                'Kind: Flutter - Device: ${device.displayName} - '
                'Package: ${_applicationPackage?.name}',
            debuggingOptions: debuggingOptions,
          );
          _vmServiceUri = device.dds.uri.toString();
        } on DartDevelopmentServiceException {
          // If there's another flutter_tools instance still connected to the target
          // application, DDS will already be running remotely and this call will fail.
          // This can be ignored to continue to use the existing remote DDS instance.
        }
      }
      _vmService = await _vmServiceConnector(
        uri,
        device: _device,
        flutterVersion: flutterVersion,
        logger: logger,
      );
      await logReader.provideVmService(_vmService);
    } catch (error) {
      // Allow time for buffered/async log messages (e.g. engine crash logs) to arrive and flush.
      await Future<void>.delayed(_logFlushDelay);
      rethrow;
    }
  }

  @override
  Future<int> startTest(String testFile, DriveTestSpecification spec) async {
    final ToolContext(:Platform platform, :ProcessUtils processUtils) = toolContext;
    final String? profileMemory = spec.profileMemory;
    if (profileMemory != null) {
      unawaited(
        _devtoolsLauncher.launch(
          Uri.parse(_vmServiceUri),
          additionalArguments: <String>['--record-memory-profile=$profileMemory'],
        ),
      );
      // When profiling memory the original launch future will never complete.
      await _devtoolsLauncher.processStart;
    }
    try {
      final int result = await processUtils.stream(
        <String>[_dartSdkPath, ...spec.arguments, testFile],
        environment: <String, String>{...platform.environment, 'VM_SERVICE_URL': _vmServiceUri},
      );
      return result;
    } finally {
      if (profileMemory != null) {
        await _devtoolsLauncher.close();
      }
    }
  }

  @override
  Future<void> stop({String? userIdentifier}) async {
    final Logger logger = toolContext.logger;
    // If the application package is available, stop and uninstall.
    final ApplicationPackage? package = _applicationPackage;
    if (package != null) {
      if (!await _device!.stopApp(package, userIdentifier: userIdentifier)) {
        logger.printError('Failed to stop app');
      }
      if (!await _device!.uninstallApp(package, userIdentifier: userIdentifier)) {
        logger.printError('Failed to uninstall app');
      }
    } else if (_device!.supportsFlutterExit) {
      // Otherwise use the VM Service URI to stop the app as a best effort approach.
      final vm_service.VM vm = await _vmService.service.getVM();
      final vm_service.IsolateRef isolateRef = vm.isolates!.firstWhere((
        vm_service.IsolateRef element,
      ) {
        return !element.isSystemIsolate!;
      });
      unawaited(_vmService.flutterExit(isolateId: isolateRef.id!));
    } else {
      logger.printTrace('No application package for $_device, leaving app running');
    }
    await _device!.dispose();
  }

  @override
  Future<void> detach() async {
    await _logReader?.dispose();
    _logReader = null;
  }
}
