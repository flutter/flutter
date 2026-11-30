// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_device_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart' hide BuildMode, Category;
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;
import 'package:stream_channel/isolate_channel.dart';

import '../../src/common.dart';
import '../../src/fakes.dart';

const _primaryDeviceId = 'custom_device_1';
const _secondaryDeviceId = 'custom_device_2';
const _startEventType = 'start';
const _stopEventType = 'stop';
const _eventTypeKey = 'type';

final class _StreamingTestDeviceService extends DeviceService {
  _StreamingTestDeviceService({
    required this.eventSendPort,
    this.disconnectPrimaryAfterPolls,
    this.exitAfterEmitting = false,
    this.failGetDevicesOnPoll,
    this.linesByDevice = const <String, List<String>>{},
    this.throwOnStart = false,
  });

  final SendPort eventSendPort;
  final int? disconnectPrimaryAfterPolls;
  final bool exitAfterEmitting;
  final int? failGetDevicesOnPoll;
  final Map<String, List<String>> linesByDevice;
  final bool throwOnStart;
  int _getDevicesCallCount = 0;

  @override
  Future<List<TargetDevice>> getDevices() async {
    _getDevicesCallCount++;
    if (_getDevicesCallCount == failGetDevicesOnPoll) {
      throw StateError('Simulated transient getDevices failure');
    }
    final int? maxPolls = disconnectPrimaryAfterPolls;
    return <TargetDevice>[
      if (maxPolls == null || _getDevicesCallCount <= maxPolls)
        const TargetDevice(
          buildTarget: 'custom-linux-build',
          category: Category.desktop,
          id: _primaryDeviceId,
          name: 'Primary Extension Device',
        ),
      const TargetDevice(
        buildTarget: 'custom-linux-build',
        category: Category.desktop,
        id: _secondaryDeviceId,
        name: 'Secondary Extension Device',
      ),
    ];
  }

  @override
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  }) async => true;

  @override
  Future<bool> launchApp({
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
  }) async => false;

  @override
  Future<Uri?> getVmServiceUri({required String deviceId}) async => null;

  @override
  Future<bool> stopApp({required String deviceId}) async => false;

  @override
  Future<void> startLogStream({required String deviceId}) async {
    if (throwOnStart) {
      throw StateError('Simulated startLogStream failure');
    }
    eventSendPort.send(<String, Object?>{
      _eventTypeKey: _startEventType,
      DeviceService.deviceIdParam: deviceId,
    });
    for (final MapEntry(key: String sourceDeviceId, value: List<String> lines)
        in linesByDevice.entries) {
      for (final line in lines) {
        emitLogLine(deviceId: sourceDeviceId, line: line);
      }
    }
    if (exitAfterEmitting) {
      Timer.run(Isolate.exit);
    }
  }

  @override
  Future<void> stopLogStream({required String deviceId}) async {
    eventSendPort.send(<String, Object?>{
      _eventTypeKey: _stopEventType,
      DeviceService.deviceIdParam: deviceId,
    });
  }
}

final class _TestDeviceService extends DeviceService {
  _TestDeviceService({
    this.onInstallApp,
    this.onIsAppInstalled,
    this.onResolveApplication,
    this.onUninstallApp,
  });

  final Future<void> Function(String deviceId, Uri bundleUri, bool prebuiltApplication)?
  onInstallApp;
  final Future<bool> Function(String deviceId, String appId)? onIsAppInstalled;
  final Future<ExtensionApplicationPackage?> Function(
    ExtensionApplicationResolutionContext context,
  )?
  onResolveApplication;
  final Future<void> Function(String deviceId, String appId)? onUninstallApp;

  @override
  Future<List<TargetDevice>> getDevices() async => const <TargetDevice>[];

  @override
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  }) async => true;

  @override
  Future<ExtensionApplicationPackage?> resolveApplication(
    ExtensionApplicationResolutionContext context,
  ) async {
    if (onResolveApplication case final callback?) {
      return callback(context);
    }
    return super.resolveApplication(context);
  }

  @override
  Future<bool> launchApp({
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
  }) async => false;

  @override
  Future<Uri?> getVmServiceUri({required String deviceId}) async => null;

  @override
  Future<bool> stopApp({required String deviceId}) async => false;

  @override
  Future<void> installApp({
    required Uri bundleUri,
    required String deviceId,
    bool prebuiltApplication = false,
  }) async {
    if (onInstallApp case final callback?) {
      return callback(deviceId, bundleUri, prebuiltApplication);
    }
    return super.installApp(
      bundleUri: bundleUri,
      deviceId: deviceId,
      prebuiltApplication: prebuiltApplication,
    );
  }

  @override
  Future<void> uninstallApp({required String appId, required String deviceId}) async {
    if (onUninstallApp case final callback?) {
      return callback(deviceId, appId);
    }
    return super.uninstallApp(appId: appId, deviceId: deviceId);
  }

  @override
  Future<bool> isAppInstalled({required String appId, required String deviceId}) async {
    if (onIsAppInstalled case final callback?) {
      return callback(deviceId, appId);
    }
    return super.isAppInstalled(appId: appId, deviceId: deviceId);
  }
}

final class _FakeExtensionBuildManager extends ExtensionBuildManager {
  _FakeExtensionBuildManager({
    required super.extensionManager,
    required super.featureFlags,
    required super.logger,
    List<ExtensionBuildTarget>? targets,
  }) : _targets =
           targets ??
           <ExtensionBuildTarget>[
             ExtensionBuildTarget(
               description: 'Custom Linux Build',
               name: 'custom-linux-build',
               outputDir: '{OUTPUT_DIR}/linux',
               targetPlatform: 'linux-x64',
             ),
           ];

  final List<ExtensionBuildTarget> _targets;

  @override
  Future<List<ExtensionBuildTarget>> getBuildTargets() async => _targets;

  @override
  Future<ExtensionBuildResult> build({
    required BuildMode buildMode,
    required Uri flutterRoot,
    required String mainPath,
    required Uri outputDir,
    required Uri projectRoot,
    required Map<String, String> resolvedArtifacts,
    required String targetName,
  }) async => const ExtensionBuildResult(success: true);
}

ExtensionBuildManager _createBuildManager({
  required Logger logger,
  ExtensionManager? extensionManager,
  List<ExtensionBuildTarget>? targets,
}) {
  final ExtensionManager manager =
      extensionManager ??
      ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
      );
  if (extensionManager == null) {
    addTearDown(manager.dispose);
  }
  return _FakeExtensionBuildManager(
    extensionManager: manager,
    featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
    logger: logger,
    targets: targets,
  );
}

Matcher _isInvalidParamsRpcException() => isA<json_rpc.RpcException>().having(
  (json_rpc.RpcException e) => e.code,
  'code',
  error_code.INVALID_PARAMS,
);

void main() {
  group('DeviceService & ExtensionDeviceLogReader', () {
    late BufferLogger logger;

    setUp(() {
      logger = BufferLogger.test();
    });

    test('streams log lines end-to-end from extension isolate to ExtensionBackedDevice.getLogReader().logLines', () async {
      final eventPort = ReceivePort();
      addTearDown(eventPort.close);
      final Stream<Map<String, Object?>> events = eventPort
          .cast<Map<String, Object?>>()
          .asBroadcastStream();
      final SendPort eventSendPort = eventPort.sendPort;

      void entryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _StreamingTestDeviceService(
              eventSendPort: eventSendPort,
              linesByDevice: const <String, List<String>>{
                _primaryDeviceId: <String>['Booting application...', 'Flutter run key commands.'],
              },
            ),
          ]),
        );
      }

      final ExtensionConnection conn = await ExtensionConnection.spawn(entryPoint, logger: logger);
      addTearDown(conn.dispose);

      final client = ExtensionDeviceClient(conn, logger: logger);
      final List<TargetDevice> targetDevices = await client.getDevices();
      expect(targetDevices, hasLength(2));

      final device = ExtensionBackedDevice(
        buildManager: _createBuildManager(logger: logger),
        connection: conn,
        deviceService: client,
        fileSystem: MemoryFileSystem.test(),
        logger: logger,
        targetDevice: targetDevices.first,
      );

      final Future<Map<String, Object?>> startEventFuture = events.firstWhere(
        (Map<String, Object?> event) => event[_eventTypeKey] == _startEventType,
      );
      final DeviceLogReader reader = await device.getLogReader();
      expect(await device.getLogReader(), same(reader));

      final Future<List<String>> receivedLinesFuture = reader.logLines.take(2).toList();

      final List<String> receivedLines = await receivedLinesFuture;
      expect(
        receivedLines,
        equals(<String>['Booting application...', 'Flutter run key commands.']),
      );

      final Map<String, Object?> startEvent = await startEventFuture;
      expect(startEvent[DeviceService.deviceIdParam], equals(_primaryDeviceId));

      final Future<Map<String, Object?>> stopEventFuture = events.firstWhere(
        (Map<String, Object?> event) => event[_eventTypeKey] == _stopEventType,
      );
      await device.dispose();

      final Map<String, Object?> stopEvent = await stopEventFuture;
      expect(stopEvent[DeviceService.deviceIdParam], equals(_primaryDeviceId));
      expect(await device.getLogReader(), isA<NoOpDeviceLogReader>());
    });

    test(
      'filters device.logEntry notifications by deviceId so logs from other devices are ignored',
      () async {
        final eventPort = ReceivePort();
        addTearDown(eventPort.close);
        final SendPort eventSendPort = eventPort.sendPort;

        void entryPoint(SendPort sendPort) {
          unawaited(
            ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
              _StreamingTestDeviceService(
                eventSendPort: eventSendPort,
                linesByDevice: const <String, List<String>>{
                  _secondaryDeviceId: <String>['other-device-line-1', 'other-device-line-2'],
                  _primaryDeviceId: <String>['primary-line-1', 'primary-line-2'],
                },
              ),
            ]),
          );
        }

        final ExtensionConnection conn = await ExtensionConnection.spawn(
          entryPoint,
          logger: logger,
        );
        addTearDown(conn.dispose);

        final client = ExtensionDeviceClient(conn, logger: logger);
        final List<TargetDevice> targetDevices = await client.getDevices();
        final device = ExtensionBackedDevice(
          buildManager: _createBuildManager(logger: logger),
          connection: conn,
          deviceService: client,
          fileSystem: MemoryFileSystem.test(),
          logger: logger,
          targetDevice: targetDevices.firstWhere((TargetDevice d) => d.id == _primaryDeviceId),
        );
        addTearDown(device.dispose);

        final DeviceLogReader reader = await device.getLogReader();
        final List<String> lines = await reader.logLines.take(2).toList();
        expect(lines, equals(<String>['primary-line-1', 'primary-line-2']));
      },
    );

    test(
      'calling dispose() on ExtensionDeviceLogReader triggers stopLogStream on the extension',
      () async {
        final eventPort = ReceivePort();
        addTearDown(eventPort.close);
        final Stream<Map<String, Object?>> events = eventPort
            .cast<Map<String, Object?>>()
            .asBroadcastStream();
        final SendPort eventSendPort = eventPort.sendPort;

        void entryPoint(SendPort sendPort) {
          unawaited(
            ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
              _StreamingTestDeviceService(eventSendPort: eventSendPort),
            ]),
          );
        }

        final ExtensionConnection conn = await ExtensionConnection.spawn(
          entryPoint,
          logger: logger,
        );
        addTearDown(conn.dispose);

        final client = ExtensionDeviceClient(conn, logger: logger);
        final Future<Map<String, Object?>> startEventFuture = events.firstWhere(
          (Map<String, Object?> event) => event[_eventTypeKey] == _startEventType,
        );
        final ExtensionDeviceLogReader reader = await ExtensionDeviceLogReader.create(
          connection: conn,
          deviceId: _primaryDeviceId,
          deviceService: client,
          logger: logger,
          name: 'Primary Extension Device',
        );

        final Map<String, Object?> startEvent = await startEventFuture;
        expect(startEvent[DeviceService.deviceIdParam], equals(_primaryDeviceId));

        final Future<Map<String, Object?>> stopEventFuture = events.firstWhere(
          (Map<String, Object?> event) => event[_eventTypeKey] == _stopEventType,
        );
        await reader.dispose();

        final Map<String, Object?> stopEvent = await stopEventFuture;
        expect(stopEvent[DeviceService.deviceIdParam], equals(_primaryDeviceId));
      },
    );

    test(
      'ExtensionDeviceLogReader logs warning and closes stream when startLogStream fails',
      () async {
        final eventPort = ReceivePort();
        addTearDown(eventPort.close);
        final SendPort eventSendPort = eventPort.sendPort;

        void entryPoint(SendPort sendPort) {
          unawaited(
            ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
              _StreamingTestDeviceService(eventSendPort: eventSendPort, throwOnStart: true),
            ]),
          );
        }

        final ExtensionConnection conn = await ExtensionConnection.spawn(
          entryPoint,
          logger: logger,
        );
        addTearDown(conn.dispose);

        final client = ExtensionDeviceClient(conn, logger: logger);
        final ExtensionDeviceLogReader reader = await ExtensionDeviceLogReader.create(
          connection: conn,
          deviceId: _primaryDeviceId,
          deviceService: client,
          logger: logger,
          name: 'Primary Extension Device',
        );
        addTearDown(reader.dispose);

        expect(
          logger.warningText,
          contains('Failed to start log stream for extension device "$_primaryDeviceId"'),
        );
        await expectLater(reader.logLines, emitsDone);
      },
    );

    test('ExtensionDeviceLogReader closes logLines when extension isolate exits', () async {
      final eventPort = ReceivePort();
      addTearDown(eventPort.close);
      final SendPort eventSendPort = eventPort.sendPort;

      void entryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _StreamingTestDeviceService(
              eventSendPort: eventSendPort,
              exitAfterEmitting: true,
              linesByDevice: const <String, List<String>>{
                _primaryDeviceId: <String>['line before exit'],
              },
            ),
          ]),
        );
      }

      final ExtensionConnection conn = await ExtensionConnection.spawn(entryPoint, logger: logger);
      addTearDown(conn.dispose);

      final client = ExtensionDeviceClient(conn, logger: logger);
      final ExtensionDeviceLogReader reader = await ExtensionDeviceLogReader.create(
        connection: conn,
        deviceId: _primaryDeviceId,
        deviceService: client,
        logger: logger,
        name: 'Primary Extension Device',
      );
      addTearDown(reader.dispose);

      await expectLater(reader.logLines, emitsInOrder(<Object>['line before exit', emitsDone]));
    });

    test('startLogStream and stopLogStream throw INVALID_PARAMS on missing, empty, or invalid parameters', () async {
      final eventPort = ReceivePort();
      addTearDown(eventPort.close);
      final SendPort eventSendPort = eventPort.sendPort;

      void entryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _StreamingTestDeviceService(eventSendPort: eventSendPort),
          ]),
        );
      }

      final ExtensionConnection conn = await ExtensionConnection.spawn(entryPoint, logger: logger);
      addTearDown(conn.dispose);

      for (final method in <String>[
        DeviceService.startLogStreamMethod,
        DeviceService.stopLogStreamMethod,
      ]) {
        await expectLater(
          conn.sendRequest(method, params: const <String, Object?>{}),
          throwsA(
            isA<json_rpc.RpcException>().having(
              (json_rpc.RpcException e) => e.code,
              'code',
              error_code.INVALID_PARAMS,
            ),
          ),
        );

        await expectLater(
          conn.sendRequest(
            method,
            params: const <String, Object?>{DeviceService.deviceIdParam: ''},
          ),
          throwsA(
            isA<json_rpc.RpcException>().having(
              (json_rpc.RpcException e) => e.code,
              'code',
              error_code.INVALID_PARAMS,
            ),
          ),
        );

        await expectLater(
          conn.sendRequest(
            method,
            params: const <String, Object?>{DeviceService.deviceIdParam: 42},
          ),
          throwsA(
            isA<json_rpc.RpcException>().having(
              (json_rpc.RpcException e) => e.code,
              'code',
              error_code.INVALID_PARAMS,
            ),
          ),
        );
      }
    });

    test('multiple concurrent subscribers to logLines across getLogReader calls all receive full log output and startLogStream is called once', () async {
      final eventPort = ReceivePort();
      addTearDown(eventPort.close);
      final Stream<Map<String, Object?>> events = eventPort
          .cast<Map<String, Object?>>()
          .asBroadcastStream();
      final SendPort eventSendPort = eventPort.sendPort;

      final startEvents = <Map<String, Object?>>[];
      final StreamSubscription<Map<String, Object?>> startSub = events
          .where((Map<String, Object?> event) => event[_eventTypeKey] == _startEventType)
          .listen(startEvents.add);
      addTearDown(startSub.cancel);

      void entryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _StreamingTestDeviceService(
              eventSendPort: eventSendPort,
              linesByDevice: const <String, List<String>>{
                _primaryDeviceId: <String>['Booting application...', 'Flutter run key commands.'],
              },
            ),
          ]),
        );
      }

      final ExtensionConnection conn = await ExtensionConnection.spawn(entryPoint, logger: logger);
      addTearDown(conn.dispose);

      final client = ExtensionDeviceClient(conn, logger: logger);
      final List<TargetDevice> targetDevices = await client.getDevices();
      final device = ExtensionBackedDevice(
        buildManager: _createBuildManager(logger: logger),
        connection: conn,
        deviceService: client,
        fileSystem: MemoryFileSystem.test(),
        logger: logger,
        targetDevice: targetDevices.first,
      );
      addTearDown(device.dispose);

      final DeviceLogReader firstReader = await device.getLogReader();
      final DeviceLogReader secondReader = await device.getLogReader();
      expect(secondReader, same(firstReader));

      final Future<List<String>> firstSubscriberLines = firstReader.logLines.take(2).toList();
      final Future<List<String>> secondSubscriberLines = secondReader.logLines.take(2).toList();

      expect(
        await firstSubscriberLines,
        equals(<String>['Booting application...', 'Flutter run key commands.']),
      );
      expect(
        await secondSubscriberLines,
        equals(<String>['Booting application...', 'Flutter run key commands.']),
      );
      expect(startEvents, hasLength(1));
      expect(startEvents.single[DeviceService.deviceIdParam], equals(_primaryDeviceId));
    });

    test('ExtensionDevices.pollingGetDevices reuses cached ExtensionBackedDevice across polls and disposes removed devices', () async {
      final eventPort = ReceivePort();
      addTearDown(eventPort.close);
      final Stream<Map<String, Object?>> events = eventPort
          .cast<Map<String, Object?>>()
          .asBroadcastStream();
      final SendPort eventSendPort = eventPort.sendPort;

      void entryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _StreamingTestDeviceService(
              eventSendPort: eventSendPort,
              disconnectPrimaryAfterPolls: 3,
              failGetDevicesOnPoll: 2,
            ),
          ]),
        );
      }

      final manager = ExtensionManager(
        entryPoints: <ExtensionEntryPoint>[entryPoint],
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
      );
      addTearDown(manager.dispose);

      final discovery = ExtensionDevices(
        extensionBuildManager: _createBuildManager(extensionManager: manager, logger: logger),
        extensionManager: manager,
        fileSystem: MemoryFileSystem.test(),
        logger: logger,
      );
      addTearDown(discovery.dispose);

      final List<Device> firstPoll = await discovery.pollingGetDevices();
      expect(firstPoll, hasLength(2));
      final Device primaryFirst = firstPoll.firstWhere(
        (Device device) => device.id == _primaryDeviceId,
      );

      final Future<Map<String, Object?>> startEventFuture = events.firstWhere(
        (Map<String, Object?> event) => event[_eventTypeKey] == _startEventType,
      );
      final DeviceLogReader readerFirst = await primaryFirst.getLogReader();
      expect((await startEventFuture)[DeviceService.deviceIdParam], equals(_primaryDeviceId));

      final List<Device> transientFailurePoll = await discovery.pollingGetDevices();
      expect(transientFailurePoll, isEmpty);
      expect(await primaryFirst.getLogReader(), same(readerFirst));

      final List<Device> thirdPoll = await discovery.pollingGetDevices();
      expect(thirdPoll, hasLength(2));
      final Device primaryThird = thirdPoll.firstWhere(
        (Device device) => device.id == _primaryDeviceId,
      );
      expect(primaryThird, same(primaryFirst));
      expect(await primaryThird.getLogReader(), same(readerFirst));

      final Future<Map<String, Object?>> stopEventFuture = events.firstWhere(
        (Map<String, Object?> event) => event[_eventTypeKey] == _stopEventType,
      );
      final List<Device> fourthPoll = await discovery.pollingGetDevices();
      expect(fourthPoll.map((Device device) => device.id), equals(<String>[_secondaryDeviceId]));

      final Map<String, Object?> stopEvent = await stopEventFuture;
      expect(stopEvent[DeviceService.deviceIdParam], equals(_primaryDeviceId));
      expect(await primaryFirst.getLogReader(), isA<NoOpDeviceLogReader>());
    });

    test('ExtensionBackedDevice.startApp fails when no extension provides buildTarget', () async {
      final eventPort = ReceivePort();
      addTearDown(eventPort.close);
      final SendPort eventSendPort = eventPort.sendPort;

      void entryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _StreamingTestDeviceService(eventSendPort: eventSendPort),
          ]),
        );
      }

      final ExtensionConnection conn = await ExtensionConnection.spawn(entryPoint, logger: logger);
      addTearDown(conn.dispose);

      final client = ExtensionDeviceClient(conn, logger: logger);
      final device = ExtensionBackedDevice(
        buildManager: _createBuildManager(logger: logger, targets: const <ExtensionBuildTarget>[]),
        connection: conn,
        deviceService: client,
        fileSystem: MemoryFileSystem.test(),
        logger: logger,
        targetDevice: const TargetDevice(
          buildTarget: 'custom-linux-build',
          category: Category.desktop,
          id: 'test_device',
          name: 'Test Device',
        ),
      );
      addTearDown(device.dispose);

      final LaunchResult result = await device.startApp(
        null,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      );
      expect(result.started, isFalse);
      expect(
        logger.errorText,
        contains('No tool extension provides build target "custom-linux-build" for Test Device.'),
      );
    });

    test('ExtensionDeviceClient.launchApp and stopApp log error and return false on ToolExtensionException', () async {
      void domainErrorEntryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _DomainErrorDeviceService(),
          ], extensionName: 'custom_device_ext'),
        );
      }

      final ExtensionConnection conn = await ExtensionConnection.spawn(
        domainErrorEntryPoint,
        logger: logger,
      );
      addTearDown(conn.dispose);

      final client = ExtensionDeviceClient(conn, logger: logger);
      final bool launched = await client.launchApp(
        debuggingOptions: const ExtensionDebuggingOptions(
          buildMode: .debug,
          debuggingEnabled: true,
        ),
        deviceId: _primaryDeviceId,
        executableUri: Uri.file('/project/build/app'),
      );
      expect(launched, isFalse);
      expect(
        logger.errorText,
        contains('Extension "custom_device_ext": Launch failed: device disconnected.'),
      );

      logger.clear();
      final bool stopped = await client.stopApp(deviceId: _primaryDeviceId);
      expect(stopped, isFalse);
      expect(
        logger.errorText,
        contains('Extension "custom_device_ext": Stop failed: app not running.'),
      );
    });

    test('ExtensionDevices.pollingGetDevices reports ToolExtensionException via getDiagnostics without warning on every poll', () async {
      void domainErrorEntryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _DomainErrorDeviceService(),
          ], extensionName: 'custom_device_ext'),
        );
      }

      final manager = ExtensionManager(
        entryPoints: <ExtensionEntryPoint>[domainErrorEntryPoint],
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
      );
      addTearDown(manager.dispose);

      final discovery = ExtensionDevices(
        extensionBuildManager: _createBuildManager(extensionManager: manager, logger: logger),
        extensionManager: manager,
        fileSystem: MemoryFileSystem.test(),
        logger: logger,
      );
      addTearDown(discovery.dispose);

      expect(await discovery.pollingGetDevices(), isEmpty);
      expect(logger.warningText, isEmpty);
      expect(await discovery.getDiagnostics(), const <String>[
        'Extension "custom_device_ext": Device discovery failed: daemon not running.',
      ]);
    });
  });

  group('DeviceService RPC resolveApplication and install', () {
    late BufferLogger logger;

    setUp(() {
      logger = BufferLogger.test();
    });

    test(
      'handles resolveApplication, installApp, uninstallApp, and isAppInstalled over RPC',
      () async {
        final events = <Map<String, Object?>>[];
        final eventsPort = ReceivePort();
        addTearDown(eventsPort.close);
        eventsPort.listen((Object? message) {
          if (message case final Map<String, Object?> map) {
            events.add(map);
          }
        });
        final SendPort eventsSendPort = eventsPort.sendPort;

        void entryPoint(SendPort sendPort) {
          final installedApps = <String>{};
          unawaited(
            ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
              _TestDeviceService(
                onResolveApplication: (ExtensionApplicationResolutionContext context) async {
                  eventsSendPort.send(<String, Object?>{
                    'method': 'resolveApplication',
                    'deviceId': context.deviceId,
                    'buildMode': context.buildMode.cliName,
                    'flavor': context.flavor,
                  });
                  return ExtensionApplicationPackage(
                    appId: 'com.example.${context.project.appName}',
                    bundleUri:
                        context.applicationBinaryUri ??
                        context.project.buildDirectory.resolve(
                          'custom_os/${context.buildMode.cliName}/app.pkg',
                        ),
                  );
                },
                onInstallApp: (String deviceId, Uri bundleUri, bool prebuiltApplication) async {
                  eventsSendPort.send(<String, Object?>{
                    'method': 'installApp',
                    'bundleUri': bundleUri.toString(),
                    'prebuiltApplication': prebuiltApplication,
                  });
                  installedApps.add('com.example.project_app');
                },
                onIsAppInstalled: (String deviceId, String appId) async =>
                    installedApps.contains(appId),
                onUninstallApp: (String deviceId, String appId) async {
                  eventsSendPort.send(<String, Object?>{'method': 'uninstallApp', 'appId': appId});
                  installedApps.remove(appId);
                },
              ),
            ]),
          );
        }

        final ExtensionConnection conn = await ExtensionConnection.spawn(
          entryPoint,
          logger: logger,
        );
        addTearDown(conn.dispose);
        final client = ExtensionDeviceClient(conn, logger: logger);

        const deviceId = 'device-1';
        final project = ExtensionFlutterProject(
          appName: 'project_app',
          buildDirectory: Uri.directory('/tmp/project/build/'),
          directory: Uri.directory('/tmp/project/'),
        );

        final ExtensionApplicationPackage? resolved = await client.resolveApplication(
          ExtensionApplicationResolutionContext(
            buildMode: BuildMode.release,
            deviceId: deviceId,
            flavor: 'staging',
            project: project,
          ),
        );
        expect(
          resolved,
          ExtensionApplicationPackage(
            appId: 'com.example.project_app',
            bundleUri: Uri.parse('file:///tmp/project/build/custom_os/release/app.pkg'),
          ),
        );

        expect(await client.isAppInstalled(appId: resolved!.appId, deviceId: deviceId), isFalse);
        await client.installApp(
          bundleUri: resolved.bundleUri!,
          deviceId: deviceId,
          prebuiltApplication: true,
        );
        expect(await client.isAppInstalled(appId: resolved.appId, deviceId: deviceId), isTrue);
        await client.uninstallApp(appId: resolved.appId, deviceId: deviceId);
        expect(await client.isAppInstalled(appId: resolved.appId, deviceId: deviceId), isFalse);
        await pumpEventQueue();

        expect(
          events,
          containsAll(<Object>[
            <String, Object?>{
              'method': 'resolveApplication',
              'deviceId': deviceId,
              'buildMode': 'release',
              'flavor': 'staging',
            },
            <String, Object?>{
              'method': 'installApp',
              'bundleUri': 'file:///tmp/project/build/custom_os/release/app.pkg',
              'prebuiltApplication': true,
            },
            <String, Object?>{'method': 'uninstallApp', 'appId': 'com.example.project_app'},
          ]),
        );
      },
    );

    test('returns INVALID_PARAMS (-32602) on missing or invalid RPC parameters', () async {
      void entryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_TestDeviceService()]),
        );
      }

      final ExtensionConnection conn = await ExtensionConnection.spawn(entryPoint, logger: logger);
      addTearDown(conn.dispose);

      const validProjectMap = <String, Object?>{
        ExtensionFlutterProject.appNameKey: 'my_app',
        ExtensionFlutterProject.buildDirectoryKey: 'file:///tmp/my_app/build/',
        ExtensionFlutterProject.directoryKey: 'file:///tmp/my_app/',
      };

      final invalidRequests = <(String, Map<String, Object?>)>[
        (
          DeviceService.resolveApplicationMethod,
          <String, Object?>{
            ExtensionApplicationResolutionContext.buildModeKey: 'debug',
            ExtensionApplicationResolutionContext.projectKey: validProjectMap,
          },
        ),
        (
          DeviceService.installAppMethod,
          const <String, Object?>{
            DeviceService.deviceIdParam: '',
            DeviceService.bundleUriParam: 'file:///tmp/app.bundle',
          },
        ),
        (
          DeviceService.installAppMethod,
          const <String, Object?>{
            DeviceService.deviceIdParam: 'device-1',
            DeviceService.bundleUriParam: 'file:///',
          },
        ),
        (
          DeviceService.installAppMethod,
          const <String, Object?>{
            DeviceService.deviceIdParam: 'device-1',
            DeviceService.bundleUriParam: 'file:///tmp/app.bundle',
            DeviceService.prebuiltApplicationParam: 'yes',
          },
        ),
        for (final method in const <String>[
          DeviceService.uninstallAppMethod,
          DeviceService.isAppInstalledMethod,
        ]) ...<(String, Map<String, Object?>)>[
          (method, const <String, Object?>{DeviceService.deviceIdParam: 'device-1'}),
          (
            method,
            const <String, Object?>{
              DeviceService.deviceIdParam: 'device-1',
              DeviceService.appIdParam: '',
            },
          ),
          (
            method,
            const <String, Object?>{
              DeviceService.deviceIdParam: 'device-1',
              DeviceService.appIdParam: 42,
            },
          ),
        ],
      ];

      for (final (String method, Map<String, Object?> params) in invalidRequests) {
        await expectLater(
          conn.sendRequest(method, params: params),
          throwsA(_isInvalidParamsRpcException()),
        );
      }
    });
  });

  group('ExtensionBackedDevice resolveApplicationPackage and delegation', () {
    late MemoryFileSystem fs;
    late BufferLogger logger;

    const targetDevice = TargetDevice(
      buildTarget: 'custom-linux-build',
      category: Category.mobile,
      id: 'ext-device-1',
      name: 'Extension Device 1',
      supportsInstall: true,
      targetPlatform: 'custom-embedder-arm64',
    );

    setUp(() {
      fs = MemoryFileSystem.test();
      fs.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: test_project_app\n');
      logger = BufferLogger.test();
    });

    Future<(ExtensionConnection, ExtensionBackedDevice)> spawnDevice(
      ExtensionEntryPoint entryPoint, {
      TargetDevice target = targetDevice,
    }) async {
      final ExtensionConnection conn = await ExtensionConnection.spawn(entryPoint, logger: logger);
      addTearDown(conn.dispose);
      final device = ExtensionBackedDevice(
        buildManager: _createBuildManager(logger: logger),
        connection: conn,
        deviceService: ExtensionDeviceClient(conn, logger: logger),
        fileSystem: fs,
        logger: logger,
        targetDevice: target,
      );
      addTearDown(device.dispose);
      return (conn, device);
    }

    test(
      'falls back to pubspec appName on null or -32601 and rejects empty appName or root binary',
      () async {
        void nullEntryPoint(SendPort sendPort) {
          unawaited(
            ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_TestDeviceService()]),
          );
        }

        final (_, ExtensionBackedDevice nullDevice) = await spawnDevice(nullEntryPoint);
        final ApplicationPackage? fallbackPkg = await nullDevice.resolveApplicationPackage(
          buildInfo: BuildInfo.debug,
        );
        expect(fallbackPkg!.id, 'test_project_app');
        expect((fallbackPkg as ExtensionBackedApplicationPackage).bundleUri, isNull);

        // Invalid root applicationBinary logs an error and returns null instead of throwing.
        logger.clear();
        expect(
          await nullDevice.resolveApplicationPackage(
            applicationBinary: fs.file('/'),
            buildInfo: BuildInfo.debug,
          ),
          isNull,
        );
        expect(logger.errorText, contains('Failed to resolve application for "ext-device-1"'));

        // Empty pubspec.yaml name returns null with an actionable error instead of synthesizing id: ''.
        fs.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: ""\n');
        logger.clear();
        expect(await nullDevice.resolveApplicationPackage(buildInfo: BuildInfo.debug), isNull);
        expect(logger.errorText, contains('pubspec.yaml has an empty "name"'));
        fs.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: test_project_app\n');

        void legacyEntryPoint(SendPort sendPort) {
          final channel = IsolateChannel<Object?>.connectSend(sendPort);
          final peer = json_rpc.Peer.withoutJson(channel)
            ..registerMethod(ToolExtensionEntryPoint.getCapabilitiesMethod, () {
              return const ToolExtensionCapabilities(
                extensionName: 'legacy_device_ext',
                services: <String>[DeviceService.serviceNamespace],
                supportedPlatforms: <String>{'linux'},
              ).toMap();
            });
          unawaited(peer.listen());
        }

        final File prebuiltFile = fs.file('/prebuilt/legacy.pkg')..createSync(recursive: true);
        final (_, ExtensionBackedDevice legacyDevice) = await spawnDevice(legacyEntryPoint);
        logger.clear();
        final ApplicationPackage? legacyFallback = await legacyDevice.resolveApplicationPackage(
          applicationBinary: prebuiltFile,
          buildInfo: BuildInfo.debug,
        );
        expect(legacyFallback, isA<PrebuiltExtensionBackedApplicationPackage>());
        expect(legacyFallback!.id, 'test_project_app');
        expect(logger.errorText, isEmpty);
      },
    );

    test('treats !supportsInstall as no-op', () async {
      void entryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_TestDeviceService()]),
        );
      }

      final (_, ExtensionBackedDevice noInstallDevice) = await spawnDevice(
        entryPoint,
        target: const TargetDevice(
          category: Category.desktop,
          id: 'ext-device-no-install',
          name: 'No Install Extension Device',
        ),
      );
      final File bundleFile = fs.file('/build/app.pkg')..createSync(recursive: true);
      final app = PrebuiltExtensionBackedApplicationPackage(
        applicationPackage: bundleFile,
        bundleUri: bundleFile.absolute.uri,
        id: 'com.example.app',
        name: 'app.pkg',
      );
      expect(noInstallDevice.supportsInstall, isFalse);
      expect(await noInstallDevice.isAppInstalled(app), isFalse);
      expect(await noInstallDevice.installApp(app), isTrue);
      expect(await noInstallDevice.uninstallApp(app), isTrue);
      expect(logger.errorText, isEmpty);
    });

    test('formats ToolExtensionException (-32001) and default DeviceService UnsupportedError over real RPC', () async {
      void domainErrorEntryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _TestDeviceService(
              onResolveApplication: (ExtensionApplicationResolutionContext _) async =>
                  throw const ToolExtensionException('Manifest missing appId.'),
              onInstallApp: (String _, Uri _, bool _) async =>
                  throw const ToolExtensionException('Device storage full.'),
              onIsAppInstalled: (String _, String _) async =>
                  throw const ToolExtensionException('Device offline.'),
              onUninstallApp: (String _, String _) async =>
                  throw const ToolExtensionException('App is system-protected.'),
            ),
          ], extensionName: 'domain_error_extension'),
        );
      }

      final File bundleFile = fs.file('/build/app.pkg')..createSync(recursive: true);
      final app = PrebuiltExtensionBackedApplicationPackage(
        applicationPackage: bundleFile,
        bundleUri: bundleFile.absolute.uri,
        id: 'com.example.app',
        name: 'app.pkg',
      );

      final (_, ExtensionBackedDevice domainDevice) = await spawnDevice(domainErrorEntryPoint);
      expect(await domainDevice.resolveApplicationPackage(buildInfo: BuildInfo.debug), isNull);
      expect(
        logger.errorText.trim(),
        'Failed to resolve application for "ext-device-1" '
        '("domain_error_extension"): Manifest missing appId.',
      );
      logger.clear();
      expect(await domainDevice.isAppInstalled(app), isFalse);
      expect(
        logger.errorText.trim(),
        'Failed to check if application "com.example.app" is installed on '
        '"ext-device-1" ("domain_error_extension"): Device offline.',
      );
      logger.clear();
      expect(await domainDevice.installApp(app), isFalse);
      expect(
        logger.errorText.trim(),
        'Failed to install application "com.example.app" on '
        '"ext-device-1" ("domain_error_extension"): Device storage full.',
      );
      logger.clear();
      expect(await domainDevice.uninstallApp(app), isFalse);
      expect(
        logger.errorText.trim(),
        'Failed to uninstall application "com.example.app" from '
        '"ext-device-1" ("domain_error_extension"): App is system-protected.',
      );

      // Default DeviceService throws UnsupportedError across the real isolate RPC boundary.
      void defaultEntryPoint(SendPort sendPort) {
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _TestDeviceService(),
          ], extensionName: 'default_device_extension'),
        );
      }

      final (_, ExtensionBackedDevice defaultDevice) = await spawnDevice(defaultEntryPoint);
      logger.clear();
      expect(await defaultDevice.installApp(app), isFalse);
      expect(logger.errorText, contains('App installation is not supported on ext-device-1.'));
      logger.clear();
      expect(await defaultDevice.uninstallApp(app), isFalse);
      expect(logger.errorText, contains('App uninstallation is not supported on ext-device-1.'));
      logger.clear();
      expect(await defaultDevice.isAppInstalled(app), isFalse);
      expect(
        logger.errorText,
        contains('Checking app installation status is not supported on ext-device-1.'),
      );
    });

    test(
      'catches raw UnsupportedError and disposed ExtensionConnection StateError via on Object',
      () async {
        void entryPoint(SendPort sendPort) {
          unawaited(
            ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_TestDeviceService()]),
          );
        }

        final File bundleFile = fs.file('/build/app.pkg')..createSync(recursive: true);
        final app = PrebuiltExtensionBackedApplicationPackage(
          applicationPackage: bundleFile,
          bundleUri: bundleFile.absolute.uri,
          id: 'com.example.app',
          name: 'app.pkg',
        );

        final (ExtensionConnection conn, ExtensionBackedDevice device) = await spawnDevice(
          entryPoint,
        );
        await conn.dispose();
        logger.clear();
        expect(await device.isAppInstalled(app), isFalse);
        expect(
          logger.errorText,
          contains('Failed to check if application "com.example.app" is installed'),
        );

        final unsupportedDevice = ExtensionBackedDevice(
          buildManager: _createBuildManager(logger: logger),
          connection: conn,
          deviceService: _TestDeviceService(
            onResolveApplication: (ExtensionApplicationResolutionContext _) async =>
                throw UnsupportedError('Not supported'),
          ),
          fileSystem: fs,
          logger: logger,
          targetDevice: targetDevice,
        );
        logger.clear();
        expect(
          await unsupportedDevice.resolveApplicationPackage(buildInfo: BuildInfo.debug),
          isNull,
        );
        expect(logger.errorText, contains('Unsupported operation: Not supported'));
      },
    );
  });
}

final class _DomainErrorDeviceService extends DeviceService {
  @override
  Future<List<TargetDevice>> getDevices() async {
    throw const ToolExtensionException('Device discovery failed: daemon not running.');
  }

  @override
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  }) async => true;

  @override
  Future<bool> launchApp({
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
  }) async {
    throw const ToolExtensionException('Launch failed: device disconnected.');
  }

  @override
  Future<Uri?> getVmServiceUri({required String deviceId}) async => null;

  @override
  Future<bool> stopApp({required String deviceId}) async {
    throw const ToolExtensionException('Stop failed: app not running.');
  }

  @override
  Future<void> startLogStream({required String deviceId}) async {}

  @override
  Future<void> stopLogStream({required String deviceId}) async {}
}
