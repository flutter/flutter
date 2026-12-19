// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:stream_channel/stream_channel.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../application_package.dart';
import '../artifacts.dart';
import '../base/dds.dart';
import '../base/logger.dart';
import '../device.dart';
import '../experimental/extension_device_manager.dart';
import '../version.dart';
import '../vmservice.dart';
import 'test_device.dart';

const kIntegrationTestExtension = 'Flutter.IntegrationTest';
const kIntegrationTestData = 'data';
const kIntegrationTestMethod = 'ext.flutter.integrationTest';

/// Dependencies required by [IntegrationTestTestDevice].
abstract interface class IntegrationTestTestDeviceContext
    implements
        ApplicationPackageFactoryProvider,
        ArtifactsProvider,
        FlutterVersionProvider,
        LoggerProvider {}

class IntegrationTestTestDevice extends TestDevice {
  IntegrationTestTestDevice({
    required this.compileExpression,
    required this._context,
    required this.debuggingOptions,
    required this.device,
    required this.id,
    required this.userIdentifier,
    this.ddsShutdownTimeout = const Duration(seconds: 5),
    this._vmServiceConnector = connectToVmService,
  });

  final IntegrationTestTestDeviceContext _context;
  final int id;
  final Device device;
  final DebuggingOptions debuggingOptions;
  final String? userIdentifier;
  final CompileExpression? compileExpression;
  final Duration ddsShutdownTimeout;
  final VMServiceConnector _vmServiceConnector;
  late final _ddsLauncher = DartDevelopmentService(logger: _context.logger);

  ApplicationPackage? _applicationPackage;
  final _finished = Completer<void>();
  final _gotProcessVmServiceUri = Completer<Uri>();

  /// Starts the device.
  ///
  /// [entrypointPath] must be a path to an un-compiled source file.
  @override
  Future<StreamChannel<String>> start(String entrypointPath) async {
    _applicationPackage = await _context.applicationPackageFactory.getPackageForDevice(
      device,
      buildInfo: debuggingOptions.buildInfo,
    );
    final ApplicationPackage? package = _applicationPackage;
    if (package == null) {
      final Object targetPlatform = device is ExtensionBackedDevice
          ? await device.targetPlatformDisplayName
          : await device.targetPlatform;
      throw TestDeviceException('No application found for $targetPlatform.', StackTrace.current);
    }

    final LaunchResult launchResult = await device.startApp(
      package,
      mainPath: entrypointPath,
      platformArgs: <String, dynamic>{},
      debuggingOptions: debuggingOptions,
      userIdentifier: userIdentifier,
    );
    if (!launchResult.started) {
      throw TestDeviceException('Unable to start the app on the device.', StackTrace.current);
    }
    Uri? vmServiceUri = launchResult.vmServiceUri;
    if (vmServiceUri == null) {
      throw TestDeviceException(
        'The VM Service is not available on the test device.',
        StackTrace.current,
      );
    }

    // No need to set up the log reader because the logs are captured and
    // streamed to the package:test_core runner.

    final Logger logger = _context.logger;
    if (debuggingOptions.enableDds) {
      logger.printTrace('test $id: Starting Dart Development Service');
      await _ddsLauncher.startDartDevelopmentServiceFromDebuggingOptions(
        vmServiceUri,
        artifacts: _context.artifacts,
        appName:
            'Kind: Flutter - Device: ${device.displayName} - '
            'Package: ${package.name}',
        debuggingOptions: debuggingOptions,
      );
      logger.printTrace(
        'test $id: Dart Development Service started at ${_ddsLauncher.uri}, forwarding to VM service at $vmServiceUri.',
      );
      vmServiceUri = _ddsLauncher.uri;
    }

    logger.printTrace('test $id: Connecting to vm service');
    final FlutterVmService vmService =
        await _vmServiceConnector(
          vmServiceUri!,
          compileExpression: compileExpression,
          flutterVersion: _context.flutterVersion,
          logger: logger,
        ).timeout(
          const Duration(seconds: 5),
          onTimeout: () => throw TimeoutException('Connecting to the VM Service timed out.'),
        );
    if (debuggingOptions.startPaused) {
      await vmService.waitForUIIsolatePaused();
    }

    _gotProcessVmServiceUri.complete(vmServiceUri);

    logger.printTrace(
      'test $id: Finding the correct isolate with the integration test service extension',
    );
    final vm_service.IsolateRef isolateRef = await vmService.findExtensionIsolate(
      kIntegrationTestMethod,
    );

    await vmService.service.streamListen(vm_service.EventStreams.kExtension);
    final Stream<String> remoteMessages = vmService.service.onExtensionEvent
        .where((vm_service.Event e) => e.extensionKind == kIntegrationTestExtension)
        .map((vm_service.Event e) => e.extensionData!.data[kIntegrationTestData] as String);

    final controller = StreamChannelController<String>();

    controller.local.stream.listen((String event) {
      vmService.service.callServiceExtension(
        kIntegrationTestMethod,
        isolateId: isolateRef.id,
        args: <String, String>{kIntegrationTestData: event},
      );
    });

    remoteMessages.listen(
      (String s) => controller.local.sink.add(s),
      onError: (Object error, StackTrace stack) => controller.local.sink.addError(error, stack),
    );
    unawaited(vmService.service.onDone.whenComplete(() => controller.local.sink.close()));

    return controller.foreign;
  }

  @override
  Future<Uri> get vmServiceUri => _gotProcessVmServiceUri.future;

  @override
  Future<void> kill() async {
    final Logger logger = _context.logger;
    final ApplicationPackage? applicationPackage = _applicationPackage;
    if (applicationPackage != null) {
      if (!await device.stopApp(applicationPackage, userIdentifier: userIdentifier)) {
        logger.printTrace('Could not stop the Integration Test app.');
      }
      if (debuggingOptions.uninstallApp) {
        if (!await device.uninstallApp(applicationPackage, userIdentifier: userIdentifier)) {
          logger.printTrace('Could not uninstall the Integration Test app.');
        }
      }
    }

    await device.dispose();
    try {
      await _ddsLauncher.shutdown().timeout(ddsShutdownTimeout);
    } on TimeoutException {
      logger.printTrace('Warning: Dart Development Service shutdown timed out.');
    } on Object catch (error) {
      logger.printTrace('Warning: Failed to shut down Dart Development Service: $error');
    }
    _finished.complete();
  }

  @override
  Future<void> get finished => _finished.future;
}
