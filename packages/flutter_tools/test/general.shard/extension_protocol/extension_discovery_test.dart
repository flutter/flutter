// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/signals.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_kernel_compiler.dart';
import 'package:flutter_tools/src/experimental/project_extension_finder.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;
import 'package:package_config/package_config.dart';
import 'package:stream_channel/isolate_channel.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

final class _AdvancingClock extends SystemClock {
  _AdvancingClock([DateTime? initial]) : _current = initial ?? DateTime.utc(2026, 1, 1, 1);

  DateTime _current;

  @override
  DateTime now() {
    final DateTime value = _current;
    _current = _current.add(const Duration(hours: 2));
    return value;
  }
}

final class _MutableClock extends SystemClock {
  _MutableClock(this.current);

  DateTime current;

  @override
  DateTime now() => current;
}

void _dummyExtensionEntryPoint(SendPort sendPort) {
  unawaited(ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[]));
}

void _singleServiceEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(
      sendPort,
      <ToolExtensionService>[_DummyService('test', 'ping')],
      supportedPlatforms: const <String>{'linux', 'macos'},
    ),
  );
}

void _failingExtensionEntryPoint(SendPort sendPort) {
  // Throws during isolate initialization before handshake.
  throw StateError('Simulated isolate startup failure');
}

void _failingServiceInitEntryPoint(SendPort sendPort) {
  unawaited(ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_FailingInitService()]));
}

void _duplicateRpcEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
      _DummyService('test', 'ping'),
      _DummyService('test', 'ping'),
    ]),
  );
}

final class _DummyService extends ToolExtensionService {
  _DummyService(this.namespace, this.methodName);

  @override
  final String namespace;
  final String methodName;

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{methodName: (Map<String, Object?> params) => 'ok'};
  }
}

final class _FailingInitService extends ToolExtensionService {
  @override
  String get namespace => 'failing';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    throw StateError('Simulated service initialize failure');
  }
}

final class _NotificationTestService extends ToolExtensionService {
  @override
  String get namespace => 'notify';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      'emitCustom': (Map<String, Object?> params) {
        sendNotification('notify.customEvent', <String, Object?>{'payload': params['payload']});
        return 'emitted';
      },
    };
  }
}

void _notificationExtensionEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_NotificationTestService()]),
  );
}

final class _LogTestService extends ToolExtensionService {
  @override
  String get namespace => 'log_test';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      'emitAll': (Map<String, Object?> _) {
        log('info message');
        log('warning message', level: .warning);
        log('error message', level: .error);
        log('trace message', level: .trace);
        return 'ok';
      },
      'emitAnsi': (Map<String, Object?> _) {
        log('\u001B[32mGreen unclosed');
        log('\u001B[1;33mBold yellow\u001B[m warning', level: .warning);
        log('Plain trace', level: .trace);
        return 'ok';
      },
      'emitControlSequences': (Map<String, Object?> _) {
        log('\u001B[2K\u001B[1ACleared\r\u0007\u0008\u007F\u009B\tindented\nnext line');
        log(
          '\u001B]0;Window Title\u0007\u001B]8;;https://flutter.dev\u001B\\Docs\u001B]8;;\u001B\\',
          level: .warning,
        );
        log('\u001B[2K\u001B[32mGreen cleared\u001B]0;Title\u0007', level: .error);
        return 'ok';
      },
      'emitExplicitTimestamp': (Map<String, Object?> _) {
        log('explicit timestamp', timestamp: DateTime(2026, 11, 18, 12, 30));
        return 'ok';
      },
      'emitMalformed': (Map<String, Object?> _) {
        sendNotification(ToolExtensionEntryPoint.logNotificationMethod, const <String, Object?>{
          ExtensionLogMessage.levelKey: 'unknown',
          ExtensionLogMessage.messageKey: 'bad',
        });
        return 'ok';
      },
    };
  }
}

void _logExtensionEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
      _LogTestService(),
    ], extensionName: 'log_ext'),
  );
}

final class _LogInInitService extends ToolExtensionService {
  @override
  String get namespace => 'log_init';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    log('init first');
    log('init second', level: .warning);
    return <String, ExtensionRpcHandler>{
      'emitAfterInit': (Map<String, Object?> _) {
        log('post-handshake');
        return 'ok';
      },
    };
  }
}

void _logInInitExtensionEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
      _LogInInitService(),
    ], extensionName: 'init_log_ext'),
  );
}

final class _ReservedLogMethodService extends ToolExtensionService {
  @override
  String get namespace => 'extension';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{'log': (Map<String, Object?> _) => null};
  }
}

void _reservedLogMethodEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_ReservedLogMethodService()]),
  );
}

final class _ExitingService extends ToolExtensionService {
  @override
  String get namespace => 'exit';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      'triggerExit': (Map<String, Object?> _) {
        Isolate.exit();
      },
    };
  }
}

void _exitingExtensionEntryPoint(SendPort sendPort) {
  unawaited(ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_ExitingService()]));
}

final class _AsyncErrorService extends ToolExtensionService {
  @override
  String get namespace => 'error';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      'triggerUnhandledError': (Map<String, Object?> _) {
        Timer.run(() {
          throw StateError('Simulated unhandled async error');
        });
        return Completer<Object?>().future;
      },
    };
  }
}

void _asyncErrorExtensionEntryPoint(SendPort sendPort) {
  unawaited(ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_AsyncErrorService()]));
}

final class _ProtocolHardeningService extends ToolExtensionService {
  _ProtocolHardeningService({this.onBeforeGetCurrentDir});

  final void Function()? onBeforeGetCurrentDir;

  @override
  String get namespace => 'hardening';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      'throwUserError': (Map<String, Object?> _) {
        throw const ToolExtensionException(
          'Missing custom SDK at /opt/custom_sdk',
          data: <String, Object?>{'sdkPath': '/opt/custom_sdk'},
        );
      },
      'throwUserErrorWithoutData': (Map<String, Object?> _) {
        throw const ToolExtensionException('Missing custom SDK without extra data');
      },
      'throwUnsupportedCapability': (Map<String, Object?> _) {
        throw UnsupportedError('Screen recording is not supported.');
      },
      'throwUnimplementedError': (Map<String, Object?> _) {
        throw UnimplementedError('Not implemented yet');
      },
      'callProcessExit': (Map<String, Object?> _) {
        io.exit(42);
      },
      'returnNonStringKeyMap': (Map<String, Object?> _) => const <Object?, Object?>{
        1: 'a',
        null: 'b',
      },
      'invokeHostRpc': (Map<String, Object?> params) async {
        final method = params['method']! as String;
        final Object? rawParams = params['params'];
        final Map<String, Object?> hostParams = rawParams is Map<String, Object?>
            ? rawParams
            : const <String, Object?>{};
        return sendHostRequest(method, hostParams);
      },
      'invokeHostRpcCatching': (Map<String, Object?> params) async {
        final method = params['method']! as String;
        try {
          await sendHostRequest(method, const <String, Object?>{});
          return const <String, Object?>{'caught': false};
        } on ToolExtensionException catch (error) {
          return <String, Object?>{
            'caught': true,
            'code': error.code,
            'message': error.message,
            'data': error.data,
          };
        }
      },
      'inspectStdin': (Map<String, Object?> _) async {
        return <String, Object?>{
          'echoMode': io.stdin.echoMode,
          'echoNewlineMode': io.stdin.echoNewlineMode,
          'hasTerminal': io.stdin.hasTerminal,
          'isEmpty': await io.stdin.isEmpty,
          'lineMode': io.stdin.lineMode,
          'readByteSync': io.stdin.readByteSync(),
          'readLineSync': io.stdin.readLineSync(),
          'supportsAnsiEscapes': io.stdin.supportsAnsiEscapes,
        };
      },
      'mutateStdinMode': (Map<String, Object?> params) {
        switch (params['mode']) {
          case 'echoMode':
            io.stdin.echoMode = true;
          case 'echoNewlineMode':
            io.stdin.echoNewlineMode = true;
          case 'lineMode':
            io.stdin.lineMode = false;
        }
        return null;
      },
      'getCurrentDir': (Map<String, Object?> _) {
        onBeforeGetCurrentDir?.call();
        return io.Directory.current.path;
      },
      'setCurrentDir': (Map<String, Object?> _) {
        io.Directory.current = io.Directory.systemTemp;
        return null;
      },
    };
  }

  Future<Object?> invokeHostRequestUnattached() {
    return sendHostRequest('host.echo', const <String, Object?>{});
  }
}

void _protocolHardeningEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_ProtocolHardeningService()]),
  );
}

void _cwdSnapshotEntryPoint(SendPort sendPort) {
  var currentDir = io.Directory('/initial_cwd');
  unawaited(
    io.IOOverrides.runZoned(
      () => ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
        _ProtocolHardeningService(
          onBeforeGetCurrentDir: () => currentDir = io.Directory('/mutated_cwd'),
        ),
      ]),
      getCurrentDirectory: () => currentDir,
    ),
  );
}

final class _ExitInInitService extends ToolExtensionService {
  @override
  String get namespace => 'exit_init';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    io.exit(1);
  }
}

void _exitInInitEntryPoint(SendPort sendPort) {
  unawaited(ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_ExitInInitService()]));
}

final class _ShutdownTrackingService extends ToolExtensionService {
  _ShutdownTrackingService(this.namespace, {this.gateSendPort, this.throwOnShutdown = false});

  @override
  final String namespace;
  final SendPort? gateSendPort;
  final bool throwOnShutdown;

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{'ping': (Map<String, Object?> _) => 'pong'};
  }

  @override
  Future<void> shutdown() async {
    if (gateSendPort case final SendPort gate) {
      final releasePort = ReceivePort();
      gate.send(releasePort.sendPort);
      await releasePort.first;
      releasePort.close();
    }
    sendNotification('lifecycle.shutdown', <String, Object?>{'service': namespace});
    if (throwOnShutdown) {
      throw StateError('Simulated shutdown failure in $namespace');
    }
  }
}

void _shutdownTrackingEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
      _ShutdownTrackingService('service_a', throwOnShutdown: true),
      _ShutdownTrackingService('service_b'),
    ]),
  );
}

void _writeExtensionPackage(
  Directory extDir, {
  String entrypointBody = 'void main(List<String> args, Object? message) {}',
}) {
  extDir.childDirectory('extension').childDirectory('flutter_tools').childFile('extension.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync(entrypointBody);
}

File _writePackageConfig(
  Directory rootDir, [
  Map<String, String> packageRoots = const <String, String>{},
  Map<String, Object?> extraData = const <String, Object?>{},
]) {
  final FileSystem fs = rootDir.fileSystem;
  final Directory dartToolDir = rootDir.childDirectory('.dart_tool')..createSync(recursive: true);
  final File packageConfigFile = dartToolDir.childFile('package_config.json');
  final Uri baseUri = packageConfigFile.absolute.uri;
  Uri resolveRootUri(String value) {
    if (fs.path.isAbsolute(value)) {
      return fs.directory(value).absolute.uri;
    }
    return baseUri.resolve(value.endsWith('/') ? value : '$value/');
  }

  final buffer = StringBuffer();
  PackageConfig.writeString(
    PackageConfig(<Package>[
      for (final MapEntry(:String key, :String value) in packageRoots.entries)
        Package(key, resolveRootUri(value), packageUriRoot: resolveRootUri(value).resolve('lib/')),
    ], extraData: extraData),
    buffer,
    baseUri,
  );
  packageConfigFile.writeAsStringSync(buffer.toString());
  return packageConfigFile;
}

DiscoveredProjectExtension _discoveredExtension(
  FileSystem fs, {
  String name = 'my_ext',
  String? rootPath,
  String? workspaceRootPath,
}) {
  final String fsRoot = fs.currentDirectory.path;
  final Directory dir = fs.directory(rootPath ?? fs.path.join(fsRoot, 'workspace', 'my_ext'));
  final String resolvedWorkspaceRoot =
      workspaceRootPath ?? fs.path.join(fsRoot, 'workspace', 'app');
  return DiscoveredProjectExtension(
    entrypointUri: dir
        .childDirectory('extension')
        .childDirectory('flutter_tools')
        .childFile('extension.dart')
        .uri,
    name: name,
    packageConfigUri: fs
        .file(fs.path.join(resolvedWorkspaceRoot, '.dart_tool', 'package_config.json'))
        .uri,
    packageUri: dir.childDirectory('lib').uri,
    rootUri: dir.uri,
    workspaceRootUri: fs.directory(resolvedWorkspaceRoot).uri,
  );
}

ExtensionKernelCompiler _createCompiler(
  FileSystem fs, {
  SystemClock? clock,
  String? flutterRootPath,
  Logger? logger,
  Platform? platform,
  ProcessManager? processManager,
  String? sdkRevision = '6623b84628f37ca8c5c8e3d217f8d3b72d019f02',
}) {
  final String resolvedFlutterRootPath =
      flutterRootPath ?? fs.path.join(fs.currentDirectory.path, 'flutter');
  final Directory dartSdkDir = fs
      .directory(resolvedFlutterRootPath)
      .childDirectory('bin')
      .childDirectory('cache')
      .childDirectory('dart-sdk');
  if (sdkRevision != null) {
    final File revisionFile = dartSdkDir.childFile('revision');
    if (!revisionFile.existsSync()) {
      revisionFile
        ..createSync(recursive: true)
        ..writeAsStringSync('$sdkRevision\n')
        ..setLastModifiedSync(DateTime.utc(2026));
    }
  }
  return ExtensionKernelCompiler(
    clock: clock ?? _AdvancingClock(),
    fileSystem: fs,
    flutterRoot: fs.directory(resolvedFlutterRootPath),
    logger: logger ?? BufferLogger.test(),
    platform: platform ?? FakePlatform(),
    processManager: processManager ?? FakeProcessManager.empty(),
  );
}

String _escapeDepfilePath(String path) => path.replaceAll(r'\', r'\\').replaceAll(' ', r'\ ');

FakeCommand _compileKernelCommand(
  FileSystem fs, {
  required String entrypointPath,
  required String outputDillPath,
  List<int> bytes = const <int>[1, 2, 3],
  String? depfileContent,
  Object? exception,
  int exitCode = 0,
  String? flutterRootPath,
  DateTime? modified,
  void Function()? onRunExtra,
  String? packageConfigPath,
  Platform? platform,
  String stderr = '',
  bool writeDefaultDepfile = true,
}) {
  final Platform resolvedPlatform = platform ?? FakePlatform();
  final String resolvedFlutterRootPath =
      flutterRootPath ?? fs.path.join(fs.currentDirectory.path, 'flutter');
  final String dartBinary = fs
      .directory(resolvedFlutterRootPath)
      .childDirectory('bin')
      .childDirectory('cache')
      .childDirectory('dart-sdk')
      .childDirectory('bin')
      .childFile(resolvedPlatform.isWindows ? 'dart.exe' : 'dart')
      .path;
  final String resolvedPackageConfigPath =
      packageConfigPath ??
      fs.path.join(
        fs.currentDirectory.path,
        'workspace',
        'app',
        '.dart_tool',
        'package_config.json',
      );
  final tempDillPath = '$outputDillPath.tmp';
  final tempDepfilePath = '$outputDillPath.d.tmp';
  return FakeCommand(
    command: <String>[
      dartBinary,
      'compile',
      'kernel',
      '--packages=$resolvedPackageConfigPath',
      '--output=$tempDillPath',
      '--depfile=$tempDepfilePath',
      entrypointPath,
    ],
    exception: exception,
    exitCode: exitCode,
    stderr: stderr,
    onRun: (_) {
      final File dill = fs.file(tempDillPath)
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      if (modified != null) {
        dill.setLastModifiedSync(modified);
      }
      final String? resolvedDepfile =
          depfileContent ??
          (writeDefaultDepfile
              ? '${_escapeDepfilePath(tempDillPath)}: '
                    '${_escapeDepfilePath(resolvedPackageConfigPath)} '
                    '${_escapeDepfilePath(entrypointPath)}\n'
              : null);
      if (resolvedDepfile != null) {
        fs.file(tempDepfilePath)
          ..createSync(recursive: true)
          ..writeAsStringSync(resolvedDepfile);
      }
      onRunExtra?.call();
    },
  );
}

void main() {
  group('ExtensionDiscovery & Connection Base', () {
    test('ExtensionConnection completes isolate handshake and retrieves capabilities', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _dummyExtensionEntryPoint,
        logger: logger,
      );
      expect(connection.capabilities, isA<ToolExtensionCapabilities>());
      expect(connection.capabilities.protocolVersion, kExtensionProtocolVersion);

      final discovery = ExtensionDiscovery(logger: logger);
      discovery.registerConnection(connection);
      expect(discovery.connections, hasLength(1));

      await discovery.dispose();
      expect(discovery.connections, isEmpty);
    });

    test(
      'ExtensionConnection.spawn sends protocolVersion in handshake and rejects newer versions',
      () async {
        final logger = BufferLogger.test();
        final capturedParamsPort = ReceivePort();
        addTearDown(capturedParamsPort.close);
        final SendPort capturedParamsSendPort = capturedParamsPort.sendPort;

        void futureProtocolEntryPoint(SendPort sendPort) {
          final channel = IsolateChannel<Object?>.connectSend(sendPort);
          final peer = json_rpc.Peer.withoutJson(channel);
          peer.registerMethod(ToolExtensionEntryPoint.getCapabilitiesMethod, (
            json_rpc.Parameters params,
          ) {
            capturedParamsSendPort.send(params.value);
            return <String, Object?>{
              ToolExtensionCapabilities.extensionNameKey: 'future_extension',
              ToolExtensionCapabilities.protocolVersionKey: kExtensionProtocolVersion + 1,
              ToolExtensionCapabilities.servicesKey: const <String>[],
              ToolExtensionCapabilities.supportedPlatformsKey: const <String>[
                'linux',
                'macos',
                'windows',
              ],
            };
          });
          unawaited(peer.listen());
        }

        await expectLater(
          ExtensionConnection.spawn(futureProtocolEntryPoint, logger: logger),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              allOf(
                contains('future_extension'),
                contains('${kExtensionProtocolVersion + 1}'),
                contains('Upgrade Flutter'),
              ),
            ),
          ),
        );

        expect(await capturedParamsPort.first, const <String, Object?>{
          ToolExtensionCapabilities.protocolVersionKey: kExtensionProtocolVersion,
        });
      },
    );

    test('ExtensionConnection.spawn throws and cleans up on isolate startup failure', () async {
      final logger = BufferLogger.test();
      await expectLater(
        ExtensionConnection.spawn(
          _failingExtensionEntryPoint,
          extensionName: 'failing_startup_ext',
          logger: logger,
        ),
        throwsA(
          isA<ExtensionCrashException>()
              .having(
                (ExtensionCrashException e) => e.extensionName,
                'extensionName',
                'failing_startup_ext',
              )
              .having(
                (ExtensionCrashException e) => e.toString(),
                'toString',
                contains('(package:failing_startup_ext)'),
              ),
        ),
      );
    });

    test('ExtensionConnection.spawn throws when service initialize throws', () async {
      final logger = BufferLogger.test();
      await expectLater(
        ExtensionConnection.spawn(_failingServiceInitEntryPoint, logger: logger),
        throwsA(
          isA<ExtensionCrashException>().having(
            (ExtensionCrashException e) => e.message,
            'message',
            contains('Simulated service initialize failure'),
          ),
        ),
      );
    });

    test('ExtensionConnection.spawn throws when service registers duplicate RPC method', () async {
      final logger = BufferLogger.test();
      await expectLater(
        ExtensionConnection.spawn(_duplicateRpcEntryPoint, logger: logger),
        throwsA(
          isA<ExtensionCrashException>().having(
            (ExtensionCrashException e) => e.message,
            'message',
            contains('Duplicate RPC method registered: "test.ping"'),
          ),
        ),
      );
    });

    test(
      'ExtensionConnection.spawn times out and kills hung isolate on handshake timeout',
      () async {
        final logger = BufferLogger.test();

        await expectLater(
          ExtensionConnection.spawn(
            hungExtensionEntryPoint,
            extensionName: 'hung_ext',
            logger: logger,
            timeout: const Duration(milliseconds: 50),
          ),
          throwsA(
            isA<TimeoutException>().having(
              (TimeoutException e) => e.message,
              'message',
              contains('Handshake with tool extension isolate timed out.'),
            ),
          ),
        );
      },
    );

    test('ExtensionDiscovery registers multiple connections and disposes them', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection1 = await ExtensionConnection.spawn(
        _dummyExtensionEntryPoint,
        logger: logger,
      );
      final ExtensionConnection connection2 = await ExtensionConnection.spawn(
        _dummyExtensionEntryPoint,
        logger: logger,
      );

      final discovery = ExtensionDiscovery(logger: logger);
      discovery.registerConnections(<ExtensionConnection>[connection1, connection2]);

      expect(discovery.connections, hasLength(2));
      await discovery.dispose();
      expect(discovery.connections, isEmpty);
    });

    test(
      'ToolExtensionCapabilities.fromJson eagerly deserializes lists and normalizes platforms',
      () {
        final capabilities = ToolExtensionCapabilities.fromJson(const <String, Object?>{
          ToolExtensionCapabilities.protocolVersionKey: kExtensionProtocolVersion,
          ToolExtensionCapabilities.servicesKey: <Object?>['diagnostics', 'config'],
          ToolExtensionCapabilities.supportedPlatformsKey: <Object?>['Linux', 'MacOS'],
        });

        expect(capabilities.protocolVersion, kExtensionProtocolVersion);
        expect(capabilities.services, const <String>['diagnostics', 'config']);
        expect(capabilities.supportedPlatforms, const <String>{'linux', 'macos'});
        expect(capabilities.supportsHostPlatform('LINUX'), isTrue);
        expect(capabilities.supportsHostPlatform('windows'), isFalse);
        expect(
          capabilities.toMap()[ToolExtensionCapabilities.protocolVersionKey],
          kExtensionProtocolVersion,
        );

        final defaultPlatformsCapabilities = ToolExtensionCapabilities.fromJson(
          const <String, Object?>{
            ToolExtensionCapabilities.protocolVersionKey: kExtensionProtocolVersion,
            ToolExtensionCapabilities.servicesKey: <Object?>['diagnostics'],
          },
        );
        expect(defaultPlatformsCapabilities.supportedPlatforms, isEmpty);
      },
    );

    test('ToolExtensionCapabilities.fromJson throws FormatException on invalid field types', () {
      expect(
        () => ToolExtensionCapabilities.fromJson(const <String, Object?>{
          ToolExtensionCapabilities.protocolVersionKey: kExtensionProtocolVersion,
          ToolExtensionCapabilities.extensionNameKey: 42,
        }),
        throwsFormatException,
      );
      expect(
        () => ToolExtensionCapabilities.fromJson(const <String, Object?>{
          ToolExtensionCapabilities.protocolVersionKey: kExtensionProtocolVersion,
          ToolExtensionCapabilities.servicesKey: 'not-a-list',
        }),
        throwsFormatException,
      );
      expect(
        () => ToolExtensionCapabilities.fromJson(const <String, Object?>{
          ToolExtensionCapabilities.protocolVersionKey: kExtensionProtocolVersion,
          ToolExtensionCapabilities.supportedPlatformsKey: <Object?>[123],
        }),
        throwsFormatException,
      );
      expect(
        () => ToolExtensionCapabilities.fromJson(const <String, Object?>{
          ToolExtensionCapabilities.servicesKey: <Object?>[],
        }),
        throwsFormatException,
      );
      expect(
        () => ToolExtensionCapabilities.fromJson(const <String, Object?>{
          ToolExtensionCapabilities.protocolVersionKey: '1',
        }),
        throwsFormatException,
      );
      expect(
        () => ToolExtensionCapabilities.fromJson(const <String, Object?>{
          ToolExtensionCapabilities.protocolVersionKey: 0,
        }),
        throwsFormatException,
      );
    });

    test('ToolExtensionEntryPoint.run rejects duplicate RPC method registration', () async {
      final service1 = _DummyService('test', 'ping');
      final service2 = _DummyService('test', 'ping');

      final receivePort = ReceivePort();
      addTearDown(receivePort.close);
      final messages = <Object?>[];
      final StreamSubscription<Object?> subscription = receivePort.listen(messages.add);
      addTearDown(subscription.cancel);

      await expectLater(
        ToolExtensionEntryPoint.run(receivePort.sendPort, <ToolExtensionService>[
          service1,
          service2,
        ]),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('Duplicate RPC method registered: "test.ping"'),
          ),
        ),
      );
      await pumpEventQueue();
      expect(messages, isEmpty);

      await expectLater(
        ToolExtensionEntryPoint.run(receivePort.sendPort, <ToolExtensionService>[
          _DummyService('extension', 'getCapabilities'),
        ]),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('Reserved RPC method registered: "extension.getCapabilities"'),
          ),
        ),
      );
      await pumpEventQueue();
      expect(messages, isEmpty);

      await expectLater(
        ToolExtensionEntryPoint.run(receivePort.sendPort, <ToolExtensionService>[
          _DummyService('extension', 'shutdown'),
        ]),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('Reserved RPC method registered: "extension.shutdown"'),
          ),
        ),
      );
      await pumpEventQueue();
      expect(messages, isEmpty);
    });

    test('ToolExtensionEntryPoint.run validates SendPort message', () async {
      await expectLater(
        ToolExtensionEntryPoint.run('not-a-send-port', <ToolExtensionService>[]),
        throwsArgumentError,
      );
    });

    test('ExtensionConnection.spawn completes handshake and matches expectedConfig', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _singleServiceEntryPoint,
        expectedConfig: ExtensionPackageConfig(
          name: 'test_extension',
          hostPlatforms: const <String>{'linux', 'macos'},
          services: const <String>{'test'},
        ),
        logger: logger,
      );
      addTearDown(connection.dispose);

      expect(connection.extensionName, 'test_extension');
      expect(connection.capabilities.services, const <String>['test']);
      expect(connection.capabilities.supportedPlatforms, const <String>{'linux', 'macos'});
    });

    test('ExtensionConnection.spawn throws StateError when expectedConfig does not match capabilities', () async {
      final logger = BufferLogger.test();
      await expectLater(
        ExtensionConnection.spawn(
          _dummyExtensionEntryPoint,
          expectedConfig: ExtensionPackageConfig(
            name: 'test_extension',
            hostPlatforms: const <String>{'linux'},
            services: const <String>{'diagnostics'},
          ),
          logger: logger,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains(
              'capabilities mismatch: extension/flutter_tools/config.yaml declares services',
            ),
          ),
        ),
      );

      await expectLater(
        ExtensionConnection.spawn(
          _singleServiceEntryPoint,
          expectedConfig: ExtensionPackageConfig(
            name: 'test_extension',
            hostPlatforms: const <String>{'linux', 'macos'},
            services: const <String>{'other'},
          ),
          logger: logger,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains(
              'capabilities mismatch: extension/flutter_tools/config.yaml declares services',
            ),
          ),
        ),
      );

      await expectLater(
        ExtensionConnection.spawn(
          _singleServiceEntryPoint,
          expectedConfig: ExtensionPackageConfig(
            name: 'test_extension',
            hostPlatforms: const <String>{'linux', 'macos'},
          ),
          logger: logger,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains(
              'capabilities mismatch: extension/flutter_tools/config.yaml declares services',
            ),
          ),
        ),
      );

      await expectLater(
        ExtensionConnection.spawn(
          _singleServiceEntryPoint,
          expectedConfig: ExtensionPackageConfig(
            name: 'test_extension',
            hostPlatforms: const <String>{'linux', 'windows'},
            services: const <String>{'test'},
          ),
          logger: logger,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains(
              'capabilities mismatch: extension/flutter_tools/config.yaml declares host_platforms',
            ),
          ),
        ),
      );

      await expectLater(
        ExtensionConnection.spawn(
          _singleServiceEntryPoint,
          expectedConfig: ExtensionPackageConfig(
            name: 'test_extension',
            hostPlatforms: const <String>{'linux'},
            services: const <String>{'test'},
          ),
          logger: logger,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains(
              'capabilities mismatch: extension/flutter_tools/config.yaml declares host_platforms',
            ),
          ),
        ),
      );
    });

    test('ToolExtensionService.sendNotification throws StateError before peer attachment', () {
      final service = _DummyService('test', 'ping');
      expect(
        () => service.sendNotification('test.event', const <String, Object?>{}),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('is not attached to an active peer'),
          ),
        ),
      );
    });

    test('sendNotification and onNotification deliver notifications round-trip', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _notificationExtensionEntryPoint,
        logger: logger,
      );
      addTearDown(connection.dispose);

      final receivedEvents = <Map<String, Object?>>[];
      final StreamSubscription<Map<String, Object?>> subscription = connection
          .onNotification('notify.customEvent')
          .listen(receivedEvents.add);
      addTearDown(subscription.cancel);

      final Object? response = await connection.sendRequest(
        'notify.emitCustom',
        params: const <String, Object?>{'payload': 'hello-host'},
      );
      expect(response, 'emitted');

      await pumpEventQueue();
      expect(receivedEvents, <Map<String, Object?>>[
        const <String, Object?>{'payload': 'hello-host'},
      ]);
    });

    test('onNotification supports multiple listeners on broadcast stream', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _notificationExtensionEntryPoint,
        logger: logger,
      );
      addTearDown(connection.dispose);

      final listener1Events = <Map<String, Object?>>[];
      final listener2Events = <Map<String, Object?>>[];

      final Stream<Map<String, Object?>> stream = connection.onNotification('notify.customEvent');
      final StreamSubscription<Map<String, Object?>> sub1 = stream.listen(listener1Events.add);
      final StreamSubscription<Map<String, Object?>> sub2 = stream.listen(listener2Events.add);
      addTearDown(sub1.cancel);
      addTearDown(sub2.cancel);

      await connection.sendRequest(
        'notify.emitCustom',
        params: const <String, Object?>{'payload': 'broadcast'},
      );

      await pumpEventQueue();
      expect(listener1Events, <Map<String, Object?>>[
        const <String, Object?>{'payload': 'broadcast'},
      ]);
      expect(listener2Events, <Map<String, Object?>>[
        const <String, Object?>{'payload': 'broadcast'},
      ]);
    });

    test('onNotification throws StateError after dispose', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _dummyExtensionEntryPoint,
        logger: logger,
      );
      await connection.dispose();

      expect(
        () => connection.onNotification('notify.customEvent'),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('ExtensionConnection has been disposed.'),
          ),
        ),
      );
    });

    test('sendRequest with timeout: null completes with ExtensionCrashException when isolate exits unexpectedly', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _exitingExtensionEntryPoint,
        extensionName: 'exiting_ext',
        logger: logger,
      );
      addTearDown(connection.dispose);

      final Stream<Map<String, Object?>> notificationStream = connection.onNotification(
        'notify.customEvent',
      );
      final Future<void> streamDone = expectLater(notificationStream, emitsDone);

      await expectLater(
        connection.sendRequest('exit.triggerExit', timeout: null),
        throwsA(
          isA<ExtensionCrashException>()
              .having(
                (ExtensionCrashException e) => e.extensionName,
                'extensionName',
                'exiting_ext',
              )
              .having((ExtensionCrashException e) => e.method, 'method', 'exit.triggerExit')
              .having(
                (ExtensionCrashException e) => e.message,
                'message',
                contains('The client closed with pending request "exit.triggerExit"'),
              )
              .having(
                (ExtensionCrashException e) => e.toString(),
                'toString',
                contains('(package:exiting_ext)'),
              ),
        ),
      );
      await streamDone;

      // Subsequent RPCs on a connection whose isolate exited unexpectedly also
      // surface ExtensionCrashException rather than a generic StateError.
      await expectLater(
        connection.sendRequest('exit.afterExit'),
        throwsA(
          isA<ExtensionCrashException>()
              .having(
                (ExtensionCrashException e) => e.extensionName,
                'extensionName',
                'exiting_ext',
              )
              .having((ExtensionCrashException e) => e.method, 'method', 'exit.afterExit'),
        ),
      );
    });

    test('sendRequest with timeout: null completes with ExtensionCrashException when isolate throws unhandled async error', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _asyncErrorExtensionEntryPoint,
        extensionName: 'async_error_ext',
        logger: logger,
      );
      addTearDown(connection.dispose);

      await expectLater(
        connection.sendRequest('error.triggerUnhandledError', timeout: null),
        throwsA(
          isA<ExtensionCrashException>()
              .having(
                (ExtensionCrashException e) => e.extensionName,
                'extensionName',
                'async_error_ext',
              )
              .having(
                (ExtensionCrashException e) => e.method,
                'method',
                'error.triggerUnhandledError',
              )
              .having(
                (ExtensionCrashException e) => e.toString(),
                'toString',
                contains('(package:async_error_ext)'),
              ),
        ),
      );
      expect(logger.errorText, contains('Simulated unhandled async error'));
    });

    group('protocol hardening and bidirectional RPC', () {
      late BufferLogger logger;
      late ExtensionConnection connection;

      setUp(() async {
        logger = BufferLogger.test();
        connection = await ExtensionConnection.spawn(_protocolHardeningEntryPoint, logger: logger);
      });

      tearDown(() => connection.dispose());

      test('serializes ToolExtensionException.data and strips json_rpc_2 request entry', () async {
        await expectLater(
          connection.sendRequest('hardening.throwUserError'),
          throwsA(
            isA<ToolExtensionException>()
                .having(
                  (ToolExtensionException e) => e.message,
                  'message',
                  'Missing custom SDK at /opt/custom_sdk',
                )
                .having(
                  (ToolExtensionException e) => e.code,
                  'code',
                  ToolExtensionException.domainErrorCode,
                )
                .having((ToolExtensionException e) => e.data, 'data', const <String, Object?>{
                  'sdkPath': '/opt/custom_sdk',
                }),
          ),
        );

        await expectLater(
          connection.sendRequest('hardening.throwUserErrorWithoutData'),
          throwsA(
            isA<ToolExtensionException>()
                .having(
                  (ToolExtensionException e) => e.code,
                  'code',
                  ToolExtensionException.domainErrorCode,
                )
                .having((ToolExtensionException e) => e.data, 'data', isNull),
          ),
        );
      });

      test('maps UnsupportedError to -32002 and keeps UnimplementedError as -32000', () async {
        await expectLater(
          connection.sendRequest('hardening.throwUnsupportedCapability'),
          throwsA(
            isA<ToolExtensionException>()
                .having(
                  (ToolExtensionException e) => e.message,
                  'message',
                  'Screen recording is not supported.',
                )
                .having(
                  (ToolExtensionException e) => e.code,
                  'code',
                  ToolExtensionException.unsupportedCapabilityErrorCode,
                )
                .having((ToolExtensionException e) => e.data, 'data', isNull),
          ),
        );

        await expectLater(
          connection.sendRequest('hardening.throwUnimplementedError'),
          throwsA(
            isA<ExtensionCrashException>()
                .having(
                  (ExtensionCrashException e) => e.method,
                  'method',
                  'hardening.throwUnimplementedError',
                )
                .having(
                  (ExtensionCrashException e) => e.message,
                  'message',
                  contains('Not implemented yet'),
                ),
          ),
        );
      });

      test('IOOverrides exit guard intercepts exit() inside RPC handler', () async {
        await expectLater(
          connection.sendRequest('hardening.callProcessExit'),
          throwsA(
            isA<ExtensionCrashException>()
                .having(
                  (ExtensionCrashException e) => e.method,
                  'method',
                  'hardening.callProcessExit',
                )
                .having(
                  (ExtensionCrashException e) => e.message,
                  'message',
                  contains(
                    'Bad state: Tool extensions must not call exit(42); '
                    'throw ToolExtensionException instead.',
                  ),
                ),
          ),
        );
      });

      test(
        'bidirectional host RPC round-trips responses and propagates ToolExtensionException',
        () async {
          connection
            ..registerRequestHandler('host.echo', (Map<String, Object?> params) {
              return <String, Object?>{'echoed': params['value']};
            })
            ..registerRequestHandler('host.fail', (Map<String, Object?> _) {
              throw const ToolExtensionException(
                'Interactive prompt unavailable in machine mode.',
                code: ToolExtensionException.unsupportedCapabilityErrorCode,
                data: <String, Object?>{'mode': 'machine'},
              );
            })
            ..registerRequestHandler('host.crash', (Map<String, Object?> _) {
              throw StateError('Simulated host handler failure');
            });

          final Object? response = await connection.sendRequest(
            'hardening.invokeHostRpc',
            params: const <String, Object?>{
              'method': 'host.echo',
              'params': <String, Object?>{'value': 'hello'},
            },
          );
          expect(response, const <String, Object?>{'echoed': 'hello'});

          final Object? caughtResult = await connection.sendRequest(
            'hardening.invokeHostRpcCatching',
            params: const <String, Object?>{'method': 'host.fail'},
          );
          expect(caughtResult, const <String, Object?>{
            'caught': true,
            'code': ToolExtensionException.unsupportedCapabilityErrorCode,
            'message': 'Interactive prompt unavailable in machine mode.',
            'data': <String, Object?>{'mode': 'machine'},
          });

          await expectLater(
            connection.sendRequest(
              'hardening.invokeHostRpc',
              params: const <String, Object?>{'method': 'host.fail'},
            ),
            throwsA(
              isA<ToolExtensionException>()
                  .having(
                    (ToolExtensionException e) => e.message,
                    'message',
                    'Interactive prompt unavailable in machine mode.',
                  )
                  .having(
                    (ToolExtensionException e) => e.code,
                    'code',
                    ToolExtensionException.unsupportedCapabilityErrorCode,
                  )
                  .having((ToolExtensionException e) => e.data, 'data', const <String, Object?>{
                    'mode': 'machine',
                  }),
            ),
          );

          await expectLater(
            connection.sendRequest(
              'hardening.invokeHostRpc',
              params: const <String, Object?>{'method': 'host.crash'},
            ),
            throwsA(
              isA<ExtensionCrashException>()
                  .having(
                    (ExtensionCrashException e) => e.method,
                    'method',
                    'hardening.invokeHostRpc',
                  )
                  .having(
                    (ExtensionCrashException e) => e.message,
                    'message',
                    contains('Simulated host handler failure'),
                  ),
            ),
          );
          expect(
            logger.traceText,
            contains(
              'ExtensionConnection host RPC handler "host.crash" failed: '
              'Bad state: Simulated host handler failure',
            ),
          );
          expect(logger.errorText, isEmpty);
        },
      );

      test('rejects non-Map<String, Object?> params with INVALID_PARAMS and survives non-String-key responses', () async {
        for (final invalidParams in const <Object>[
          <Object?>[1, 2],
          <Object?, Object?>{1: 'a'},
        ]) {
          await expectLater(
            connection.sendRequest('hardening.throwUserError', params: invalidParams),
            throwsA(
              isA<json_rpc.RpcException>().having(
                (json_rpc.RpcException e) => e.code,
                'code',
                error_code.INVALID_PARAMS,
              ),
            ),
          );
        }

        final Object? response = await connection.sendRequest('hardening.returnNonStringKeyMap');
        expect(response, const <Object?, Object?>{1: 'a', null: 'b'});
        expect(connection.isDisposed, isFalse);
        expect(logger.errorText, isEmpty);
      });
    });

    test('registerRequestHandler throws StateError after dispose', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _dummyExtensionEntryPoint,
        logger: logger,
      );
      await connection.dispose();

      expect(
        () => connection.registerRequestHandler('host.echo', (Map<String, Object?> _) => null),
        throwsStateError,
      );
    });

    test('ToolExtensionService.sendHostRequest throws StateError before peer attachment', () async {
      final service = _ProtocolHardeningService();

      await expectLater(
        service.invokeHostRequestUnattached(),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('not attached to an active peer'),
          ),
        ),
      );
    });

    test('IOOverrides exit guard intercepts exit() during service initialize without killing host process', () async {
      final logger = BufferLogger.test();
      await expectLater(
        ExtensionConnection.spawn(_exitInInitEntryPoint, logger: logger),
        throwsA(
          isA<ExtensionCrashException>().having(
            (ExtensionCrashException e) => e.message,
            'message',
            contains(
              'Tool extensions must not call exit(1); throw ToolExtensionException instead.',
            ),
          ),
        ),
      );
    });

    test('IOOverrides stdin override provides empty non-blocking stream and blocks terminal mode mutations', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _protocolHardeningEntryPoint,
        logger: logger,
      );
      addTearDown(connection.dispose);

      expect(await connection.sendRequest('hardening.inspectStdin'), const <String, Object?>{
        'echoMode': false,
        'echoNewlineMode': false,
        'hasTerminal': false,
        'isEmpty': true,
        'lineMode': true,
        'readByteSync': -1,
        'readLineSync': null,
        'supportsAnsiEscapes': false,
      });

      for (final mode in const <String>['echoMode', 'echoNewlineMode', 'lineMode']) {
        await expectLater(
          connection.sendRequest(
            'hardening.mutateStdinMode',
            params: <String, Object?>{'mode': mode},
          ),
          throwsA(
            isA<ExtensionCrashException>()
                .having(
                  (ExtensionCrashException e) => e.method,
                  'method',
                  'hardening.mutateStdinMode',
                )
                .having(
                  (ExtensionCrashException e) => e.message,
                  'message',
                  contains('Tool extensions must not modify stdin terminal settings'),
                ),
          ),
        );
      }
    });

    test(
      'IOOverrides Directory.current guard snapshots working directory and blocks mutation',
      () async {
        final logger = BufferLogger.test();
        final String hostCwdBefore = io.Directory.current.path;
        final ExtensionConnection connection = await ExtensionConnection.spawn(
          _cwdSnapshotEntryPoint,
          logger: logger,
        );
        addTearDown(connection.dispose);

        expect(await connection.sendRequest('hardening.getCurrentDir'), '/initial_cwd');

        await expectLater(
          connection.sendRequest('hardening.setCurrentDir'),
          throwsA(
            isA<ExtensionCrashException>()
                .having(
                  (ExtensionCrashException e) => e.method,
                  'method',
                  'hardening.setCurrentDir',
                )
                .having(
                  (ExtensionCrashException e) => e.message,
                  'message',
                  contains('Tool extensions must not modify Directory.current'),
                ),
          ),
        );
        expect(io.Directory.current.path, hostCwdBefore);
      },
    );

    test('extension.shutdown returns acknowledged response', () async {
      final receivePort = ReceivePort();
      final Isolate isolate = await Isolate.spawn(_dummyExtensionEntryPoint, receivePort.sendPort);
      final channel = IsolateChannel<Object?>.connectReceive(receivePort);
      final peer = json_rpc.Peer.withoutJson(channel);
      unawaited(peer.listen());
      addTearDown(() async {
        receivePort.close();
        await peer.close();
        isolate.kill(priority: Isolate.immediate);
      });

      final Object? response = await peer.sendRequest(ToolExtensionEntryPoint.shutdownMethod);
      expect(response, const <String, Object?>{'acknowledged': true});
    });

    test('ExtensionConnection.dispose sends extension.shutdown and isolates per-service shutdown failures', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _shutdownTrackingEntryPoint,
        logger: logger,
      );

      final shutdownServices = <String>[];
      final StreamSubscription<Map<String, Object?>> subscription = connection
          .onNotification('lifecycle.shutdown')
          .listen((Map<String, Object?> event) {
            if (event['service'] case final String serviceName) {
              shutdownServices.add(serviceName);
            }
          });
      addTearDown(subscription.cancel);

      await connection.dispose();
      expect(shutdownServices, unorderedEquals(const <String>['service_a', 'service_b']));
      expect(logger.traceText, isNot(contains('did not complete cleanly')));
    });

    test(
      'concurrent ExtensionConnection.dispose calls await in-flight shutdown before resolving',
      () async {
        final logger = BufferLogger.test();
        final gatePort = ReceivePort();
        addTearDown(gatePort.close);
        final SendPort gateSendPort = gatePort.sendPort;

        void gatedShutdownEntryPoint(SendPort sendPort) {
          unawaited(
            ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
              _ShutdownTrackingService('gated_service', gateSendPort: gateSendPort),
            ]),
          );
        }

        final ExtensionConnection connection = await ExtensionConnection.spawn(
          gatedShutdownEntryPoint,
          logger: logger,
        );

        final shutdownServices = <String>[];
        final StreamSubscription<Map<String, Object?>> subscription = connection
            .onNotification('lifecycle.shutdown')
            .listen((Map<String, Object?> event) {
              if (event['service'] case final String serviceName) {
                shutdownServices.add(serviceName);
              }
            });
        addTearDown(subscription.cancel);

        final Future<void> firstDispose = connection.dispose();
        expect(connection.isDisposed, isTrue);

        final releaseSendPort = await gatePort.first as SendPort;
        var secondDisposeCompleted = false;
        final Future<void> secondDispose = connection.dispose().then((_) {
          secondDisposeCompleted = true;
        });

        await pumpEventQueue();
        expect(secondDisposeCompleted, isFalse);

        releaseSendPort.send(null);
        await Future.wait(<Future<void>>[firstDispose, secondDispose]);
        expect(secondDisposeCompleted, isTrue);
        expect(shutdownServices, const <String>['gated_service']);
      },
    );

    test('routes extension.log notifications for all levels to host Logger', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _logExtensionEntryPoint,
        logger: logger,
      );
      addTearDown(connection.dispose);

      expect(await connection.sendRequest('log_test.emitAll'), 'ok');
      await pumpEventQueue();

      expect(logger.statusText, contains('[log_ext] info message'));
      expect(logger.warningText, contains('[log_ext] warning message'));
      expect(logger.errorText, contains('[log_ext] error message'));
      expect(logger.traceText, contains('[log_ext] trace message'));
    });

    test('ToolExtensionService.log populates default UTC timestamp and normalizes explicit timestamps to UTC', () async {
      final receivePort = ReceivePort();
      addTearDown(receivePort.close);
      final Isolate isolate = await Isolate.spawn(_logExtensionEntryPoint, receivePort.sendPort);
      addTearDown(() => isolate.kill(priority: Isolate.immediate));

      final hostPeer = json_rpc.Peer.withoutJson(
        IsolateChannel<Object?>.connectReceive(receivePort),
      );
      addTearDown(hostPeer.close);
      final notifications = <Map<String, Object?>>[];
      hostPeer.registerMethod(ToolExtensionEntryPoint.logNotificationMethod, (
        json_rpc.Parameters params,
      ) {
        if (params.value case final Map<String, Object?> payload) {
          notifications.add(payload);
        }
      });
      unawaited(hostPeer.listen());

      final DateTime before = DateTime.now().toUtc();
      expect(await hostPeer.sendRequest('log_test.emitAll'), 'ok');
      expect(await hostPeer.sendRequest('log_test.emitExplicitTimestamp'), 'ok');
      await pumpEventQueue();
      final DateTime after = DateTime.now().toUtc();

      expect(notifications, hasLength(5));
      for (final Map<String, Object?> payload in notifications.take(4)) {
        expect(payload[ExtensionLogMessage.timestampKey], allOf(isA<String>(), endsWith('Z')));
        final parsed = ExtensionLogMessage.fromJson(payload);
        expect(parsed.timestamp, isNotNull);
        expect(parsed.timestamp!.isUtc, isTrue);
        expect(parsed.timestamp!.isBefore(before), isFalse);
        expect(parsed.timestamp!.isAfter(after), isFalse);
      }

      expect(
        notifications.last[ExtensionLogMessage.timestampKey],
        DateTime(2026, 11, 18, 12, 30).toUtc().toIso8601String(),
      );

      await hostPeer.sendRequest(ToolExtensionEntryPoint.shutdownMethod);
    });

    test(
      'strips ANSI SGR escape sequences from extension.log when !logger.supportsColor',
      () async {
        final logger = BufferLogger.test();
        expect(logger.supportsColor, isFalse);
        final ExtensionConnection connection = await ExtensionConnection.spawn(
          _logExtensionEntryPoint,
          logger: logger,
        );
        addTearDown(connection.dispose);

        expect(await connection.sendRequest('log_test.emitAnsi'), 'ok');
        await pumpEventQueue();

        expect(logger.statusText, '[log_ext] Green unclosed\n');
        expect(logger.warningText, '[log_ext] Bold yellow warning\n');
        expect(logger.traceText, contains('[log_ext] Plain trace\n'));
      },
    );

    test(
      'appends trailing ANSI reset on color terminals when extension.log contains ANSI sequences',
      () async {
        final logger = BufferLogger.test(terminal: Terminal.test(supportsColor: true));
        expect(logger.supportsColor, isTrue);
        final ExtensionConnection connection = await ExtensionConnection.spawn(
          _logExtensionEntryPoint,
          logger: logger,
        );
        addTearDown(connection.dispose);

        expect(await connection.sendRequest('log_test.emitAnsi'), 'ok');
        await pumpEventQueue();

        expect(logger.statusText, '[log_ext] \u001B[32mGreen unclosed${AnsiTerminal.resetAll}\n');
        expect(
          logger.warningText,
          '[log_ext] \u001B[1;33mBold yellow\u001B[m warning${AnsiTerminal.resetAll}\n',
        );
        expect(logger.traceText, contains('[log_ext] Plain trace\n'));
        expect(logger.traceText, isNot(contains('[log_ext] Plain trace${AnsiTerminal.resetAll}')));
      },
    );

    test('buffers logs emitted during ToolExtensionService.initialize and prefixes with resolved extensionName', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _logInInitExtensionEntryPoint,
        logger: logger,
      );
      addTearDown(connection.dispose);

      expect(connection.extensionName, 'init_log_ext');
      expect(await connection.sendRequest('log_init.emitAfterInit'), 'ok');
      await pumpEventQueue();

      expect(logger.statusText, '[init_log_ext] init first\n[init_log_ext] post-handshake\n');
      expect(logger.warningText, '[init_log_ext] init second\n');
      expect(logger.statusText, isNot(contains(ExtensionConnection.defaultExtensionName)));
      expect(logger.warningText, isNot(contains(ExtensionConnection.defaultExtensionName)));
    });

    test(
      'strips non-SGR CSI, OSC, and C0 control sequences while preserving tabs and newlines',
      () async {
        final noColorLogger = BufferLogger.test();
        final ExtensionConnection noColorConnection = await ExtensionConnection.spawn(
          _logExtensionEntryPoint,
          logger: noColorLogger,
        );
        addTearDown(noColorConnection.dispose);

        expect(await noColorConnection.sendRequest('log_test.emitControlSequences'), 'ok');
        await pumpEventQueue();

        expect(noColorLogger.statusText, '[log_ext] Cleared\tindented\nnext line\n');
        expect(noColorLogger.warningText, '[log_ext] Docs\n');
        expect(noColorLogger.errorText, '[log_ext] Green cleared\n');

        final colorLogger = BufferLogger.test(terminal: Terminal.test(supportsColor: true));
        final ExtensionConnection colorConnection = await ExtensionConnection.spawn(
          _logExtensionEntryPoint,
          logger: colorLogger,
        );
        addTearDown(colorConnection.dispose);

        expect(await colorConnection.sendRequest('log_test.emitControlSequences'), 'ok');
        await pumpEventQueue();

        expect(colorLogger.statusText, '[log_ext] Cleared\tindented\nnext line\n');
        expect(colorLogger.warningText, '[log_ext] Docs\n');
        expect(
          colorLogger.errorText,
          '[log_ext] \u001B[32mGreen cleared${AnsiTerminal.resetAll}\n',
        );
      },
    );

    test('logs warning on malformed extension.log notification', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _logExtensionEntryPoint,
        logger: logger,
      );
      addTearDown(connection.dispose);

      expect(await connection.sendRequest('log_test.emitMalformed'), 'ok');
      await pumpEventQueue();

      expect(
        logger.warningText,
        contains('Extension "log_ext" sent malformed "extension.log" notification'),
      );
    });

    test('rejects registering reserved extension.log RPC method', () async {
      final logger = BufferLogger.test();
      await expectLater(
        ExtensionConnection.spawn(_reservedLogMethodEntryPoint, logger: logger),
        throwsA(
          isA<ExtensionCrashException>().having(
            (ExtensionCrashException e) => e.message,
            'message',
            contains('Reserved RPC method registered: "extension.log"'),
          ),
        ),
      );
    });

    test('onNotification throws ArgumentError for extension.log', () async {
      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        _dummyExtensionEntryPoint,
        logger: logger,
      );
      addTearDown(connection.dispose);

      expect(
        () => connection.onNotification(ToolExtensionEntryPoint.logNotificationMethod),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('ProjectExtensionFinder', () {
    test('returns empty list before package_config.json creation and succeeds after', () async {
      final fs = MemoryFileSystem.test();
      final Directory projectDir = fs.directory('/workspace/app')..createSync(recursive: true);
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: app
dev_dependencies:
  my_ext:
    path: ../my_ext
''');
      _writeExtensionPackage(fs.directory('/workspace/my_ext'));

      final finder = ProjectExtensionFinder(fileSystem: fs, logger: BufferLogger.test());
      expect(await finder.findProjectExtensions(startDirectory: projectDir), isEmpty);

      _writePackageConfig(projectDir, const <String, String>{
        'app': '../',
        'my_ext': '../../my_ext',
      });

      final List<DiscoveredProjectExtension> afterPubGet = await finder.findProjectExtensions(
        startDirectory: projectDir,
      );
      expect(afterPubGet, hasLength(1));
      final DiscoveredProjectExtension ext = afterPubGet.single;
      expect(ext.name, 'my_ext');
      expect(
        ext.entrypointUri,
        fs.file('/workspace/my_ext/extension/flutter_tools/extension.dart').uri,
      );
      expect(ext.rootUri, fs.directory('/workspace/my_ext').uri);
      expect(ext.packageUri, fs.directory('/workspace/my_ext/lib').uri);
      expect(ext.workspaceRootUri, fs.directory('/workspace/app').uri);
      expect(ext, _discoveredExtension(fs));
      expect(ext.hashCode, _discoveredExtension(fs).hashCode);
      expect(
        ext.toString(),
        allOf(
          contains('name: my_ext'),
          contains('rootUri: file:///workspace/my_ext/'),
          contains('packageUri: file:///workspace/my_ext/lib/'),
          contains(
            'entrypointUri: file:///workspace/my_ext/extension/flutter_tools/extension.dart',
          ),
          contains('packageConfigUri: file:///workspace/app/.dart_tool/package_config.json'),
          contains('workspaceRootUri: file:///workspace/app/'),
        ),
      );
    });

    test('filters out transitive extensions without stating them and ignores packages without extension/flutter_tools/extension.dart', () async {
      var transitiveStatted = false;
      final fs = MemoryFileSystem.test(
        opHandle: (String context, FileSystemOp operation) {
          if (context.contains('transitive_ext/extension') && operation == FileSystemOp.exists) {
            transitiveStatted = true;
          }
        },
      );
      final logger = BufferLogger.test();
      final Directory projectDir = fs.directory('/workspace/app')..createSync(recursive: true);
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: app
dependencies:
  direct_ext: ^1.0.0
  regular_pkg: ^1.0.0
''');
      _writeExtensionPackage(fs.directory('/workspace/direct_ext'));
      _writeExtensionPackage(fs.directory('/workspace/transitive_ext'));
      fs.directory('/workspace/regular_pkg/lib').createSync(recursive: true);
      _writePackageConfig(projectDir, const <String, String>{
        'app': '../',
        'direct_ext': '../../direct_ext',
        'regular_pkg': '../../regular_pkg',
        'transitive_ext': '../../transitive_ext',
      });

      final finder = ProjectExtensionFinder(fileSystem: fs, logger: logger);
      final List<DiscoveredProjectExtension> discovered = await finder.findProjectExtensions(
        startDirectory: projectDir,
      );
      expect(discovered.map((DiscoveredProjectExtension e) => e.name), const <String>[
        'direct_ext',
      ]);
      expect(transitiveStatted, isFalse);
      expect(logger.warningText, isEmpty);
    });

    test('handles malformed or unreadable pubspec.yaml without throwing ToolExit under ErrorHandlingFileSystem', () async {
      var failRead = false;
      final delegateFs = MemoryFileSystem.test(
        opHandle: (String context, FileSystemOp operation) {
          if (failRead && context.endsWith('pubspec.yaml') && operation == FileSystemOp.read) {
            throw const FileSystemException(
              'Permission denied',
              '/workspace/app/pubspec.yaml',
              OSError('Permission denied', 13),
            );
          }
        },
      );
      final fs = ErrorHandlingFileSystem(delegate: delegateFs, platform: FakePlatform());
      final logger = BufferLogger.test();
      final Directory projectDir = fs.directory('/workspace/app')..createSync(recursive: true);
      projectDir.childFile('pubspec.yaml').writeAsStringSync('dependencies: [unclosed');
      _writePackageConfig(projectDir, const <String, String>{'app': '../'});

      final finder = ProjectExtensionFinder(fileSystem: fs, logger: logger);
      expect(await finder.findProjectExtensions(startDirectory: projectDir), isEmpty);
      expect(logger.traceText, contains('failed to parse "/workspace/app/pubspec.yaml"'));

      for (final invalidManifest in const <String>[
        'Not a map',
        'name: app\nflutter: invalid_scalar\n',
      ]) {
        logger.clear();
        projectDir.childFile('pubspec.yaml').writeAsStringSync(invalidManifest);
        expect(await finder.findProjectExtensions(startDirectory: projectDir), isEmpty);
        expect(logger.traceText, contains('invalid manifest "/workspace/app/pubspec.yaml":'));
        expect(logger.errorText, isEmpty);
        expect(logger.warningText, isEmpty);
        expect(logger.statusText, isEmpty);
      }

      failRead = true;
      expect(await finder.findProjectExtensions(startDirectory: projectDir), isEmpty);
      expect(logger.traceText, contains('failed to read "/workspace/app/pubspec.yaml"'));
    });

    test('unions direct dependencies from Pub workspace root and member pubspec.yaml', () async {
      final fs = MemoryFileSystem.test();
      final Directory workspaceRoot = fs.directory('/workspace')..createSync(recursive: true);
      workspaceRoot.childFile('pubspec.yaml').writeAsStringSync('''
name: my_workspace
workspace:
  - packages/app
dev_dependencies:
  workspace_ext:
    path: packages/workspace_ext
''');
      final Directory appDir = workspaceRoot.childDirectory('packages').childDirectory('app')
        ..createSync(recursive: true);
      appDir.childFile('pubspec.yaml').writeAsStringSync('''
name: app
resolution: workspace
dependencies:
  member_ext:
    path: ../member_ext
''');
      _writeExtensionPackage(
        workspaceRoot.childDirectory('packages').childDirectory('workspace_ext'),
      );
      _writeExtensionPackage(workspaceRoot.childDirectory('packages').childDirectory('member_ext'));
      _writePackageConfig(workspaceRoot, const <String, String>{
        'app': '../packages/app',
        'member_ext': '../packages/member_ext',
        'workspace_ext': '../packages/workspace_ext',
      });

      final finder = ProjectExtensionFinder(fileSystem: fs, logger: BufferLogger.test());
      final List<DiscoveredProjectExtension> discovered = await finder.findProjectExtensions(
        startDirectory: appDir,
      );
      expect(discovered.map((DiscoveredProjectExtension e) => e.name), const <String>[
        'member_ext',
        'workspace_ext',
      ]);
      for (final ext in discovered) {
        expect(ext.workspaceRootUri, workspaceRoot.uri);
      }
    });

    for (final (FileSystemStyle style, String osName) in const <(FileSystemStyle, String)>[
      (FileSystemStyle.posix, 'linux'),
      (FileSystemStyle.windows, 'windows'),
    ]) {
      test(
        'unions workspace member dependencies at Pub workspace root when includeWorkspaceMembers is true and sorts deterministically ($osName)',
        () async {
          final delegateFs = MemoryFileSystem.test(style: style);
          final fs = ErrorHandlingFileSystem(
            delegate: delegateFs,
            platform: FakePlatform(operatingSystem: osName),
          );
          final Directory workspaceRoot = fs.directory(
            fs.path.join(fs.currentDirectory.path, 'workspace'),
          )..createSync(recursive: true);
          workspaceRoot.childFile('pubspec.yaml').writeAsStringSync('''
name: my_workspace
workspace:
  - packages/member_a
  - packages/grouped/*
dev_dependencies:
  root_ext:
    path: ext/root_ext
''');

          final Directory memberADir =
              workspaceRoot.childDirectory('packages').childDirectory('member_a')
                ..createSync(recursive: true);
          memberADir.childFile('pubspec.yaml').writeAsStringSync('''
name: member_a
resolution: workspace
workspace:
  - nested_member
dependencies:
  alpha_ext:
    path: ../../ext/alpha_ext
''');

          final Directory nestedMemberDir = memberADir.childDirectory('nested_member')
            ..createSync(recursive: true);
          nestedMemberDir.childFile('pubspec.yaml').writeAsStringSync('''
name: nested_member
resolution: workspace
dev_dependencies:
  nested_ext:
    path: ../../../ext/nested_ext
''');

          final Directory groupedDir = workspaceRoot
              .childDirectory('packages')
              .childDirectory('grouped');
          final Directory memberBDir = groupedDir.childDirectory('member_b')
            ..createSync(recursive: true);
          memberBDir.childFile('pubspec.yaml').writeAsStringSync('''
name: member_b
resolution: workspace
dev_dependencies:
  zeta_ext:
    path: ../../../ext/zeta_ext
''');

          // Malformed member pubspec is logged at trace level without failing discovery.
          final Directory brokenMemberDir = groupedDir.childDirectory('broken_member')
            ..createSync(recursive: true);
          brokenMemberDir.childFile('pubspec.yaml').writeAsStringSync('dependencies: [unclosed');

          final extPaths = <String, String>{};
          for (final extName in const <String>[
            'zeta_ext',
            'root_ext',
            'nested_ext',
            'alpha_ext',
            'transitive_ext',
          ]) {
            final Directory extDir = workspaceRoot.childDirectory('ext').childDirectory(extName);
            _writeExtensionPackage(extDir);
            extPaths[extName] = extDir.path;
          }
          _writePackageConfig(workspaceRoot, extPaths);

          final logger = BufferLogger.test();
          final finder = ProjectExtensionFinder(fileSystem: fs, logger: logger);

          // 1. Default `includeWorkspaceMembers: false` at workspace root returns only root deps.
          final List<DiscoveredProjectExtension> rootOnly = await finder.findProjectExtensions(
            startDirectory: workspaceRoot,
          );
          expect(rootOnly.map((DiscoveredProjectExtension e) => e.name), const <String>[
            'root_ext',
          ]);

          // 2. `includeWorkspaceMembers: true` at workspace root unions members and sorts by name.
          final List<DiscoveredProjectExtension> withMembers = await finder.findProjectExtensions(
            includeWorkspaceMembers: true,
            startDirectory: workspaceRoot,
          );
          expect(withMembers.map((DiscoveredProjectExtension e) => e.name), const <String>[
            'alpha_ext',
            'nested_ext',
            'root_ext',
            'zeta_ext',
          ]);
          expect(logger.traceText, contains('failed to parse'));

          // 3. Inside a workspace member, `includeWorkspaceMembers: true` still isolates siblings.
          final List<DiscoveredProjectExtension> fromMember = await finder.findProjectExtensions(
            includeWorkspaceMembers: true,
            startDirectory: memberADir,
          );
          expect(fromMember.map((DiscoveredProjectExtension e) => e.name), const <String>[
            'alpha_ext',
            'root_ext',
          ]);
        },
      );
    }

    test('discovers extensions and enforces symlink containment under ErrorHandlingFileSystem on LocalFileSystem', () async {
      final localFs = LocalFileSystem.test(signals: LocalSignals.instance);
      addTearDown(localFs.dispose);
      final fs = ErrorHandlingFileSystem(delegate: localFs, platform: FakePlatform());
      final Directory tempDir = fs.systemTempDirectory.createTempSync('ext_finder_local.');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final logger = BufferLogger.test();
      final Directory projectDir = tempDir.childDirectory('app')..createSync(recursive: true);
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: app
dependencies:
  valid_ext:
    path: ../valid_ext
  internal_symlink_ext:
    path: ../internal_symlink_ext
  escaped_file_ext:
    path: ../escaped_file_ext
  escaped_dir_ext:
    path: ../escaped_dir_ext
  broken_symlink_ext:
    path: ../broken_symlink_ext
''');

      // 1. Standard valid extension.
      _writeExtensionPackage(tempDir.childDirectory('valid_ext'));

      // 2. Symlink resolving inside <pkgRoot>.
      final Directory internalSymlinkExtDir = tempDir.childDirectory('internal_symlink_ext');
      final File internalTarget =
          internalSymlinkExtDir.childDirectory('src').childFile('real_entrypoint.dart')
            ..createSync(recursive: true)
            ..writeAsStringSync('void main(List<String> args, Object? message) {}');
      internalSymlinkExtDir
          .childDirectory('extension')
          .childDirectory('flutter_tools')
          .childLink('extension.dart')
          .createSync(internalTarget.path, recursive: true);

      // 3. File symlink resolving outside <pkgRoot>.
      final File outsideFile = tempDir.childDirectory('outside').childFile('escaped.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main(List<String> args, Object? message) {}');
      tempDir
          .childDirectory('escaped_file_ext')
          .childDirectory('extension')
          .childDirectory('flutter_tools')
          .childLink('extension.dart')
          .createSync(outsideFile.path, recursive: true);

      // 4. Directory symlink resolving outside <pkgRoot>.
      final Directory outsideExtDir =
          tempDir.childDirectory('outside_dir').childDirectory('flutter_tools')
            ..createSync(recursive: true);
      outsideExtDir
          .childFile('extension.dart')
          .writeAsStringSync('void main(List<String> args, Object? message) {}');
      tempDir
          .childDirectory('escaped_dir_ext')
          .childLink('extension')
          .createSync(outsideExtDir.parent.path, recursive: true);

      // 5. Broken symlink at extension/flutter_tools/extension.dart.
      final Link brokenSymlinkEntrypoint =
          tempDir
              .childDirectory('broken_symlink_ext')
              .childDirectory('extension')
              .childDirectory('flutter_tools')
              .childLink('extension.dart')
            ..createSync(tempDir.childFile('nonexistent_target.dart').path, recursive: true);

      // 6. Transitive extension package.
      _writeExtensionPackage(tempDir.childDirectory('transitive_ext'));

      _writePackageConfig(projectDir, const <String, String>{
        'app': '../',
        'valid_ext': '../../valid_ext',
        'internal_symlink_ext': '../../internal_symlink_ext',
        'escaped_file_ext': '../../escaped_file_ext',
        'escaped_dir_ext': '../../escaped_dir_ext',
        'broken_symlink_ext': '../../broken_symlink_ext',
        'transitive_ext': '../../transitive_ext',
      });

      final finder = ProjectExtensionFinder(fileSystem: fs, logger: logger);
      final List<DiscoveredProjectExtension> discovered = await finder.findProjectExtensions(
        startDirectory: projectDir,
      );
      expect(discovered.map((DiscoveredProjectExtension e) => e.name), const <String>[
        'internal_symlink_ext',
        'valid_ext',
      ]);
      expect(
        logger.warningText,
        contains(
          'Skipping extension "escaped_file_ext": entrypoint '
          '"${tempDir.childDirectory('escaped_file_ext').childDirectory('extension').childDirectory('flutter_tools').childFile('extension.dart').path}" '
          'resolves outside package root',
        ),
      );
      expect(
        logger.warningText,
        contains(
          'Skipping extension "escaped_dir_ext": entrypoint '
          '"${tempDir.childDirectory('escaped_dir_ext').childDirectory('extension').childDirectory('flutter_tools').childFile('extension.dart').path}" '
          'resolves outside package root',
        ),
      );
      expect(logger.warningText, isNot(contains('broken_symlink_ext')));
      expect(
        logger.traceText,
        contains(
          'ProjectExtensionFinder: no entrypoint at '
          '"${brokenSymlinkEntrypoint.path}" for "broken_symlink_ext".',
        ),
      );
    });
  });

  group('ExtensionKernelCompiler', () {
    test('compiles extension to workspace-local .dill and invalidates via depfile or empty .dill', () async {
      final fs = MemoryFileSystem.test();
      _writePackageConfig(fs.directory('/workspace/app')).setLastModifiedSync(DateTime.utc(2026));

      final Directory extDir = fs.directory('/workspace/my_ext');
      _writeExtensionPackage(extDir);
      final File entrypointFile =
          extDir
              .childDirectory('extension')
              .childDirectory('flutter_tools')
              .childFile('extension.dart')
            ..setLastModifiedSync(DateTime.utc(2026));
      final File helperFile = extDir.childDirectory('lib').childFile('helper.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('const int version = 1;')
        ..setLastModifiedSync(DateTime.utc(2026));

      const expectedDillPath =
          '/workspace/app/.dart_tool/flutter_tools/extensions/my_ext/extension.dill';
      final processManager = FakeProcessManager.list(<FakeCommand>[
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          modified: DateTime.utc(2026, 1, 1, 1),
          depfileContent: '$expectedDillPath.tmp: ${entrypointFile.path} ${helperFile.path}\n',
        ),
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          bytes: const <int>[4, 5, 6],
          modified: DateTime.utc(2026, 1, 1, 3),
        ),
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          bytes: const <int>[7, 8, 9],
          modified: DateTime.utc(2026, 1, 1, 5),
        ),
      ]);

      final ExtensionKernelCompiler compiler = _createCompiler(fs, processManager: processManager);
      final DiscoveredProjectExtension extension = _discoveredExtension(fs);

      // Hosted packages in PUB_CACHE also cache in the workspace-local .dart_tool directory.
      final DiscoveredProjectExtension hostedExtension = _discoveredExtension(
        fs,
        name: 'hosted_ext',
        rootPath: '/pub-cache/hosted/pub.dev/hosted_ext-1.2.3',
      );
      expect(
        compiler.resolveDillFile(hostedExtension).path,
        '/workspace/app/.dart_tool/flutter_tools/extensions/hosted_ext/extension.dill',
      );

      // 1. Initial compilation runs `dart compile kernel`.
      final (:String buildToken, dillUri: Uri firstDillUri) = await compiler.compile(extension);
      expect(buildToken, isNotEmpty);
      expect(firstDillUri, fs.file(expectedDillPath).uri);
      expect(fs.file('$expectedDillPath.lock').existsSync(), isTrue);
      expect(fs.file('$expectedDillPath.tmp').existsSync(), isFalse);

      // 2. Second compilation hits the cache without invoking `dart compile kernel`.
      final (buildToken: String cachedToken, dillUri: Uri cachedDillUri) = await compiler.compile(
        extension,
      );
      expect(cachedToken, buildToken);
      expect(fs.file(cachedDillUri).readAsBytesSync(), const <int>[1, 2, 3]);

      // 3. Touching a transitive file listed in extension.dill.d invalidates the cache.
      helperFile.setLastModifiedSync(DateTime.utc(2026, 1, 1, 2));
      final (buildToken: String recompiledToken, dillUri: Uri recompiledDillUri) = await compiler
          .compile(extension);
      expect(recompiledToken, isNot(buildToken));
      expect(fs.file(recompiledDillUri).readAsBytesSync(), const <int>[4, 5, 6]);

      // 4. Truncating the .dill file to 0 bytes invalidates the cache even with a fresh timestamp.
      fs.file(expectedDillPath)
        ..writeAsBytesSync(const <int>[])
        ..setLastModifiedSync(DateTime.utc(2026, 1, 1, 4));
      final CompiledExtensionKernel emptyRecompiled = await compiler.compile(extension);
      expect(fs.file(emptyRecompiled.dillUri).readAsBytesSync(), const <int>[7, 8, 9]);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('invalidates cached .dill and capabilities when an input file is modified mid-compile before extension.dill is written', () async {
      final fs = MemoryFileSystem.test();
      final File packageConfigFile = _writePackageConfig(fs.directory('/workspace/app'))
        ..setLastModifiedSync(DateTime.utc(2026));
      final Directory extDir = fs.directory('/workspace/my_ext');
      _writeExtensionPackage(extDir);
      final File entrypointFile =
          extDir
              .childDirectory('extension')
              .childDirectory('flutter_tools')
              .childFile('extension.dart')
            ..setLastModifiedSync(DateTime.utc(2026));
      final File helperFile = extDir.childDirectory('lib').childFile('helper.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('const int version = 1;')
        ..setLastModifiedSync(DateTime.utc(2026));

      const expectedDillPath =
          '/workspace/app/.dart_tool/flutter_tools/extensions/my_ext/extension.dill';
      // Start compile mid-second at 01:00:00.500Z so `compiledAt` truncates to 01:00:00.000Z.
      final clock = _MutableClock(DateTime.utc(2026, 1, 1, 1, 0, 0, 500));
      final processManager = FakeProcessManager.list(<FakeCommand>[
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          bytes: const <int>[1, 1, 1],
          // Output .dill finishes writing at 01:00:05, AFTER the mid-compile edit.
          modified: DateTime.utc(2026, 1, 1, 1, 0, 5),
          depfileContent:
              '$expectedDillPath.tmp: ${packageConfigFile.path} ${entrypointFile.path} ${helperFile.path}\n',
          onRunExtra: () {
            // Simulate a user saving `helper.dart` at 01:00:00.800Z on a filesystem
            // with 1-second mtime granularity, which truncates the stored mtime to
            // 01:00:00.000Z (equal to `compiledAt` and earlier than 01:00:00.500Z).
            helperFile
              ..writeAsStringSync('const int version = 2;')
              ..setLastModifiedSync(DateTime.utc(2026, 1, 1, 1));
          },
        ),
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          bytes: const <int>[2, 2, 2],
          modified: DateTime.utc(2026, 1, 1, 1, 0, 12),
          depfileContent:
              '$expectedDillPath.tmp: ${packageConfigFile.path} ${entrypointFile.path} ${helperFile.path}\n',
        ),
      ]);

      final ExtensionKernelCompiler compiler = _createCompiler(
        fs,
        clock: clock,
        processManager: processManager,
      );
      final DiscoveredProjectExtension extension = _discoveredExtension(fs);

      // First compile completes, and `helper.dart` has mtime == `compiledAt` (01:00:00Z)
      // even though `extension.dill` has `lastModified = 01:00:05Z`.
      final CompiledExtensionKernel firstCompile = await compiler.compile(extension);
      expect(
        fs.file(expectedDillPath).lastModifiedSync().toUtc(),
        DateTime.utc(2026, 1, 1, 1, 0, 5),
      );
      expect(helperFile.lastModifiedSync().toUtc(), DateTime.utc(2026, 1, 1, 1));

      // Capabilities must not be persisted or served for an already-invalidated .dill.
      await compiler.writeCachedCapabilities(
        extension,
        const ToolExtensionCapabilities(services: <String>['diagnostics']),
        buildToken: firstCompile.buildToken,
      );
      expect(compiler.readCachedCapabilities(extension), isNull);

      // Next compile at 01:00:10.250Z (truncated to 01:00:10Z) recompiles and self-heals.
      clock.current = DateTime.utc(2026, 1, 1, 1, 0, 10, 250);
      final CompiledExtensionKernel recompiled = await compiler.compile(extension);
      expect(fs.file(recompiled.dillUri).readAsBytesSync(), const <int>[2, 2, 2]);

      // Third compile with no further edits reuses the cached .dill.
      clock.current = DateTime.utc(2026, 1, 1, 1, 0, 20);
      final CompiledExtensionKernel cached = await compiler.compile(extension);
      expect(fs.file(cached.dillUri).readAsBytesSync(), const <int>[2, 2, 2]);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('invalidates cached .dill when package_config.json content changes and ignores no-op mtime bumps', () async {
      final fs = MemoryFileSystem.test();
      final Directory appDir = fs.directory('/workspace/app');
      const extV1Root = '/pub-cache/hosted/pub.dev/my_ext-1.0.0';
      const gitDepCommit1 = '/pub-cache/git/helper-1111111111111111';
      const gitDepCommit2 = '/pub-cache/git/helper-2222222222222222';
      _writeExtensionPackage(fs.directory(extV1Root));
      fs
          .file('$extV1Root/extension/flutter_tools/extension.dart')
          .setLastModifiedSync(DateTime.utc(2026));

      final File packageConfigFile = _writePackageConfig(appDir, const <String, String>{
        'app': '../',
        'my_ext': extV1Root,
        'helper': gitDepCommit1,
      })..setLastModifiedSync(DateTime.utc(2026));

      const expectedDillPath =
          '/workspace/app/.dart_tool/flutter_tools/extensions/my_ext/extension.dill';
      final DiscoveredProjectExtension ext = _discoveredExtension(fs, rootPath: extV1Root);
      final processManager = FakeProcessManager.list(<FakeCommand>[
        _compileKernelCommand(
          fs,
          entrypointPath: '$extV1Root/extension/flutter_tools/extension.dart',
          outputDillPath: expectedDillPath,
          bytes: const <int>[1],
        ),
        _compileKernelCommand(
          fs,
          entrypointPath: '$extV1Root/extension/flutter_tools/extension.dart',
          outputDillPath: expectedDillPath,
          bytes: const <int>[2],
        ),
      ]);
      final ExtensionKernelCompiler compiler = _createCompiler(fs, processManager: processManager);

      await compiler.compile(ext);
      // Bumping package_config.json mtime without changing its bytes (no-op `pub get`) reuses cache.
      packageConfigFile.setLastModifiedSync(DateTime.utc(2026, 1, 1, 5));
      expect(fs.file((await compiler.compile(ext)).dillUri).readAsBytesSync(), const <int>[1]);

      // Rewrite package_config.json with a new git commit root, preserving an older mtime
      // (simulating branch checkout or restored workspace state).
      _writePackageConfig(appDir, const <String, String>{
        'app': '../',
        'my_ext': extV1Root,
        'helper': gitDepCommit2,
      });
      packageConfigFile.setLastModifiedSync(DateTime.utc(2025));

      final CompiledExtensionKernel recompiled = await compiler.compile(ext);
      expect(fs.file(recompiled.dillUri).readAsBytesSync(), const <int>[2]);
      expect(fs.file((await compiler.compile(ext)).dillUri).readAsBytesSync(), const <int>[2]);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('invalidates cached local kernel when depfile dependency with escaped spaces changes', () async {
      final fs = MemoryFileSystem.test();
      _writePackageConfig(fs.directory('/workspace/app')).setLastModifiedSync(DateTime.utc(2026));

      final Directory extDir = fs.directory('/workspace/my_ext');
      _writeExtensionPackage(extDir);
      final File entrypointFile =
          extDir
              .childDirectory('extension')
              .childDirectory('flutter_tools')
              .childFile('extension.dart')
            ..setLastModifiedSync(DateTime.utc(2026));
      final File spacedHelperFile = extDir.childDirectory('lib').childFile('part one.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('const int v = 1;')
        ..setLastModifiedSync(DateTime.utc(2026));

      const expectedDillPath =
          '/workspace/app/.dart_tool/flutter_tools/extensions/my_ext/extension.dill';
      final processManager = FakeProcessManager.list(<FakeCommand>[
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          bytes: const <int>[1],
          depfileContent:
              '$expectedDillPath.tmp: ${entrypointFile.path} /workspace/my_ext/lib/part\\ one.dart\n',
        ),
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          bytes: const <int>[2],
        ),
      ]);

      final ExtensionKernelCompiler compiler = _createCompiler(fs, processManager: processManager);
      final DiscoveredProjectExtension extension = _discoveredExtension(fs);

      await compiler.compile(extension);
      await compiler.compile(extension);

      spacedHelperFile.setLastModifiedSync(DateTime.utc(2026, 1, 1, 2));
      final CompiledExtensionKernel recompiled = await compiler.compile(extension);
      expect(fs.file(recompiled.dillUri).readAsBytesSync(), const <int>[2]);
      expect(processManager, hasNoRemainingExpectations);
    });

    test(
      'Dart SDK revision roll invalidates cached kernel even when revision file mtime is older',
      () async {
        final fs = MemoryFileSystem.test();
        _writePackageConfig(fs.directory('/workspace/app')).setLastModifiedSync(DateTime.utc(2026));
        _writeExtensionPackage(fs.directory('/workspace/my_ext'));
        fs
            .file('/workspace/my_ext/extension/flutter_tools/extension.dart')
            .setLastModifiedSync(DateTime.utc(2026));

        final DiscoveredProjectExtension localExt = _discoveredExtension(fs);
        final File revisionFile = fs.file('/flutter/bin/cache/dart-sdk/revision')
          ..createSync(recursive: true)
          ..writeAsStringSync('abcdef0123456789\n')
          ..setLastModifiedSync(DateTime.utc(2026, 1, 1, 2));

        const localDillPath =
            '/workspace/app/.dart_tool/flutter_tools/extensions/my_ext/extension.dill';
        final processManager = FakeProcessManager.list(<FakeCommand>[
          _compileKernelCommand(
            fs,
            entrypointPath: '/workspace/my_ext/extension/flutter_tools/extension.dart',
            outputDillPath: localDillPath,
            bytes: const <int>[1],
          ),
          _compileKernelCommand(
            fs,
            entrypointPath: '/workspace/my_ext/extension/flutter_tools/extension.dart',
            outputDillPath: localDillPath,
            bytes: const <int>[2],
          ),
        ]);
        final ExtensionKernelCompiler compiler = _createCompiler(
          fs,
          processManager: processManager,
          sdkRevision: null,
        );

        await compiler.compile(localExt);
        expect(fs.file((await compiler.compile(localExt)).dillUri).readAsBytesSync(), const <int>[
          1,
        ]);

        // Simulate unpacking a Dart SDK archive whose archived mtime is older than compiledAt.
        revisionFile
          ..writeAsStringSync('9876543210fedcba\n')
          ..setLastModifiedSync(DateTime.utc(2025));
        final CompiledExtensionKernel recompiledAfterRevisionRoll = await compiler.compile(
          localExt,
        );
        expect(fs.file(recompiledAfterRevisionRoll.dillUri).readAsBytesSync(), const <int>[2]);
        final stampJson =
            jsonDecode(fs.file('$localDillPath.stamp').readAsStringSync()) as Map<String, Object?>;
        expect(stampJson['sdkRevision'], '9876543210fedcba');
        expect(fs.file((await compiler.compile(localExt)).dillUri).readAsBytesSync(), const <int>[
          2,
        ]);
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test('throws ExtensionCompileException when entrypoint, package_config.json, or bin/cache/dart-sdk/revision is missing', () async {
      final fs = MemoryFileSystem.test();
      final DiscoveredProjectExtension ext = _discoveredExtension(fs);
      final ExtensionKernelCompiler compilerMissingRevision = _createCompiler(
        fs,
        sdkRevision: null,
      );

      // 1. Missing entrypoint.
      await expectLater(
        compilerMissingRevision.compile(ext),
        throwsA(
          isA<ExtensionCompileException>().having(
            (ExtensionCompileException e) => e.message,
            'message',
            contains('entrypoint not found'),
          ),
        ),
      );

      // 2. Missing package_config.json.
      _writeExtensionPackage(fs.directory('/workspace/my_ext'));
      await expectLater(
        compilerMissingRevision.compile(ext),
        throwsA(
          isA<ExtensionCompileException>().having(
            (ExtensionCompileException e) => e.message,
            'message',
            contains('without a resolved .dart_tool/package_config.json'),
          ),
        ),
      );

      // 3. Missing bin/cache/dart-sdk/revision.
      _writePackageConfig(fs.directory('/workspace/app'));
      await expectLater(
        compilerMissingRevision.compile(ext),
        throwsA(
          isA<ExtensionCompileException>().having(
            (ExtensionCompileException e) => e.message,
            'message',
            contains('no Dart SDK revision at "/flutter/bin/cache/dart-sdk/revision"'),
          ),
        ),
      );
    });

    test('cleans up temporary files and throws ExtensionCompileException without ToolExit even if temp cleanup hits EACCES', () async {
      const expectedDillPath =
          '/workspace/app/.dart_tool/flutter_tools/extensions/my_ext/extension.dill';
      var throwOnTempDillExists = false;
      var failTempCleanupDelete = false;
      final delegateFs = MemoryFileSystem.test(
        opHandle: (String context, FileSystemOp operation) {
          if (throwOnTempDillExists &&
              context == '$expectedDillPath.tmp' &&
              operation == FileSystemOp.exists) {
            throwOnTempDillExists = false;
            throw const FileSystemException('filesystem failure');
          }
          if (failTempCleanupDelete &&
              context.endsWith('.tmp') &&
              operation == FileSystemOp.delete) {
            throw FileSystemException(
              'Permission denied',
              context,
              const OSError('Permission denied', 13),
            );
          }
        },
      );
      final fs = ErrorHandlingFileSystem(delegate: delegateFs, platform: FakePlatform());
      _writePackageConfig(fs.directory('/workspace/app'));
      _writeExtensionPackage(fs.directory('/workspace/my_ext'));

      final processManager = FakeProcessManager.list(<FakeCommand>[
        // 1. Non-zero exit code.
        _compileKernelCommand(
          fs,
          entrypointPath: '/workspace/my_ext/extension/flutter_tools/extension.dart',
          outputDillPath: expectedDillPath,
          exitCode: 254,
          stderr: 'Compilation error',
          bytes: const <int>[0],
          depfileContent: 'partial',
        ),
        // 2. Exit 0 with 0-byte output.
        _compileKernelCommand(
          fs,
          entrypointPath: '/workspace/my_ext/extension/flutter_tools/extension.dart',
          outputDillPath: expectedDillPath,
          bytes: const <int>[],
        ),
        // 3. ProcessException.
        _compileKernelCommand(
          fs,
          entrypointPath: '/workspace/my_ext/extension/flutter_tools/extension.dart',
          outputDillPath: expectedDillPath,
          exception: const ProcessException('dart', <String>['compile', 'kernel'], 'spawn error'),
        ),
        // 4. FileSystemException after producing temp artifacts.
        _compileKernelCommand(
          fs,
          entrypointPath: '/workspace/my_ext/extension/flutter_tools/extension.dart',
          outputDillPath: expectedDillPath,
          onRunExtra: () {
            throwOnTempDillExists = true;
          },
        ),
        // 5. Non-zero exit where temp-file deletion throws EACCES under ErrorHandlingFileSystem:
        // must still surface ExtensionCompileException rather than ToolExit.
        _compileKernelCommand(
          fs,
          entrypointPath: '/workspace/my_ext/extension/flutter_tools/extension.dart',
          outputDillPath: expectedDillPath,
          exitCode: 254,
          stderr: 'Syntax error before EACCES cleanup',
          bytes: const <int>[0],
          onRunExtra: () {
            failTempCleanupDelete = true;
          },
        ),
      ]);

      final ExtensionKernelCompiler compiler = _createCompiler(fs, processManager: processManager);
      final DiscoveredProjectExtension ext = _discoveredExtension(fs);

      for (final expectedMessage in const <String>[
        'Compilation error',
        'did not produce a non-empty',
        'spawn error',
        'filesystem failure',
      ]) {
        await expectLater(
          compiler.compile(ext),
          throwsA(
            isA<ExtensionCompileException>().having(
              (ExtensionCompileException e) => e.message,
              'message',
              contains(expectedMessage),
            ),
          ),
        );
        expect(fs.file(expectedDillPath).existsSync(), isFalse);
        expect(fs.file('$expectedDillPath.tmp').existsSync(), isFalse);
        expect(fs.file('$expectedDillPath.d.tmp').existsSync(), isFalse);
        expect(fs.file('$expectedDillPath.stamp.tmp').existsSync(), isFalse);
      }

      await expectLater(
        compiler.compile(ext),
        throwsA(
          isA<ExtensionCompileException>().having(
            (ExtensionCompileException e) => e.message,
            'message',
            contains('Syntax error before EACCES cleanup'),
          ),
        ),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test(
      'deletes pre-existing stale depFile when dart compile kernel does not emit a tempDepFile',
      () async {
        final fs = MemoryFileSystem.test();
        _writePackageConfig(fs.directory('/workspace/app')).setLastModifiedSync(DateTime.utc(2026));
        _writeExtensionPackage(fs.directory('/workspace/my_ext'));
        fs
            .file('/workspace/my_ext/extension/flutter_tools/extension.dart')
            .setLastModifiedSync(DateTime.utc(2026));

        const expectedDillPath =
            '/workspace/app/.dart_tool/flutter_tools/extensions/my_ext/extension.dill';
        final File staleDepfile = fs.file('$expectedDillPath.d')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '$expectedDillPath.tmp: /workspace/my_ext/extension/flutter_tools/extension.dart\n',
          );

        final processManager = FakeProcessManager.list(<FakeCommand>[
          _compileKernelCommand(
            fs,
            entrypointPath: '/workspace/my_ext/extension/flutter_tools/extension.dart',
            outputDillPath: expectedDillPath,
            writeDefaultDepfile: false,
          ),
        ]);
        final ExtensionKernelCompiler compiler = _createCompiler(
          fs,
          processManager: processManager,
        );

        await compiler.compile(_discoveredExtension(fs));
        expect(staleDepfile.existsSync(), isFalse);
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test('discovers, compiles, and reuses cached extension kernels on Windows paths', () async {
      final fs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      const flutterRootPath = r'C:\flutter';
      const appRootPath = r'C:\Users\Developer Name\workspace\app';
      const localExtRootPath = r'C:\Users\Developer Name\workspace\local_ext';
      const hostedExtRootPath =
          r'C:\Users\Developer Name\AppData\Local\Pub\Cache\hosted\pub.dev\hosted_ext-1.2.3';

      final Directory appDir = fs.directory(appRootPath)..createSync(recursive: true);
      appDir.childFile('pubspec.yaml').writeAsStringSync('''
name: app
dev_dependencies:
  local_ext:
    path: ../local_ext
  hosted_ext: ^1.2.3
''');
      _writeExtensionPackage(fs.directory(localExtRootPath));
      _writeExtensionPackage(fs.directory(hostedExtRootPath));
      final File localEntrypoint =
          fs
              .directory(localExtRootPath)
              .childDirectory('extension')
              .childDirectory('flutter_tools')
              .childFile('extension.dart')
            ..setLastModifiedSync(DateTime.utc(2026));
      final File localHelper =
          fs.directory(localExtRootPath).childDirectory('lib').childFile('helper.dart')
            ..createSync(recursive: true)
            ..writeAsStringSync('const int v = 1;')
            ..setLastModifiedSync(DateTime.utc(2026));
      final File hostedEntrypoint =
          fs
              .directory(hostedExtRootPath)
              .childDirectory('extension')
              .childDirectory('flutter_tools')
              .childFile('extension.dart')
            ..setLastModifiedSync(DateTime.utc(2026));

      final File packageConfigFile = _writePackageConfig(appDir, const <String, String>{
        'app': '../',
        'local_ext': localExtRootPath,
        'hosted_ext': hostedExtRootPath,
      })..setLastModifiedSync(DateTime.utc(2026));

      final finder = ProjectExtensionFinder(fileSystem: fs, logger: BufferLogger.test());
      final List<DiscoveredProjectExtension> discovered = await finder.findProjectExtensions(
        startDirectory: appDir,
      );
      expect(discovered.map((DiscoveredProjectExtension e) => e.name), const <String>[
        'hosted_ext',
        'local_ext',
      ]);
      final DiscoveredProjectExtension hostedExt = discovered[0];
      final DiscoveredProjectExtension localExt = discovered[1];

      final windowsPlatform = FakePlatform(operatingSystem: 'windows');
      final processManager = FakeProcessManager.empty();
      final ExtensionKernelCompiler compiler = _createCompiler(
        fs,
        flutterRootPath: flutterRootPath,
        platform: windowsPlatform,
        processManager: processManager,
      );

      final File localDill = compiler.resolveDillFile(localExt);
      final File hostedDill = compiler.resolveDillFile(hostedExt);
      expect(
        localDill.path,
        r'C:\Users\Developer Name\workspace\app\.dart_tool\flutter_tools\extensions\local_ext\extension.dill',
      );
      expect(
        hostedDill.path,
        r'C:\Users\Developer Name\workspace\app\.dart_tool\flutter_tools\extensions\hosted_ext\extension.dill',
      );

      processManager.addCommands(<FakeCommand>[
        _compileKernelCommand(
          fs,
          entrypointPath: localEntrypoint.path,
          flutterRootPath: flutterRootPath,
          outputDillPath: localDill.path,
          packageConfigPath: packageConfigFile.path,
          platform: windowsPlatform,
          bytes: const <int>[1, 2],
          depfileContent:
              '${_escapeDepfilePath('${localDill.path}.tmp')}: '
              '${_escapeDepfilePath(packageConfigFile.path)} '
              '${_escapeDepfilePath(localEntrypoint.path)} '
              '${_escapeDepfilePath(localHelper.path)}\n',
        ),
        _compileKernelCommand(
          fs,
          entrypointPath: localEntrypoint.path,
          flutterRootPath: flutterRootPath,
          outputDillPath: localDill.path,
          packageConfigPath: packageConfigFile.path,
          platform: windowsPlatform,
          bytes: const <int>[5, 6],
        ),
        _compileKernelCommand(
          fs,
          entrypointPath: hostedEntrypoint.path,
          flutterRootPath: flutterRootPath,
          outputDillPath: hostedDill.path,
          packageConfigPath: packageConfigFile.path,
          platform: windowsPlatform,
          bytes: const <int>[3, 4],
        ),
      ]);

      final CompiledExtensionKernel localCompiled = await compiler.compile(localExt);
      final CompiledExtensionKernel localCached = await compiler.compile(localExt);
      expect(localCompiled.dillUri, localDill.uri);
      expect(localCached.dillUri, localDill.uri);
      expect(localCached.buildToken, localCompiled.buildToken);

      localHelper.setLastModifiedSync(DateTime.utc(2026, 1, 1, 2));
      final CompiledExtensionKernel localRecompiled = await compiler.compile(localExt);
      expect(fs.file(localRecompiled.dillUri).readAsBytesSync(), const <int>[5, 6]);

      final CompiledExtensionKernel hostedCompiled = await compiler.compile(hostedExt);
      final CompiledExtensionKernel hostedCached = await compiler.compile(hostedExt);
      expect(hostedCompiled.dillUri, hostedDill.uri);
      expect(hostedCached.dillUri, hostedDill.uri);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('persists, round-trips, validates malformed stamps, and commits .d -> .dill -> .stamp in order', () async {
      const expectedDillPath =
          '/workspace/app/.dart_tool/flutter_tools/extensions/my_ext/extension.dill';
      var newDillPresentAndOldStampRejectedBeforeStampCommit = false;
      var watchRecompileCommitOrder = false;
      ExtensionKernelCompiler? concurrentReader;
      DiscoveredProjectExtension? watchedExtension;
      late final MemoryFileSystem delegateFs;
      delegateFs = MemoryFileSystem.test(
        opHandle: (String context, FileSystemOp operation) {
          if (watchRecompileCommitOrder &&
              operation == FileSystemOp.write &&
              context == '$expectedDillPath.stamp.tmp') {
            watchRecompileCommitOrder = false;
            // At the moment the new stamp is being staged (before it is renamed onto `.stamp`),
            // `.d` and `.dill` ([4, 5, 6]) have already been committed into place, while the
            // previous stamp on disk is rejected by an unlocked reader because inputs changed.
            final File activeDill = delegateFs.file(expectedDillPath);
            final bool newDillCommitted =
                activeDill.existsSync() && activeDill.readAsBytesSync().first == 4;
            final oldStampRejected =
                concurrentReader!.readCachedCapabilities(watchedExtension!) == null;
            newDillPresentAndOldStampRejectedBeforeStampCommit =
                newDillCommitted && oldStampRejected;
          }
        },
      );
      final fs = ErrorHandlingFileSystem(delegate: delegateFs, platform: FakePlatform());
      final Directory appDir = fs.directory('/workspace/app');
      final Directory extDir = fs.directory('/workspace/my_ext');
      _writeExtensionPackage(extDir);
      final File entrypointFile =
          extDir
              .childDirectory('extension')
              .childDirectory('flutter_tools')
              .childFile('extension.dart')
            ..setLastModifiedSync(DateTime.utc(2026));
      final File helperFile = extDir.childDirectory('lib').childFile('helper.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('const int v = 1;')
        ..setLastModifiedSync(DateTime.utc(2026));

      final File packageConfigFile = _writePackageConfig(appDir, const <String, String>{
        'app': '../',
        'my_ext': '/workspace/my_ext',
        'local_dep': '/workspace/local_dep_v1',
      })..setLastModifiedSync(DateTime.utc(2026));

      final File stampFile = fs.file('$expectedDillPath.stamp');
      final DiscoveredProjectExtension ext = _discoveredExtension(fs);
      watchedExtension = ext;

      final processManager = FakeProcessManager.list(<FakeCommand>[
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          depfileContent:
              '$expectedDillPath.tmp: ${packageConfigFile.path} ${entrypointFile.path} ${helperFile.path}\n',
        ),
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          bytes: const <int>[4, 5, 6],
          depfileContent:
              '$expectedDillPath.tmp: ${packageConfigFile.path} ${entrypointFile.path} ${helperFile.path}\n',
        ),
      ]);
      final ExtensionKernelCompiler compiler = _createCompiler(fs, processManager: processManager);
      concurrentReader = _createCompiler(fs);

      // 1. Before compile, readCachedCapabilities is null and writeCachedCapabilities is a no-op.
      expect(compiler.readCachedCapabilities(ext), isNull);
      await compiler.writeCachedCapabilities(
        ext,
        const ToolExtensionCapabilities(services: <String>['diagnostics']),
        buildToken: 'nonexistent-token',
      );
      expect(stampFile.existsSync(), isFalse);

      // 2. Compile writes extension.dill.stamp with compiledAt and buildToken and without capabilities.
      final CompiledExtensionKernel firstBuild = await compiler.compile(ext);
      expect(stampFile.existsSync(), isTrue);
      final String validStampContent = stampFile.readAsStringSync();
      final initialStampJson = jsonDecode(validStampContent) as Map<String, Object?>;
      expect(initialStampJson['compiledAt'], '2026-01-01T01:00:00.000Z');
      expect(initialStampJson['buildToken'], firstBuild.buildToken);
      expect(compiler.readCachedCapabilities(ext), isNull);

      // 3. Malformed or incomplete stamp files safely return null from readCachedCapabilities.
      for (final invalidStamp in const <String>[
        '{corrupt json',
        '[1, 2, 3]',
        '{}',
        '{"buildToken": "tok", "compiledAt": "not-a-date", "packageConfigHash": "abc", "sdkRevision": "rev"}',
      ]) {
        stampFile.writeAsStringSync(invalidStamp);
        expect(compiler.readCachedCapabilities(ext), isNull);
      }
      stampFile.writeAsStringSync(validStampContent);

      // 4. writeCachedCapabilities persists capabilities into extension.dill.stamp while preserving compiledAt.
      const expectedCapabilities = ToolExtensionCapabilities(
        extensionName: 'my_ext',
        services: <String>['diagnostics', 'device'],
        supportedPlatforms: <String>{'linux'},
      );
      await compiler.writeCachedCapabilities(
        ext,
        expectedCapabilities,
        buildToken: firstBuild.buildToken,
      );
      final updatedStampJson = jsonDecode(stampFile.readAsStringSync()) as Map<String, Object?>;
      expect(updatedStampJson['compiledAt'], '2026-01-01T01:00:00.000Z');
      final ToolExtensionCapabilities? cached = compiler.readCachedCapabilities(ext);
      expect(cached, isNotNull);
      expect(cached!.extensionName, 'my_ext');
      expect(cached.services, const <String>['diagnostics', 'device']);
      expect(cached.supportedPlatforms, const <String>{'linux'});

      // 5. Freshness check ordering BEFORE compile():
      // (a) Modifying a .dart source listed in extension.dill.d invalidates readCachedCapabilities immediately.
      helperFile.setLastModifiedSync(DateTime.utc(2026, 1, 1, 2));
      expect(compiler.readCachedCapabilities(ext), isNull);
      helperFile.setLastModifiedSync(DateTime.utc(2026));
      expect(compiler.readCachedCapabilities(ext), isNotNull);

      // (b) Bumping package_config.json mtime without content changes preserves cached capabilities.
      packageConfigFile.setLastModifiedSync(DateTime.utc(2026, 1, 1, 2));
      expect(compiler.readCachedCapabilities(ext), isNotNull);

      // (c) Changing sdkRevision (even with an older mtime, e.g. fvm downgrade) invalidates readCachedCapabilities immediately.
      final File revisionFile = fs.file('/flutter/bin/cache/dart-sdk/revision');
      final String originalRevision = revisionFile.readAsStringSync();
      revisionFile
        ..writeAsStringSync('0000000000000000000000000000000000000000\n')
        ..setLastModifiedSync(DateTime.utc(2025));
      expect(compiler.readCachedCapabilities(ext), isNull);
      revisionFile
        ..writeAsStringSync(originalRevision)
        ..setLastModifiedSync(DateTime.utc(2026));
      expect(compiler.readCachedCapabilities(ext), isNotNull);

      // (d) Changing package_config.json bytes (even with older mtime) invalidates readCachedCapabilities immediately
      // and commits `.d` -> `.dill` -> `.stamp` last on compile().
      watchRecompileCommitOrder = true;
      _writePackageConfig(appDir, const <String, String>{
        'app': '../',
        'my_ext': '/workspace/my_ext',
        'local_dep': '/workspace/local_dep_v2',
      }).setLastModifiedSync(DateTime.utc(2026));
      expect(compiler.readCachedCapabilities(ext), isNull);

      await compiler.compile(ext);
      expect(newDillPresentAndOldStampRejectedBeforeStampCommit, isTrue);
      expect(compiler.readCachedCapabilities(ext), isNull);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('writeCachedCapabilities rejects stale capabilities when another compiler instance recompiles concurrently', () async {
      final fs = MemoryFileSystem.test();
      final Directory appDir = fs.directory('/workspace/app');
      final Directory extDir = fs.directory('/workspace/my_ext');
      _writeExtensionPackage(extDir);
      final File entrypointFile =
          extDir
              .childDirectory('extension')
              .childDirectory('flutter_tools')
              .childFile('extension.dart')
            ..setLastModifiedSync(DateTime.utc(2026));
      final File helperFile = extDir.childDirectory('lib').childFile('helper.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('const int v = 1;')
        ..setLastModifiedSync(DateTime.utc(2026));
      final File packageConfigFile = _writePackageConfig(appDir, const <String, String>{
        'app': '../',
        'my_ext': '/workspace/my_ext',
      })..setLastModifiedSync(DateTime.utc(2026));

      const expectedDillPath =
          '/workspace/app/.dart_tool/flutter_tools/extensions/my_ext/extension.dill';
      final DiscoveredProjectExtension ext = _discoveredExtension(fs);

      final processManagerA = FakeProcessManager.list(<FakeCommand>[
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          bytes: const <int>[1],
          depfileContent:
              '$expectedDillPath.tmp: ${packageConfigFile.path} ${entrypointFile.path} ${helperFile.path}\n',
        ),
      ]);
      final processManagerB = FakeProcessManager.list(<FakeCommand>[
        _compileKernelCommand(
          fs,
          entrypointPath: entrypointFile.path,
          outputDillPath: expectedDillPath,
          bytes: const <int>[2],
          depfileContent:
              '$expectedDillPath.tmp: ${packageConfigFile.path} ${entrypointFile.path} ${helperFile.path}\n',
        ),
      ]);

      final ExtensionKernelCompiler compilerA = _createCompiler(
        fs,
        clock: _MutableClock(DateTime.utc(2026, 1, 1, 1)),
        processManager: processManagerA,
      );
      final ExtensionKernelCompiler compilerFastPath = _createCompiler(
        fs,
        clock: _MutableClock(DateTime.utc(2026, 1, 1, 1)),
      );
      final ExtensionKernelCompiler compilerB = _createCompiler(
        fs,
        clock: _MutableClock(DateTime.utc(2026, 1, 1, 3)),
        processManager: processManagerB,
      );

      // Process A compiles v1, and another reader hits the fast path for v1.
      final CompiledExtensionKernel buildA = await compilerA.compile(ext);
      final CompiledExtensionKernel buildFastPath = await compilerFastPath.compile(ext);
      expect(buildFastPath.buildToken, buildA.buildToken);

      // Before Process A or the fast-path reader finishes its handshake, the user edits
      // `helper.dart` and Process B recompiles v2 (writing a new buildToken).
      helperFile.setLastModifiedSync(DateTime.utc(2026, 1, 1, 2));
      final CompiledExtensionKernel buildB = await compilerB.compile(ext);
      expect(buildB.buildToken, isNot(buildA.buildToken));
      expect(fs.file(expectedDillPath).readAsBytesSync(), const <int>[2]);

      // Neither Process A nor the fast-path reader may overwrite v2's stamp with v1 capabilities.
      await compilerA.writeCachedCapabilities(
        ext,
        const ToolExtensionCapabilities(services: <String>['diagnostics']),
        buildToken: buildA.buildToken,
      );
      await compilerFastPath.writeCachedCapabilities(
        ext,
        const ToolExtensionCapabilities(services: <String>['config']),
        buildToken: buildFastPath.buildToken,
      );
      expect(compilerB.readCachedCapabilities(ext), isNull);

      // Process B's own capabilities write succeeds because its buildToken matches v2.
      await compilerB.writeCachedCapabilities(
        ext,
        const ToolExtensionCapabilities(services: <String>['diagnostics', 'build']),
        buildToken: buildB.buildToken,
      );
      expect(compilerB.readCachedCapabilities(ext)?.services, const <String>[
        'diagnostics',
        'build',
      ]);
      expect(processManagerA, hasNoRemainingExpectations);
      expect(processManagerB, hasNoRemainingExpectations);
    });

    test('writeCachedCapabilities logs trace on read-only stamp write and concurrent calls preserve ErrorHandlingFileSystem ToolExit state', () async {
      var failStampTempWrite = false;
      final delegateFs = MemoryFileSystem.test(
        opHandle: (String context, FileSystemOp operation) {
          if (context == '/nonexistent' && operation == FileSystemOp.open) {
            throw const FileSystemException(
              'No such file or directory',
              '/nonexistent',
              OSError('No such file or directory', 2),
            );
          }
          if (failStampTempWrite &&
              context.endsWith('.stamp.tmp') &&
              operation == FileSystemOp.write) {
            throw FileSystemException(
              'Read-only file system',
              context,
              const OSError('Read-only file system', 30),
            );
          }
        },
      );
      final fs = ErrorHandlingFileSystem(delegate: delegateFs, platform: FakePlatform());
      final Directory appDir = fs.directory('/workspace/app');
      _writeExtensionPackage(fs.directory('/workspace/ext_a'));
      _writeExtensionPackage(fs.directory('/workspace/ext_b'));
      fs
          .file('/workspace/ext_a/extension/flutter_tools/extension.dart')
          .setLastModifiedSync(DateTime.utc(2026));
      fs
          .file('/workspace/ext_b/extension/flutter_tools/extension.dart')
          .setLastModifiedSync(DateTime.utc(2026));
      final File configFile = _writePackageConfig(appDir, const <String, String>{
        'app': '../',
        'ext_a': '/workspace/ext_a',
        'ext_b': '/workspace/ext_b',
      })..setLastModifiedSync(DateTime.utc(2026));

      const dillAPath = '/workspace/app/.dart_tool/flutter_tools/extensions/ext_a/extension.dill';
      const dillBPath = '/workspace/app/.dart_tool/flutter_tools/extensions/ext_b/extension.dill';
      final logger = BufferLogger.test();
      final processManager = FakeProcessManager.list(<FakeCommand>[
        _compileKernelCommand(
          fs,
          entrypointPath: '/workspace/ext_a/extension/flutter_tools/extension.dart',
          outputDillPath: dillAPath,
          packageConfigPath: configFile.path,
        ),
        _compileKernelCommand(
          fs,
          entrypointPath: '/workspace/ext_b/extension/flutter_tools/extension.dart',
          outputDillPath: dillBPath,
          packageConfigPath: configFile.path,
        ),
      ]);
      final ExtensionKernelCompiler compiler = _createCompiler(
        fs,
        logger: logger,
        processManager: processManager,
      );
      final DiscoveredProjectExtension extA = _discoveredExtension(
        fs,
        name: 'ext_a',
        rootPath: '/workspace/ext_a',
      );
      final DiscoveredProjectExtension extB = _discoveredExtension(
        fs,
        name: 'ext_b',
        rootPath: '/workspace/ext_b',
      );

      final List<CompiledExtensionKernel> compiled = await Future.wait(
        <Future<CompiledExtensionKernel>>[compiler.compile(extA), compiler.compile(extB)],
      );
      await Future.wait(<Future<void>>[
        compiler.writeCachedCapabilities(
          extA,
          const ToolExtensionCapabilities(services: <String>['diagnostics']),
          buildToken: compiled[0].buildToken,
        ),
        compiler.writeCachedCapabilities(
          extB,
          const ToolExtensionCapabilities(services: <String>['build']),
          buildToken: compiled[1].buildToken,
        ),
      ]);

      // Read-only failure during capability persistence logs at trace level without throwing ToolExit.
      failStampTempWrite = true;
      await compiler.writeCachedCapabilities(
        extA,
        const ToolExtensionCapabilities(services: <String>['device']),
        buildToken: compiled[0].buildToken,
      );
      expect(logger.traceText, contains('failed to write capability cache for "ext_a"'));

      // Verify ErrorHandlingFileSystem._noExitOnFailure was not left stuck true.
      expect(() => fs.file('/nonexistent').openSync(), throwsToolExit());
      expect(processManager, hasNoRemainingExpectations);
    });
  });
}
