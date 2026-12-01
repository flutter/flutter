// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/screenshot.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:test/fake.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../../src/common.dart';
import '../../src/contexts.dart' show TestFlutterCommandContext;
import '../../src/fake_devices.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  setUpAll(() {
    Cache.disableLocking();
  });

  group('Validate screenshot options', () {
    test('has non-nullable context', () {
      final context = TestFlutterCommandContext();
      final command = ScreenshotCommand(context: context);
      expect(command.context, same(context));
    });

    test('rasterizer and skia screenshots do not require a device', () async {
      final context = TestFlutterCommandContext(fs: MemoryFileSystem.test());
      final command = ScreenshotCommand(
        context: context,
        vmServiceConnector:
            (
              Uri uri, {
              ReloadSources? reloadSources,
              Restart? restart,
              CompileExpression? compileExpression,
              FlutterProject? flutterProject,
              FlutterVersion? flutterVersion,
              PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
              CompressionOptions compression = CompressionOptions.compressionDefault,
              Device? device,
              required Logger logger,
            }) async {
              expect(uri.toString(), 'http://localhost:8181');
              throw Exception('dummy');
            },
      );

      await expectLater(
        () => createTestCommandRunner(command)
            .run(<String>['screenshot', '--type=skia', '--vm-service-url=http://localhost:8181']),
        throwsA(
          isException.having(
            (Exception exception) => exception.toString(),
            'message',
            contains('dummy'),
          ),
        ),
      );
    });

    test('rasterizer and skia screenshots require VM Service uri', () async {
      final context = TestFlutterCommandContext(fs: MemoryFileSystem.test());
      await expectLater(
        () =>
            createTestCommandRunner(ScreenshotCommand(context: context))
                .run(<String>['screenshot', '--type=skia']),
        throwsToolExit(message: 'VM Service URI must be specified for screenshot type skia'),
      );
    });

    test('device screenshots require device', () async {
      final context = TestFlutterCommandContext(fs: MemoryFileSystem.test());
      await expectLater(
        () =>
            createTestCommandRunner(ScreenshotCommand(context: context))
                .run(<String>['screenshot']),
        throwsToolExit(message: 'Must have a connected device for screenshot type device'),
      );
    });

    test('device screenshots cannot provide VM Service', () async {
      final context = TestFlutterCommandContext(fs: MemoryFileSystem.test());
      await expectLater(
        () =>
            createTestCommandRunner(ScreenshotCommand(context: context))
                .run(<String>['screenshot', '--vm-service-url=http://localhost:8181']),
        throwsToolExit(message: 'VM Service URI cannot be provided for screenshot type device'),
      );
    });
  });

  group('Screenshot file validation', () {
    test('successful in pwd', () async {
      final fs = MemoryFileSystem.test();
      fs.file('test.png').createSync();
      fs.directory('sub_dir').createSync();
      fs.file('sub_dir/test.png').createSync();

      expect(() => ScreenshotCommand.checkOutput(fs.file('test.png'), fs), returnsNormally);
      expect(() => ScreenshotCommand.checkOutput(fs.file('sub_dir/test.png'), fs), returnsNormally);
    });

    test('failed in pwd', () async {
      final fs = MemoryFileSystem.test();
      fs.directory('sub_dir').createSync();

      expect(
        () => ScreenshotCommand.checkOutput(fs.file('test.png'), fs),
        throwsToolExit(message: 'File was not created, ensure path is valid'),
      );
      expect(
        () => ScreenshotCommand.checkOutput(fs.file('../'), fs),
        throwsToolExit(message: 'File was not created, ensure path is valid'),
      );
      expect(
        () => ScreenshotCommand.checkOutput(fs.file('.'), fs),
        throwsToolExit(message: 'File was not created, ensure path is valid'),
      );
      expect(
        () => ScreenshotCommand.checkOutput(fs.file('/'), fs),
        throwsToolExit(message: 'File was not created, ensure path is valid'),
      );
      expect(
        () => ScreenshotCommand.checkOutput(fs.file('sub_dir/test.png'), fs),
        throwsToolExit(message: 'File was not created, ensure path is valid'),
      );
    });
  });

  group('Screenshot output validation', () {
    test('successful', () async {
      final fs = MemoryFileSystem.test();
      fs.file('test.png').createSync();

      expect(
        () => ScreenshotCommand.ensureOutputIsNotJsonRpcError(fs.file('test.png')),
        returnsNormally,
      );
    });

    test('failed', () async {
      final fs = MemoryFileSystem.test();
      fs.file('test.png').writeAsStringSync('{"jsonrpc":"2.0", "error":"something"}');

      expect(
        () => ScreenshotCommand.ensureOutputIsNotJsonRpcError(fs.file('test.png')),
        throwsToolExit(
          message: 'It appears the output file contains an error message, not valid output.',
        ),
      );
    });

    test('succeeds for binary non-UTF-8 file under 1000 bytes on ErrorHandlingFileSystem', () {
      final fs = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(),
        platform: FakePlatform(),
      );
      final File outputFile = fs.file('flutter_01.skp')
        ..writeAsBytesSync(const <int>[0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE, 0xFD]);

      expect(() => ScreenshotCommand.ensureOutputIsNotJsonRpcError(outputFile), returnsNormally);
    });
  });

  group('Screenshot for devices unsupported for project', () {
    late _TestDeviceManager testDeviceManager;
    late BufferLogger logger;
    late TestFlutterCommandContext context;

    setUp(() {
      logger = BufferLogger.test();
      testDeviceManager = _TestDeviceManager(logger: logger);
      context = TestFlutterCommandContext(
        deviceManager: testDeviceManager,
        fs: MemoryFileSystem.test(),
        logger: logger,
      );
    });

    test('should not throw for a single device', () async {
      final command = ScreenshotCommand(context: context);

      final deviceUnsupportedForProject = _ScreenshotDevice(
        id: '123',
        name: 'Device 1',
        isSupportedForProject: false,
      );

      testDeviceManager.devices = <Device>[deviceUnsupportedForProject];

      final runner = TestFlutterCommandRunner(
        deviceManager: testDeviceManager,
        commandContext: context,
      )..addCommand(command);
      await runner.run(<String>['screenshot']);
    });

    test('should tool exit for multiple devices', () async {
      final command = ScreenshotCommand(context: context);

      final devicesUnsupportedForProject = <_ScreenshotDevice>[
        _ScreenshotDevice(id: '123', name: 'Device 1', isSupportedForProject: false),
        _ScreenshotDevice(id: '456', name: 'Device 2', isSupportedForProject: false),
      ];

      testDeviceManager.devices = devicesUnsupportedForProject;

      final runner = TestFlutterCommandRunner(
        deviceManager: testDeviceManager,
        commandContext: context,
      )..addCommand(command);
      await expectLater(
        () => runner.run(<String>['screenshot']),
        throwsToolExit(message: 'Must have a connected device for screenshot type device'),
      );

      expect(
        logger.statusText,
        contains('''
More than one device connected; please specify a device with the '-d <deviceId>' flag, or use '-d all' to act on all devices.

Device 1 (mobile) • 123 • android • 1.2.3
Device 2 (mobile) • 456 • android • 1.2.3
'''),
      );
    });
  });

  group('Skia screenshot execution', () {
    test('successful Skia screenshot with custom out', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final context = TestFlutterCommandContext(fs: fs, logger: logger);

      final fakeVmService = _FakeFlutterVmService(
        response: vm_service.Response.parse(<String, Object?>{
          'type': 'Response',
          'skp': base64.encode(utf8.encode('valid skp data')),
        }),
      );

      final command = ScreenshotCommand(
        context: context,
        vmServiceConnector:
            (
              Uri uri, {
              ReloadSources? reloadSources,
              Restart? restart,
              CompileExpression? compileExpression,
              FlutterProject? flutterProject,
              FlutterVersion? flutterVersion,
              PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
              CompressionOptions compression = CompressionOptions.compressionDefault,
              Device? device,
              required Logger logger,
            }) async {
              expect(uri.toString(), 'http://localhost:8181');
              expect(flutterVersion, same(context.flutterVersion));
              return fakeVmService;
            },
      );

      await createTestCommandRunner(command).run(<String>[
        'screenshot',
        '--type=skia',
        '--vm-service-url=http://localhost:8181',
        '--out=screenshot.skp',
      ]);

      final File outputFile = fs.file('screenshot.skp');
      expect(outputFile.existsSync(), isTrue);
      expect(outputFile.readAsStringSync(), 'valid skp data');
      expect(logger.statusText, contains('Screenshot written to screenshot.skp (0kB).'));
    });

    test('failed Skia screenshot when disconnected', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final context = TestFlutterCommandContext(fs: fs, logger: logger);

      final fakeVmService = _FakeFlutterVmService();

      final command = ScreenshotCommand(
        context: context,
        vmServiceConnector:
            (
              Uri uri, {
              ReloadSources? reloadSources,
              Restart? restart,
              CompileExpression? compileExpression,
              FlutterProject? flutterProject,
              FlutterVersion? flutterVersion,
              PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
              CompressionOptions compression = CompressionOptions.compressionDefault,
              Device? device,
              required Logger logger,
            }) async {
              return fakeVmService;
            },
      );

      await createTestCommandRunner(command)
          .run(<String>['screenshot', '--type=skia', '--vm-service-url=http://localhost:8181']);

      expect(
        logger.errorText,
        contains('The Skia picture request failed, probably because the device was disconnected'),
      );
    });

    test('throws ToolExit when screenshotSkp fails with RPCError', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final context = TestFlutterCommandContext(fs: fs, logger: logger);

      final fakeVmService = _FakeFlutterVmService(
        rpcError: vm_service.RPCError(
          kScreenshotSkpMethod,
          vm_service.RPCErrorKind.kServerError.code,
          'Cannot capture SKP screenshot with Impeller enabled.',
        ),
      );

      final command = ScreenshotCommand(
        context: context,
        vmServiceConnector:
            (
              Uri uri, {
              ReloadSources? reloadSources,
              Restart? restart,
              CompileExpression? compileExpression,
              FlutterProject? flutterProject,
              FlutterVersion? flutterVersion,
              PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
              CompressionOptions compression = CompressionOptions.compressionDefault,
              Device? device,
              required Logger logger,
            }) async {
              return fakeVmService;
            },
      );

      await expectLater(
        () => createTestCommandRunner(command).run(<String>[
          'screenshot',
          '--type=skia',
          '--vm-service-url=http://localhost:8181',
          '--out=screenshot.skp',
        ]),
        throwsToolExit(
          message:
              'The Skia picture request failed: '
              'Cannot capture SKP screenshot with Impeller enabled.',
        ),
      );
      expect(fs.file('screenshot.skp').existsSync(), isFalse);
    });
  });
}

class _ScreenshotDevice extends Fake implements Device {
  _ScreenshotDevice({required this.id, required this.name, required this._isSupportedForProject});

  @override
  final String name;

  @override
  String get displayName => name;

  @override
  final String id;

  final bool _isSupportedForProject;

  @override
  bool isSupportedForProject(FlutterProject flutterProject) => _isSupportedForProject;

  @override
  bool supportsScreenshot = true;

  @override
  bool get isConnected => true;

  @override
  Future<bool> isSupported() async => true;

  @override
  bool ephemeral = true;

  @override
  DeviceConnectionInterface connectionInterface = DeviceConnectionInterface.attached;

  @override
  Future<void> takeScreenshot(File outputFile) async {
    outputFile.writeAsBytesSync(<int>[1, 2, 3, 4]);
  }

  @override
  Future<String> get targetPlatformDisplayName async => 'android';

  @override
  Future<String> get sdkNameAndVersion async => '1.2.3';

  @override
  Future<TargetPlatform> get targetPlatform => Future<TargetPlatform>.value(TargetPlatform.android);

  @override
  Future<bool> get isLocalEmulator async => false;

  @override
  Category get category => Category.mobile;
}

class _TestDeviceManager extends DeviceManager {
  _TestDeviceManager({required super.logger, FileSystem? fileSystem})
    : super(fileSystem: fileSystem ?? MemoryFileSystem.test());
  List<Device> devices = <Device>[];

  @override
  List<DeviceDiscovery> get deviceDiscoverers {
    final discoverer = FakePollingDeviceDiscovery();
    devices.forEach(discoverer.addDevice);
    return <DeviceDiscovery>[discoverer];
  }
}

class _FakeFlutterVmService extends Fake implements FlutterVmService {
  _FakeFlutterVmService({this.response, this.rpcError});

  final vm_service.Response? response;
  final vm_service.RPCError? rpcError;

  @override
  Future<vm_service.Response?> screenshotSkp() async {
    if (rpcError case final error?) {
      throw error;
    }
    return response;
  }
}
