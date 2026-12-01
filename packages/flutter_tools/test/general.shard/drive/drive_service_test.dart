// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/dds.dart';
import 'package:flutter_tools/src/base/io.dart' as io;
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/drive/drive_service.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:package_config/package_config_types.dart';
import 'package:test/fake.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fake_vm_services.dart';
import '../../src/fakes.dart';

final fakeUnpausedIsolate = vm_service.Isolate(
  id: '1',
  pauseEvent: vm_service.Event(kind: vm_service.EventKind.kResume, timestamp: 0),
  breakpoints: <vm_service.Breakpoint>[],
  libraries: <vm_service.LibraryRef>[
    vm_service.LibraryRef(id: '1', uri: 'file:///hello_world/main.dart', name: ''),
  ],
  livePorts: 0,
  name: 'test',
  number: '1',
  pauseOnExit: false,
  runnable: true,
  startTime: 0,
  isSystemIsolate: false,
  isolateFlags: <vm_service.IsolateFlag>[],
);

final fakeVM = vm_service.VM(
  isolates: <vm_service.IsolateRef>[fakeUnpausedIsolate],
  pid: 1,
  hostCPU: '',
  isolateGroups: <vm_service.IsolateGroupRef>[],
  targetCPU: '',
  startTime: 0,
  name: 'dart',
  architectureBits: 64,
  operatingSystem: '',
  version: '',
  systemIsolateGroups: <vm_service.IsolateGroupRef>[],
  systemIsolates: <vm_service.IsolateRef>[],
);

final getVM = FakeVmServiceRequest(
  method: 'getVM',
  args: <String, Object>{},
  jsonResponse: fakeVM.toJson(),
);

void main() {
  test('Exits if device fails to start', () {
    final DriverService driverService = setUpDriverService();
    final Device device = FakeDevice(LaunchResult.failed());

    expect(
      () => driverService.start(
        BuildInfo.profile,
        device,
        DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
      ),
      throwsToolExit(message: 'Application failed to start. Will not run test. Quitting.'),
    );
  });

  test('Exits if application package is null for target platform', () async {
    final DriverService driverService = setUpDriverService(
      applicationPackageFactory: FakeApplicationPackageFactory(),
    );
    final Device device = FakeDevice(LaunchResult.succeeded());

    await expectLater(
      () => driverService.start(
        BuildInfo.profile,
        device,
        DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
      ),
      throwsToolExit(
        message:
            'No application found for TargetPlatform.android_arm.\n'
            'Is your project missing an android/AndroidManifest.xml?\n'
            'Consider running "flutter create ." to create one.',
      ),
    );
  });

  test('Exits without missing project hint if prebuilt application package is null', () async {
    final DriverService driverService = setUpDriverService(
      applicationPackageFactory: FakeApplicationPackageFactory(),
    );
    final Device device = FakeDevice(LaunchResult.succeeded());

    await expectLater(
      () => driverService.start(
        BuildInfo.profile,
        device,
        DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
        applicationBinary: MemoryFileSystem.test().file('app.apk'),
      ),
      throwsA(
        isA<ToolExit>().having(
          (ToolExit error) => error.message,
          'message',
          'No application found for TargetPlatform.android_arm.',
        ),
      ),
    );
  });

  test('Retries application launch if it fails the first time', () async {
    final fakeVmServiceHost = FakeVmServiceHost(requests: <FakeVmServiceRequest>[getVM]);
    final processManager = FakeProcessManager.list(<FakeCommand>[
      const FakeCommand(
        command: <String>['dart', '--enable-experiment=non-nullable', 'foo.test'],
        exitCode: 23,
        environment: <String, String>{
          'FOO': 'BAR',
          'VM_SERVICE_URL': 'http://127.0.0.1:1234/', // dds forwarded URI
        },
      ),
    ]);
    final DriverService driverService = setUpDriverService(
      processManager: processManager,
      vmService: fakeVmServiceHost.vmService,
    );
    final Device device = FakeDevice(
      LaunchResult.succeeded(vmServiceUri: Uri.parse('http://127.0.0.1:63426/1UasC_ihpXY=/')),
    )..failOnce = true;

    await expectLater(
      () async => driverService.start(
        BuildInfo.profile,
        device,
        DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
      ),
      returnsNormally,
    );
  });

  test('Connects to device VM Service and runs test application', () async {
    final fakeVmServiceHost = FakeVmServiceHost(requests: <FakeVmServiceRequest>[getVM]);
    final processManager = FakeProcessManager.list(<FakeCommand>[
      const FakeCommand(
        command: <String>['dart', '--enable-experiment=non-nullable', 'foo.test'],
        exitCode: 23,
        environment: <String, String>{
          'FOO': 'BAR',
          'VM_SERVICE_URL': 'http://127.0.0.1:1234/', // dds forwarded URI
        },
      ),
    ]);
    final DriverService driverService = setUpDriverService(
      processManager: processManager,
      vmService: fakeVmServiceHost.vmService,
      platform: FakePlatform(environment: <String, String>{'FOO': 'BAR'}),
    );
    final Device device = FakeDevice(
      LaunchResult.succeeded(vmServiceUri: Uri.parse('http://127.0.0.1:63426/1UasC_ihpXY=/')),
    );

    await driverService.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
    );
    final int testResult = await driverService.startTest(
      'foo.test',
      DriveTestSpecification(
        arguments: const <String>['--enable-experiment=non-nullable'],
        packageConfig: PackageConfig(<Package>[Package('test', Uri.base)]),
      ),
    );

    expect(testResult, 23);
  });

  test(
    'Connects to device VM Service and runs test application with devtools memory profile',
    () async {
      final fakeVmServiceHost = FakeVmServiceHost(requests: <FakeVmServiceRequest>[getVM]);
      final processManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>['dart', '--enable-experiment=non-nullable', 'foo.test'],
          exitCode: 23,
          environment: <String, String>{
            'FOO': 'BAR',
            'VM_SERVICE_URL': 'http://127.0.0.1:1234/', // dds forwarded URI
          },
        ),
      ]);
      final launcher = FakeDevtoolsLauncher();
      final DriverService driverService = setUpDriverService(
        processManager: processManager,
        vmService: fakeVmServiceHost.vmService,
        devtoolsLauncher: launcher,
        platform: FakePlatform(environment: <String, String>{'FOO': 'BAR'}),
      );
      final Device device = FakeDevice(
        LaunchResult.succeeded(vmServiceUri: Uri.parse('http://127.0.0.1:63426/1UasC_ihpXY=/')),
      );

      await driverService.start(
        BuildInfo.profile,
        device,
        DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
      );
      final int testResult = await driverService.startTest(
        'foo.test',
        DriveTestSpecification(
          arguments: const <String>['--enable-experiment=non-nullable'],
          packageConfig: PackageConfig(<Package>[Package('test', Uri.base)]),
          profileMemory: 'devtools_memory.json',
        ),
      );

      expect(launcher.closed, true);
      expect(testResult, 23);
    },
  );

  test('Uses dart to execute the test if there is no package:test dependency', () async {
    final fakeVmServiceHost = FakeVmServiceHost(requests: <FakeVmServiceRequest>[getVM]);
    final processManager = FakeProcessManager.list(<FakeCommand>[
      const FakeCommand(
        command: <String>['dart', '--enable-experiment=non-nullable', 'foo.test'],
        exitCode: 23,
        environment: <String, String>{
          'FOO': 'BAR',
          'VM_SERVICE_URL': 'http://127.0.0.1:1234/', // dds forwarded URI
        },
      ),
    ]);
    final DriverService driverService = setUpDriverService(
      processManager: processManager,
      vmService: fakeVmServiceHost.vmService,
      platform: FakePlatform(environment: <String, String>{'FOO': 'BAR'}),
    );
    final Device device = FakeDevice(
      LaunchResult.succeeded(vmServiceUri: Uri.parse('http://127.0.0.1:63426/1UasC_ihpXY=/')),
    );

    await driverService.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
    );
    final int testResult = await driverService.startTest(
      'foo.test',
      const DriveTestSpecification(
        arguments: <String>['--enable-experiment=non-nullable'],
        packageConfig: PackageConfig.empty,
      ),
    );

    expect(testResult, 23);
  });

  test('Connects to device VM Service and runs test application without dds', () async {
    final fakeVmServiceHost = FakeVmServiceHost(requests: <FakeVmServiceRequest>[getVM]);
    final processManager = FakeProcessManager.list(<FakeCommand>[
      const FakeCommand(
        command: <String>['dart', 'foo.test'],
        exitCode: 11,
        environment: <String, String>{'VM_SERVICE_URL': 'http://127.0.0.1:63426/1UasC_ihpXY=/'},
      ),
    ]);
    final DriverService driverService = setUpDriverService(
      processManager: processManager,
      vmService: fakeVmServiceHost.vmService,
    );
    final Device device = FakeDevice(
      LaunchResult.succeeded(vmServiceUri: Uri.parse('http://127.0.0.1:63426/1UasC_ihpXY=/')),
    );
    final dds = device.dds as FakeDartDevelopmentService;

    expect(dds.started, false);
    await driverService.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(BuildInfo.profile, enableDds: false, ipv6: true),
    );
    expect(dds.started, false);

    final int testResult = await driverService.startTest(
      'foo.test',
      DriveTestSpecification(packageConfig: PackageConfig(<Package>[Package('test', Uri.base)])),
    );

    expect(testResult, 11);
    expect(dds.started, false);
  });

  test('Safely stops and uninstalls application', () async {
    final fakeVmServiceHost = FakeVmServiceHost(requests: <FakeVmServiceRequest>[getVM]);
    final processManager = FakeProcessManager.empty();
    final DriverService driverService = setUpDriverService(
      processManager: processManager,
      vmService: fakeVmServiceHost.vmService,
    );
    final device = FakeDevice(
      LaunchResult.succeeded(vmServiceUri: Uri.parse('http://127.0.0.1:63426/1UasC_ihpXY=/')),
    );

    await driverService.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
    );
    await driverService.stop();

    expect(device.didStopApp, true);
    expect(device.didUninstallApp, true);
    expect(device.didDispose, true);
  });

  test('Can connect to existing application and stop it during cleanup', () async {
    final fakeVmServiceHost = FakeVmServiceHost(
      requests: <FakeVmServiceRequest>[
        getVM,
        const FakeVmServiceRequest(
          method: 'ext.flutter.exit',
          args: <String, Object>{'isolateId': '1'},
        ),
      ],
    );
    final processManager = FakeProcessManager.empty();
    final DriverService driverService = setUpDriverService(
      processManager: processManager,
      vmService: fakeVmServiceHost.vmService,
    );
    final device = FakeDevice(LaunchResult.failed());

    await driverService.reuseApplication(
      Uri.parse('http://127.0.0.1:63426/1UasC_ihpXY=/'),
      device,
      DebuggingOptions.enabled(BuildInfo.debug),
    );
    await driverService.stop();
  });

  test('Can connect to existing application using ws URI', () async {
    final fakeVmServiceHost = FakeVmServiceHost(
      requests: <FakeVmServiceRequest>[
        getVM,
        const FakeVmServiceRequest(
          method: 'ext.flutter.exit',
          args: <String, Object>{'isolateId': '1'},
        ),
      ],
    );
    final processManager = FakeProcessManager.empty();
    final DriverService driverService = setUpDriverService(
      processManager: processManager,
      vmService: fakeVmServiceHost.vmService,
    );
    final device = FakeDevice(LaunchResult.failed());

    await driverService.reuseApplication(
      Uri.parse('ws://127.0.0.1:63426/1UasC_ihpXY=/ws/'),
      device,
      DebuggingOptions.enabled(BuildInfo.debug),
    );
    await driverService.stop();
  });

  test('Can connect to existing application using ws URI (no trailing slash)', () async {
    final fakeVmServiceHost = FakeVmServiceHost(
      requests: <FakeVmServiceRequest>[
        getVM,
        const FakeVmServiceRequest(
          method: 'ext.flutter.exit',
          args: <String, Object>{'isolateId': '1'},
        ),
      ],
    );
    final processManager = FakeProcessManager.empty();
    final DriverService driverService = setUpDriverService(
      processManager: processManager,
      vmService: fakeVmServiceHost.vmService,
    );
    final device = FakeDevice(LaunchResult.failed());

    await driverService.reuseApplication(
      Uri.parse('ws://127.0.0.1:63426/1UasC_ihpXY=/ws'),
      device,
      DebuggingOptions.enabled(BuildInfo.debug),
    );
    await driverService.stop();
  });

  test(
    'Can connect to existing application using ws URI (no trailing slash, ws in auth code)',
    () async {
      final fakeVmServiceHost = FakeVmServiceHost(
        requests: <FakeVmServiceRequest>[
          getVM,
          const FakeVmServiceRequest(
            method: 'ext.flutter.exit',
            args: <String, Object>{'isolateId': '1'},
          ),
        ],
      );
      final processManager = FakeProcessManager.empty();
      final DriverService driverService = setUpDriverService(
        processManager: processManager,
        vmService: fakeVmServiceHost.vmService,
      );
      final device = FakeDevice(LaunchResult.failed());

      await driverService.reuseApplication(
        Uri.parse('ws://127.0.0.1:63426/wsasC_ihpXY=/ws'),
        device,
        DebuggingOptions.enabled(BuildInfo.debug),
      );
      await driverService.stop();
    },
  );

  test('Does not call flutterExit on device types that do not support it', () async {
    final fakeVmServiceHost = FakeVmServiceHost(requests: <FakeVmServiceRequest>[getVM]);
    final processManager = FakeProcessManager.empty();
    final DriverService driverService = setUpDriverService(
      processManager: processManager,
      vmService: fakeVmServiceHost.vmService,
    );
    final device = FakeDevice(LaunchResult.failed(), supportsFlutterExit: false);

    await driverService.reuseApplication(
      Uri.parse('http://127.0.0.1:63426/1UasC_ihpXY=/'),
      device,
      DebuggingOptions.enabled(BuildInfo.debug),
    );
    await driverService.stop();
  });

  test('Listens to device log reader even if connection to VM service fails', () async {
    final processManager = FakeProcessManager.empty();
    final logger = BufferLogger.test();
    final logReader = FakeDeviceLogReader();
    final fileSystem = MemoryFileSystem.test();
    final DriverService driverService = FlutterDriverService(
      context: _TestFlutterDriverServiceContext(
        applicationPackageFactory: FakeApplicationPackageFactory(FakeApplicationPackage()),
        artifacts: Artifacts.test(),
        devtoolsLauncher: FakeDevtoolsLauncher(),
        fs: fileSystem,
        projectFactory: FlutterProjectFactory(
          config: Config.test(),
          fileSystem: fileSystem,
          logger: logger,
        ),
        flutterVersion: FakeFlutterVersion(),
        logger: logger,
        platform: FakePlatform(),
        processUtils: ProcessUtils(processManager: processManager, logger: logger),
      ),
      dartSdkPath: 'dart',
      logFlushDelay: Duration.zero,
      vmServiceConnector:
          (
            Uri httpUri, {
            ReloadSources? reloadSources,
            Restart? restart,
            CompileExpression? compileExpression,
            FlutterProject? flutterProject,
            FlutterVersion? flutterVersion,
            PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
            io.CompressionOptions compression = io.CompressionOptions.compressionDefault,
            Device? device,
            required Logger logger,
          }) async {
            throw Exception('Failed to connect to VM service');
          },
    );
    final device = FakeDevice(LaunchResult.failed(), logReader: logReader);

    try {
      await driverService.reuseApplication(
        Uri.parse('http://127.0.0.1:63426/1UasC_ihpXY=/'),
        device,
        DebuggingOptions.enabled(BuildInfo.debug),
      );
      fail('Expected reuseApplication to fail');
    } on Exception catch (e) {
      expect(e.toString(), contains('Failed to connect to VM service'));
    }
    expect(logReader.isListened, true);
  });

  group('DriveTestSpecification', () {
    test('has expected defaults', () {
      const spec = DriveTestSpecification(packageConfig: PackageConfig.empty);
      expect(spec.arguments, isEmpty);
      expect(spec.packageConfig, PackageConfig.empty);
      expect(spec.headless, isNull);
      expect(spec.chromeBinary, isNull);
      expect(spec.browserName, isNull);
      expect(spec.androidEmulator, isNull);
      expect(spec.driverPort, isNull);
      expect(spec.webBrowserFlags, isEmpty);
      expect(spec.browserDimension, isNull);
      expect(spec.profileMemory, isNull);
    });

    test('parseBrowserDimension splits width, height, and optional dpr', () {
      expect(DriveTestSpecification.parseBrowserDimension(null), isNull);
      expect(DriveTestSpecification.parseBrowserDimension('1600x1024'), <String>['1600', '1024']);
      expect(DriveTestSpecification.parseBrowserDimension('1600x1024@2'), <String>[
        '1600',
        '1024',
        '2',
      ]);
      expect(DriveTestSpecification.parseBrowserDimension('800,600@1.5'), <String>[
        '800',
        '600',
        '1.5',
      ]);
    });
  });
}

FlutterDriverService setUpDriverService({
  ApplicationPackageFactory? applicationPackageFactory,
  DevtoolsLauncher? devtoolsLauncher,
  Logger? logger,
  Platform? platform,
  ProcessManager? processManager,
  FlutterVmService? vmService,
}) {
  final Logger resolvedLogger = logger ?? BufferLogger.test();
  final fileSystem = MemoryFileSystem.test();
  return FlutterDriverService(
    context: _TestFlutterDriverServiceContext(
      applicationPackageFactory:
          applicationPackageFactory ?? FakeApplicationPackageFactory(FakeApplicationPackage()),
      artifacts: Artifacts.test(),
      devtoolsLauncher: devtoolsLauncher ?? FakeDevtoolsLauncher(),
      fs: fileSystem,
      projectFactory: FlutterProjectFactory(
        config: Config.test(),
        fileSystem: fileSystem,
        logger: resolvedLogger,
      ),
      flutterVersion: FakeFlutterVersion(),
      logger: resolvedLogger,
      platform: platform ?? FakePlatform(),
      processUtils: ProcessUtils(
        processManager: processManager ?? FakeProcessManager.any(),
        logger: resolvedLogger,
      ),
    ),
    dartSdkPath: 'dart',
    vmServiceConnector:
        (
          Uri httpUri, {
          ReloadSources? reloadSources,
          Restart? restart,
          CompileExpression? compileExpression,
          FlutterProject? flutterProject,
          FlutterVersion? flutterVersion,
          PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
          io.CompressionOptions compression = io.CompressionOptions.compressionDefault,
          Device? device,
          required Logger logger,
        }) async {
          if (httpUri.scheme != 'http') {
            fail('Expected an HTTP scheme, found $httpUri');
          }
          if (httpUri.path.endsWith('/ws')) {
            fail('Expected HTTP uri to not contain `/ws`, found $httpUri');
          }
          return vmService!;
        },
  );
}

/// Concrete test implementation of [FlutterDriverServiceContext].
class _TestFlutterDriverServiceContext({
  @override required final ApplicationPackageFactory applicationPackageFactory,
  @override required final Artifacts artifacts,
  @override required final DevtoolsLauncher devtoolsLauncher,
  @override required final FileSystem fs,
  @override required final FlutterProjectFactory projectFactory,
  @override required final FlutterVersion flutterVersion,
  @override required final Logger logger,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
}) implements FlutterDriverServiceContext;

class FakeApplicationPackageFactory extends Fake implements ApplicationPackageFactory {
  FakeApplicationPackageFactory([this.applicationPackage]);

  ApplicationPackage? applicationPackage;

  @override
  Future<ApplicationPackage?> getPackageForPlatform(
    TargetPlatform platform, {
    BuildInfo? buildInfo,
    File? applicationBinary,
  }) async => applicationPackage;
}

class FakeApplicationPackage extends Fake implements ApplicationPackage {
  @override
  String get name => 'fakeAppPackage';
}

class FakeDevice extends Fake implements Device {
  FakeDevice(this.result, {this.supportsFlutterExit = true, DeviceLogReader? logReader})
    : _logReader = logReader ?? NoOpDeviceLogReader('test');

  final DeviceLogReader _logReader;
  LaunchResult result;
  bool didStopApp = false;
  bool didUninstallApp = false;
  bool didDispose = false;
  bool failOnce = false;
  @override
  final PlatformType platformType = PlatformType.web;

  @override
  String get name => 'test';

  @override
  String get displayName => name;

  @override
  final bool supportsFlutterExit;

  @override
  final DartDevelopmentService dds = FakeDartDevelopmentService();

  @override
  Future<TargetPlatform> get targetPlatform async => TargetPlatform.android_arm;

  @override
  Future<DeviceLogReader> getLogReader({
    ApplicationPackage? app,
    bool includePastLogs = false,
  }) async => _logReader;

  @override
  Future<LaunchResult> startApp(
    ApplicationPackage? package, {
    String? mainPath,
    String? route,
    required DebuggingOptions debuggingOptions,
    Map<String, Object?> platformArgs = const <String, Object?>{},
    bool prebuiltApplication = false,
    bool ipv6 = false,
    String? userIdentifier,
  }) async {
    if (failOnce) {
      failOnce = false;
      return LaunchResult.failed();
    }
    return result;
  }

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async {
    didStopApp = true;
    return true;
  }

  @override
  Future<bool> uninstallApp(ApplicationPackage app, {String? userIdentifier}) async {
    didUninstallApp = true;
    return true;
  }

  @override
  Future<void> dispose() async {
    didDispose = true;
  }
}

class FakeDartDevelopmentService extends Fake
    with DartDevelopmentServiceLocalOperationsMixin
    implements DartDevelopmentService {
  bool started = false;
  bool disposed = false;

  @override
  final Uri uri = Uri.parse('http://127.0.0.1:1234/');

  @override
  Future<void> startDartDevelopmentService(
    Uri vmServiceUri, {
    Artifacts? artifacts,
    String? appName = 'Fake App',
    FlutterDevice? device,
    int? ddsPort,
    bool? ipv6,
    bool? disableServiceAuthCodes,
    bool enableDevTools = false,
    bool cacheStartupProfile = false,
    String? google3WorkspaceRoot,
    Uri? devToolsServerAddress,
  }) async {
    started = true;
  }

  @override
  Future<void> shutdown() async {
    disposed = true;
  }
}

class FakeDeviceLogReader implements DeviceLogReader {
  final StreamController<String> _logLinesController = StreamController<String>.broadcast();
  bool isListened = false;

  @override
  String get name => 'fake_log_reader';

  @override
  Stream<String> get logLines {
    isListened = true;
    return _logLinesController.stream;
  }

  @override
  Future<void> dispose() async {
    await _logLinesController.close();
  }

  @override
  Future<void> provideVmService(FlutterVmService connectedVmService) async {}
}
