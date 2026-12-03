// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io';

import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/daemon.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart'
    show FakeDevtoolsLauncher, FakePlistParser, FakeTerminal, FakeToolContext, TestFeatureFlags;
import '../../src/test_build_system.dart';

void main() {
  test('binds on ipv4 normally', () async {
    final socket = FakeServerSocket();
    final logger = BufferLogger.test();

    var bindCalledTimes = 0;
    final bindAddresses = <Object?>[];
    final bindPorts = <int>[];

    final server = DaemonServer(
      context: _TestAppDaemonContext(
        applicationPackageFactory: FlutterApplicationPackageFactory(
          context: _TestFlutterApplicationPackageFactoryContext(toolContext: FakeToolContext()),
        ),
        assetBundleFactory: _FakeAssetBundleFactory(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        buildTargets: const BuildTargetsImpl(),
        devtoolsLauncher: FakeDevtoolsLauncher(),
        featureFlags: TestFeatureFlags(),
        toolContext: FakeToolContext(),
      ),
      port: 123,
      logger: logger,
      bind: (Object? address, int port) async {
        bindCalledTimes++;
        bindAddresses.add(address);
        bindPorts.add(port);
        return socket;
      },
    );
    await server.run();
    expect(bindCalledTimes, 1);
    expect(bindAddresses, <Object?>[InternetAddress.loopbackIPv4]);
    expect(bindPorts, <int>[123]);
  });

  test('binds on ipv6 if ipv4 failed normally', () async {
    final socket = FakeServerSocket();
    final logger = BufferLogger.test();

    var bindCalledTimes = 0;
    final bindAddresses = <Object?>[];
    final bindPorts = <int>[];

    final server = DaemonServer(
      context: _TestAppDaemonContext(
        applicationPackageFactory: FlutterApplicationPackageFactory(
          context: _TestFlutterApplicationPackageFactoryContext(toolContext: FakeToolContext()),
        ),
        assetBundleFactory: _FakeAssetBundleFactory(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        buildTargets: const BuildTargetsImpl(),
        devtoolsLauncher: FakeDevtoolsLauncher(),
        featureFlags: TestFeatureFlags(),
        toolContext: FakeToolContext(),
      ),
      port: 123,
      logger: logger,
      bind: (Object? address, int port) async {
        bindCalledTimes++;
        bindAddresses.add(address);
        bindPorts.add(port);
        if (address == InternetAddress.loopbackIPv4) {
          throw const SocketException('fail');
        }
        return socket;
      },
    );
    await server.run();
    expect(bindCalledTimes, 2);
    expect(bindAddresses, <Object?>[InternetAddress.loopbackIPv4, InternetAddress.loopbackIPv6]);
    expect(bindPorts, <int>[123, 123]);
  });

  test('waits for server socket stream to close', () async {
    final socket = FakeServerSocket(closeImmediately: false);
    final logger = BufferLogger.test();

    final server = DaemonServer(
      context: _TestAppDaemonContext(
        applicationPackageFactory: FlutterApplicationPackageFactory(
          context: _TestFlutterApplicationPackageFactoryContext(toolContext: FakeToolContext()),
        ),
        assetBundleFactory: _FakeAssetBundleFactory(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        buildTargets: const BuildTargetsImpl(),
        devtoolsLauncher: FakeDevtoolsLauncher(),
        featureFlags: TestFeatureFlags(),
        toolContext: FakeToolContext(),
      ),
      port: 123,
      logger: logger,
      bind: (Object? address, int port) async => socket,
    );

    var completed = false;
    final Future<void> runFuture = server.run().whenComplete(() {
      completed = true;
    });
    await pumpEventQueue();
    expect(completed, isFalse);

    await socket.controller.close();
    await runFuture;
    expect(completed, isTrue);
  });
}

class _TestFlutterApplicationPackageFactoryContext
    implements FlutterApplicationPackageFactoryContext {
  _TestFlutterApplicationPackageFactoryContext({required this.toolContext});

  @override
  AndroidSdk? get androidSdk => null;

  @override
  final PlistParser plistParser = FakePlistParser();

  @override
  final TemplatePathProvider templatePathProvider = const TemplatePathProvider(flutterRoot: '');

  final ToolContext toolContext;

  @override
  Cache get cache => toolContext.cache;

  @override
  Config get config => toolContext.config;

  @override
  FileSystem get fs => toolContext.fs;

  @override
  Logger get logger => toolContext.logger;

  @override
  OperatingSystemUtils get os => toolContext.os;

  @override
  Platform get platform => toolContext.platform;

  @override
  ProcessManager get processManager => toolContext.processManager;

  @override
  ProcessUtils get processUtils => toolContext.processUtils;

  @override
  FlutterProjectFactory get projectFactory => toolContext.projectFactory;
}

class _TestAppDaemonContext extends TestFlutterCommandContext implements AppDaemonContext {
  _TestAppDaemonContext({
    required this.applicationPackageFactory,
    required this.assetBundleFactory,
    required this.buildSystem,
    required this.buildTargets,
    required this.devtoolsLauncher,
    super.featureFlags,
    super.toolContext,
  });

  @override
  final ApplicationPackageFactory applicationPackageFactory;

  @override
  late final Artifacts artifacts = Artifacts.test();

  @override
  final AssetBundleFactory assetBundleFactory;

  @override
  final BuildSystem buildSystem;

  @override
  final BuildTargets buildTargets;

  @override
  final DevtoolsLauncher devtoolsLauncher;

  @override
  FlutterHookRunner? get flutterHookRunner => null;

  @override
  late final ProcessManager processManager = FakeProcessManager.empty();

  @override
  late final ShutdownHooks shutdownHooks = ShutdownHooks();

  @override
  late final AnsiTerminal terminal = FakeTerminal();

  @override
  VisualStudio get visualStudio => _FakeVisualStudio();

  @override
  Xcode? get xcode => null;
}

class _FakeVisualStudio extends Fake implements VisualStudio {}

class _FakeAssetBundleFactory extends Fake implements AssetBundleFactory {}

class FakeServerSocket extends Fake implements ServerSocket {
  FakeServerSocket({this.closeImmediately = true});

  final bool closeImmediately;

  @override
  int get port => 1;

  bool closeCalled = false;
  final controller = StreamController<Socket>();

  @override
  StreamSubscription<Socket> listen(
    void Function(Socket event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    if (closeImmediately) {
      // Close the controller immediately for testing purpose.
      scheduleMicrotask(() {
        controller.close();
      });
    }
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<ServerSocket> close() async {
    closeCalled = true;
    return this;
  }
}
