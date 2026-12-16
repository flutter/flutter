// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/dds.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/tools/shader_compiler.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_hot.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:package_config/package_config.dart';
import 'package:test/fake.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../src/fakes.dart';

class FakeDevFs extends Fake implements DevFS {
  @override
  Future<void> destroy() async {}

  @override
  List<Uri> sources = <Uri>[];

  @override
  DateTime? lastCompiled;

  @override
  PackageConfig? lastPackageConfig;

  @override
  Set<String> assetPathsToEvict = <String>{};

  @override
  Set<String> shaderPathsToEvict = <String>{};

  @override
  Uri? baseUri;
}

class FakeDevice extends Fake implements Device {
  FakeDevice({this._targetPlatform = TargetPlatform.tester});

  final TargetPlatform _targetPlatform;

  bool disposed = false;

  @override
  final DartDevelopmentService dds = FakeDartDevelopmentService();

  @override
  Future<bool> isSupported() async => true;

  @override
  bool supportsHotReload = true;

  @override
  bool supportsHotRestart = true;

  @override
  bool supportsFlutterExit = true;

  @override
  Future<TargetPlatform> get targetPlatform async => _targetPlatform;

  @override
  Future<String> get analyticsTargetPlatformName async => _targetPlatform.getName();

  @override
  Future<String> get sdkNameAndVersion async => 'Tester';

  @override
  Future<String> get analyticsSdkNameAndVersion => sdkNameAndVersion;

  @override
  Future<bool> get isLocalEmulator async => false;

  @override
  String get name => 'Fake Device';

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async {
    return true;
  }

  @override
  Uri? get devToolsUri => null;

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class FakeDartDevelopmentService extends Fake implements DartDevelopmentService {
  bool wasShutdown = false;

  @override
  Uri? get dtdUri => null;

  @override
  Uri? get devToolsUri => null;

  @override
  Future<void> shutdown() async {
    wasShutdown = true;
  }
}

class FakeFlutterDevice extends Fake implements FlutterDevice {
  FakeFlutterDevice(this.device);

  bool stoppedEchoingDeviceLog = false;
  late Future<UpdateFSReport> Function() updateDevFSReportCallback;

  @override
  final Device device;

  @override
  Future<void> stopEchoingDeviceLog() async {
    stoppedEchoingDeviceLog = true;
  }

  @override
  DevFS? devFS = FakeDevFs();

  @override
  FlutterVmService get vmService => FakeFlutterVmService();

  @override
  ResidentCompiler? generator;

  @override
  Future<UpdateFSReport> updateDevFS({
    Uri? mainUri,
    String? target,
    AssetBundle? bundle,
    bool bundleFirstUpload = false,
    bool bundleDirty = false,
    bool fullRestart = false,
    String? projectRootPath,
    String? pathToReload,
    required String dillOutputPath,
    required List<Uri> invalidatedFiles,
    required PackageConfig packageConfig,
  }) => updateDevFSReportCallback();

  @override
  Future<void> handleHotRestart() async {}

  @override
  bool get defersServiceProtocolConnection => false;

  @override
  bool get alwaysReloadSources => false;

  @override
  String get hotRestartTimingVariableName => 'restart';

  @override
  bool get supportsDebugRuntime => true;

  @override
  bool get supportsProfileServiceProtocol => true;

  @override
  bool get usesSharedDartPluginRegistry => true;

  @override
  bool get supportsShaderReload => true;

  @override
  bool get supportsIsolatePauseEventLookup => true;

  bool canRestart = true;

  @override
  bool supportsRestart({required bool hotMode}) => hotMode && canRestart;

  @override
  Future<bool?> performRestart({required ResidentRunner runner}) async => null;

  @override
  Future<void> confirmAssetDirectory(List<FlutterView> views) async {}

  @override
  Future<void> destroyDevFS() async {
    await devFS?.destroy();
    devFS = null;
  }

  @override
  Future<void> dispose() async {
    await device.dispose();
  }

  @override
  TargetPlatform get targetPlatform => switch (device) {
    final FakeDevice fakeDevice => fakeDevice._targetPlatform,
    _ => .unsupported,
  };
}

class TestFlutterDevice extends FlutterDevice {
  TestFlutterDevice({
    required Device device,
    required this.exception,
    required ResidentCompiler generator,
    Future<Uri>? vmServiceUri,
  }) : super(
         device,
         toolContext: FakeToolContext(artifacts: Artifacts.test()),
         targetPlatform: .unsupported,
         buildInfo: BuildInfo.debug,
         generator: generator,
         developmentShaderCompiler: const FakeShaderCompiler(),
       ) {
    this.vmServiceUri = vmServiceUri;
  }

  /// The exception to throw when the connect method is called.
  final Exception exception;

  @override
  Future<void> connect({
    required Uri vmServiceUri,
    ReloadSources? reloadSources,
    Restart? restart,
    CompileExpression? compileExpression,
    PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
    required DebuggingOptions debuggingOptions,
  }) async {
    throw exception;
  }
}

class TestHotRunnerConfig extends HotRunnerConfig {
  TestHotRunnerConfig({this.successfulHotRestartSetup, this.successfulHotReloadSetup});
  bool? successfulHotRestartSetup;
  bool? successfulHotReloadSetup;
  bool shutdownHookCalled = false;
  bool updateDevFSCompleteCalled = false;

  @override
  Future<bool?> setupHotRestart() async {
    assert(
      successfulHotRestartSetup != null,
      'setupHotRestart is not expected to be called in this test.',
    );
    return successfulHotRestartSetup;
  }

  @override
  Future<bool?> setupHotReload() async {
    assert(
      successfulHotReloadSetup != null,
      'setupHotReload is not expected to be called in this test.',
    );
    return successfulHotReloadSetup;
  }

  @override
  void updateDevFSComplete() {
    updateDevFSCompleteCalled = true;
  }

  @override
  Future<void> runPreShutdownOperations() async {
    shutdownHookCalled = true;
  }
}

class FakeResidentCompiler extends Fake implements ResidentCompiler {
  @override
  void accept() {}
}

class FakeFlutterVmService extends Fake implements FlutterVmService {
  @override
  vm_service.VmService get service => FakeVmService();

  @override
  Future<List<FlutterView>> getFlutterViews({
    bool returnEarly = false,
    Duration delay = const Duration(milliseconds: 50),
  }) async {
    return <FlutterView>[];
  }
}

class FakeVmService extends Fake implements vm_service.VmService {
  @override
  Future<vm_service.VM> getVM() async => FakeVm();
}

class FakeVm extends Fake implements vm_service.VM {
  @override
  List<vm_service.IsolateRef> get isolates => <vm_service.IsolateRef>[];
}

class FakeShaderCompiler implements DevelopmentShaderCompiler {
  const FakeShaderCompiler();

  @override
  void configureCompiler(TargetPlatform? platform) {}

  @override
  Future<DevFSContent> recompileShader(DevFSContent inputShader) {
    throw UnimplementedError();
  }

  @override
  bool areDependenciesModified(DevFSContent shaderContent) => false;
}
