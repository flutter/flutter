// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/dds.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/build_system/tools/shader_compiler.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/device_port_forwarder.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_cold.dart';
import 'package:flutter_tools/src/run_hot.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:flutter_tools/src/web/web_runner.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:package_config/package_config.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../src/contexts.dart' show TestFlutterCommandContext, TestFlutterDeviceContext;
import '../src/fake_process_manager.dart';
import '../src/fake_vm_services.dart';
import '../src/fakes.dart';

/// Concrete test implementation of [WebRunnerContext].
class _TestWebRunnerContext({
  @override required final Analytics analytics,
  @override required final ApplicationPackageFactory applicationPackageFactory,
  @override required final Artifacts artifacts,
  @override required final AssetBundleFactory assetBundleFactory,
  @override required final BuildSystem buildSystem,
  @override required final BuildTargets buildTargets,
  @override required final Cache cache,
  @override required final Config config,
  @override required final FeatureFlags featureFlags,
  @override required final FlutterHookRunner? flutterHookRunner,
  @override required final FileSystem fs,
  @override required final FlutterProjectFactory projectFactory,
  @override required final FlutterVersion flutterVersion,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final OutputPreferences outputPreferences,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
  @override required final SystemClock systemClock,
  @override required final AnsiTerminal terminal,
  @override required final VisualStudio visualStudio,
  @override required final Xcode xcode,
}) implements WebRunnerContext;

/// Concrete test implementation of [VisualStudioContext].
class _TestVisualStudioContext({
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
}) implements VisualStudioContext;

WebRunnerContext createWebRunnerContext({
  Analytics? analytics,
  ApplicationPackageFactory? applicationPackageFactory,
  Artifacts? artifacts,
  AssetBundleFactory? assetBundleFactory,
  BuildSystem? buildSystem,
  BuildTargets? buildTargets,
  Cache? cache,
  Config? config,
  FeatureFlags? featureFlags,
  FlutterHookRunner? flutterHookRunner,
  FileSystem? fs,
  FlutterProjectFactory? projectFactory,
  FlutterVersion? flutterVersion,
  Logger? logger,
  OperatingSystemUtils? os,
  OutputPreferences? outputPreferences,
  Platform? platform,
  ProcessManager? processManager,
  SystemClock? systemClock,
  AnsiTerminal? terminal,
  VisualStudio? visualStudio,
  Xcode? xcode,
  FlutterCommandContext? commandContext,
}) {
  final FileSystem resolvedFs = fs ?? commandContext?.fs ?? MemoryFileSystem.test();
  final Logger resolvedLogger = logger ?? commandContext?.logger ?? BufferLogger.test();
  final Platform resolvedPlatform = platform ?? commandContext?.platform ?? FakePlatform();
  final Config resolvedConfig = config ?? commandContext?.config ?? Config.test();
  final Cache resolvedCache =
      cache ?? commandContext?.cache ?? Cache.test(processManager: FakeProcessManager.any());
  final OperatingSystemUtils resolvedOs = os ?? commandContext?.os ?? FakeOperatingSystemUtils();
  final ProcessManager resolvedProcessManager =
      processManager ?? commandContext?.processManager ?? FakeProcessManager.any();
  return _TestWebRunnerContext(
    analytics: analytics ?? const NoOpAnalytics(),
    applicationPackageFactory:
        applicationPackageFactory ??
        FlutterApplicationPackageFactory(
          context: TestFlutterCommandContext(
            base: commandContext,
            cache: resolvedCache,
            config: resolvedConfig,
            fs: resolvedFs,
            logger: resolvedLogger,
            os: resolvedOs,
            platform: resolvedPlatform,
            processManager: resolvedProcessManager,
          ),
        ),
    artifacts: artifacts ?? commandContext?.artifacts ?? Artifacts.test(),
    assetBundleFactory:
        assetBundleFactory ??
        AssetBundleFactory.defaultInstance(
          fileSystem: resolvedFs,
          flutterRoot: resolvedCache.flutterRoot,
          logger: resolvedLogger,
          platform: resolvedPlatform,
        ),
    buildSystem:
        buildSystem ??
        FlutterBuildSystem(
          fileSystem: resolvedFs,
          logger: resolvedLogger,
          platform: resolvedPlatform,
        ),
    buildTargets: buildTargets ?? const BuildTargetsImpl(),
    cache: resolvedCache,
    config: resolvedConfig,
    featureFlags: featureFlags ?? TestFeatureFlags(),
    flutterHookRunner: flutterHookRunner,
    fs: resolvedFs,
    projectFactory:
        projectFactory ??
        commandContext?.projectFactory ??
        FlutterProjectFactory(
          config: resolvedConfig,
          fileSystem: resolvedFs,
          logger: resolvedLogger,
        ),
    flutterVersion: flutterVersion ?? commandContext?.flutterVersion ?? FakeFlutterVersion(),
    logger: resolvedLogger,
    os: resolvedOs,
    outputPreferences:
        outputPreferences ?? commandContext?.outputPreferences ?? OutputPreferences.test(),
    platform: resolvedPlatform,
    processManager: resolvedProcessManager,
    systemClock: systemClock ?? commandContext?.systemClock ?? const SystemClock(),
    terminal:
        terminal ??
        commandContext?.terminal ??
        AnsiTerminal(stdio: FakeStdio(), platform: resolvedPlatform),
    visualStudio:
        visualStudio ??
        VisualStudio(
          context: _TestVisualStudioContext(
            fs: resolvedFs,
            logger: resolvedLogger,
            os: resolvedOs,
            platform: resolvedPlatform,
            processUtils: ProcessUtils(
              processManager: resolvedProcessManager,
              logger: resolvedLogger,
            ),
          ),
        ),
    xcode: xcode ?? FakeXcode(),
  );
}

HotRunner createHotRunner(
  List<FlutterDevice> flutterDevices, {
  required DebuggingOptions debuggingOptions,
  required String target,
  Analytics? analytics,
  File? applicationBinary,
  ApplicationPackageFactory? applicationPackageFactory,
  AssetBundleFactory? assetBundleFactory,
  bool benchmarkMode = false,
  BuildSystem? buildSystem,
  BuildTargets? buildTargets,
  FlutterHookRunner? dartBuilder,
  String? dillOutputPath,
  FeatureFlags? featureFlags,
  bool hostIsIde = false,
  HotRunnerConfig? hotRunnerConfig,
  bool machine = false,
  String? nativeAssetsYamlFile,
  ProjectFileInvalidator? projectFileInvalidator,
  String? projectRootPath,
  ReassembleHelper? reassembleHelper,
  ReloadSourcesHelper reloadSourcesHelper = defaultReloadSourcesHelper,
  bool stayResident = true,
  StopwatchFactory stopwatchFactory = const StopwatchFactory(),
  FlutterCommandContext? commandContext,
  Xcode? xcode,
}) {
  return HotRunner(
    flutterDevices,
    context: createWebRunnerContext(
      analytics: analytics,
      applicationPackageFactory: applicationPackageFactory,
      assetBundleFactory: assetBundleFactory,
      buildSystem: buildSystem,
      buildTargets: buildTargets,
      featureFlags: featureFlags,
      xcode: xcode,
      commandContext: commandContext,
    ),
    debuggingOptions: debuggingOptions,
    target: target,
    applicationBinary: applicationBinary,
    benchmarkMode: benchmarkMode,
    dartBuilder: dartBuilder,
    dillOutputPath: dillOutputPath,
    hostIsIde: hostIsIde,
    hotRunnerConfig: hotRunnerConfig,
    machine: machine,
    nativeAssetsYamlFile: nativeAssetsYamlFile,
    projectFileInvalidator: projectFileInvalidator,
    projectRootPath: projectRootPath,
    reassembleHelper: reassembleHelper,
    reloadSourcesHelper: reloadSourcesHelper,
    stayResident: stayResident,
    stopwatchFactory: stopwatchFactory,
  );
}

ColdRunner createColdRunner(
  List<FlutterDevice> flutterDevices, {
  required DebuggingOptions debuggingOptions,
  required String target,
  Analytics? analytics,
  File? applicationBinary,
  ApplicationPackageFactory? applicationPackageFactory,
  AssetBundleFactory? assetBundleFactory,
  bool awaitFirstFrameWhenTracing = true,
  BuildSystem? buildSystem,
  BuildTargets? buildTargets,
  FlutterHookRunner? dartBuilder,
  FeatureFlags? featureFlags,
  bool machine = false,
  bool stayResident = true,
  FlutterCommandContext? commandContext,
  bool traceStartup = false,
  Xcode? xcode,
}) {
  return ColdRunner(
    flutterDevices,
    context: createWebRunnerContext(
      analytics: analytics,
      applicationPackageFactory: applicationPackageFactory,
      assetBundleFactory: assetBundleFactory,
      buildSystem: buildSystem,
      buildTargets: buildTargets,
      featureFlags: featureFlags,
      xcode: xcode,
      commandContext: commandContext,
    ),
    debuggingOptions: debuggingOptions,
    target: target,
    applicationBinary: applicationBinary,
    awaitFirstFrameWhenTracing: awaitFirstFrameWhenTracing,
    dartBuilder: dartBuilder,
    machine: machine,
    stayResident: stayResident,
    traceStartup: traceStartup,
  );
}

final fakeUnpausedEvent = vm_service.Event(kind: vm_service.EventKind.kResume, timestamp: 0);

final fakePausedEvent = vm_service.Event(kind: vm_service.EventKind.kPauseException, timestamp: 0);

final fakeUnpausedIsolate = vm_service.Isolate(
  id: '1',
  pauseEvent: fakeUnpausedEvent,
  breakpoints: <vm_service.Breakpoint>[],
  extensionRPCs: <String>[],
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

final fakePausedIsolate = vm_service.Isolate(
  id: '1',
  pauseEvent: fakePausedEvent,
  breakpoints: <vm_service.Breakpoint>[
    vm_service.Breakpoint(
      breakpointNumber: 123,
      id: 'test-breakpoint',
      location: vm_service.SourceLocation(
        tokenPos: 0,
        script: vm_service.ScriptRef(id: 'test-script', uri: 'foo.dart'),
      ),
      enabled: true,
      resolved: true,
    ),
  ],
  libraries: <vm_service.LibraryRef>[],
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

final fakeFlutterView = FlutterView(id: 'a', uiIsolate: fakeUnpausedIsolate);

/// Returns a [FakeVmServiceRequest] for the 'getVM' method with the provided
/// [isolates].
FakeVmServiceRequest getVm([List<vm_service.Isolate>? isolates]) {
  // TODO(dantup): Remove this if vm_service is updated to convert nulls back
  //  to empty lists.
  //  See https://github.com/flutter/flutter/pull/185274#discussion_r3116379311
  isolates ??= [];
  return FakeVmServiceRequest(
    method: 'getVM',
    jsonResponse: vm_service.VM.parse(<String, Object>{
      'isolates': isolates.map((isolate) => isolate.toJson()).toList(),
    })!.toJson(),
  );
}

final listViews = FakeVmServiceRequest(
  method: kListViewsMethod,
  jsonResponse: <String, Object>{
    'views': <Object>[fakeFlutterView.toJson()],
  },
);

const setAssetBundlePath = FakeVmServiceRequest(
  method: '_flutter.setAssetBundlePath',
  args: <String, Object>{'viewId': 'a', 'assetDirectory': 'build/flutter_assets', 'isolateId': '1'},
);

const evict = FakeVmServiceRequest(
  method: 'ext.flutter.evict',
  args: <String, Object>{'value': 'asset', 'isolateId': '1'},
);

const evictShader = FakeVmServiceRequest(
  method: 'ext.ui.window.reinitializeShader',
  args: <String, Object>{'assetKey': 'foo.frag', 'isolateId': '1'},
);

const reinitializeShaderLibrary = FakeVmServiceRequest(
  method: 'ext.ui.gpu.reinitializeShaderLibrary',
  args: <String, Object>{'assetKey': 'foo.shaderbundle', 'isolateId': '1'},
);

final Uri testUri = Uri.parse('foo://bar');

class FakeDartDevelopmentService extends Fake
    with DartDevelopmentServiceLocalOperationsMixin
    implements DartDevelopmentService {
  @override
  Future<void> get done => Future<void>.value();

  @override
  Uri? get uri => null;

  @override
  Uri? get devToolsUri => null;

  @override
  Uri? get dtdUri => null;

  @override
  Future<void> handleHotRestart(FlutterDevice? device) async {}

  @override
  Future<void> shutdown() async {}
}

class FakeDartDevelopmentServiceException implements DartDevelopmentServiceException {
  FakeDartDevelopmentServiceException({this.message = defaultMessage});

  @override
  final int errorCode = DartDevelopmentServiceException.existingDdsInstanceError;

  @override
  final String message;
  static const defaultMessage = 'A DDS instance is already connected at http://localhost:8181';

  @override
  Map<String, Object?> toJson() {
    throw UnimplementedError();
  }
}

class TestFlutterDevice extends FlutterDevice {
  TestFlutterDevice(super.device, {Future<Uri>? vmServiceUri})
    : super(
        context: TestFlutterDeviceContext(artifacts: Artifacts.test()),
        generator: FakeResidentCompiler(),
        targetPlatform: .unsupported,
        buildInfo: BuildInfo.debug,
        developmentShaderCompiler: const FakeShaderCompiler(),
      ) {
    this.vmServiceUri = vmServiceUri;
  }
}

class ThrowingForwardingFileSystem extends ForwardingFileSystem {
  ThrowingForwardingFileSystem(super.delegate);

  @override
  File file(dynamic path) {
    if (path == 'foo') {
      throw const FileSystemException();
    }
    return delegate.file(path);
  }
}

class FakeFlutterDevice extends Fake implements FlutterDevice {
  FakeVmServiceHost? Function()? vmServiceHost;
  Uri? testUri;
  UpdateFSReport report = UpdateFSReport(success: true, invalidatedSourcesCount: 1);
  Exception? reportError;
  Exception? runColdError;
  Exception? connectError;
  int runHotCode = 0;
  int runColdCode = 0;

  @override
  Duration logFlushDelay = Duration.zero;

  @override
  ResidentCompiler? generator;

  @override
  DevelopmentShaderCompiler get developmentShaderCompiler => const FakeShaderCompiler();

  @override
  TargetPlatform targetPlatform = TargetPlatform.android;

  @override
  Future<Uri>? get vmServiceUri => testUri != null ? Future<Uri>.value(testUri!) : null;

  @override
  FlutterVmService? get vmService => vmServiceHost?.call()?.vmService;

  DevFS? fakeDevFS;

  @override
  DevFS? get devFS => fakeDevFS;

  @override
  set devFS(DevFS? value) {}

  @override
  Device? device;

  @override
  Future<void> stopEchoingDeviceLog() async {}

  @override
  Future<Uri> setupDevFS(String fsName, Directory rootDirectory) async {
    return testUri!;
  }

  @override
  Future<int> runHot({required HotRunner hotRunner, String? route}) async {
    return runHotCode;
  }

  @override
  Future<int> runCold({required ColdRunner coldRunner, String? route}) async {
    if (runColdError != null) {
      throw runColdError!;
    }
    return runColdCode;
  }

  @override
  Future<void> connect({
    required Uri vmServiceUri,
    ReloadSources? reloadSources,
    Restart? restart,
    CompileExpression? compileExpression,
    PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
    required DebuggingOptions debuggingOptions,
  }) async {
    if (connectError != null) {
      throw connectError!;
    }
  }

  @override
  Future<UpdateFSReport> updateDevFS({
    required Uri mainUri,
    String? target,
    AssetBundle? bundle,
    bool bundleFirstUpload = false,
    bool bundleDirty = false,
    bool fullRestart = false,
    String? projectRootPath,
    required String pathToReload,
    required String dillOutputPath,
    required List<Uri> invalidatedFiles,
    required PackageConfig packageConfig,
  }) async {
    if (reportError != null) {
      throw reportError!;
    }
    return report;
  }

  @override
  Future<void> updateReloadStatus(bool wasReloadSuccessful) async {}

  @override
  Future<void> handleHotRestart() async {}
}

class FakeDelegateFlutterDevice extends FlutterDevice {
  FakeDelegateFlutterDevice(
    super.device,
    BuildInfo buildInfo,
    ResidentCompiler residentCompiler,
    this.fakeDevFS, {
    Future<Uri>? vmServiceUri,
  }) : super(
         context: TestFlutterDeviceContext(artifacts: Artifacts.test()),
         targetPlatform: .unsupported,
         buildInfo: buildInfo,
         generator: residentCompiler,
         developmentShaderCompiler: const FakeShaderCompiler(),
       ) {
    this.vmServiceUri = vmServiceUri ?? Future<Uri>.value(testUri);
  }

  @override
  Future<void> connect({
    required Uri vmServiceUri,
    ReloadSources? reloadSources,
    Restart? restart,
    CompileExpression? compileExpression,
    PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
    required DebuggingOptions debuggingOptions,
  }) async {}

  final DevFS fakeDevFS;

  @override
  DevFS? get devFS => fakeDevFS;

  @override
  set devFS(DevFS? value) {}
}

class FakeResidentCompiler extends Fake implements ResidentCompiler {
  CompilerOutput? nextOutput;
  bool didSuppressErrors = false;
  Uri? receivedNativeAssetsYaml;
  bool recompileCalled = false;

  @override
  Future<CompilerOutput?> recompile(
    Uri mainUri,
    List<Uri>? invalidatedFiles, {
    required String outputPath,
    required PackageConfig packageConfig,
    String? projectRootPath,
    required FileSystem fs,
    bool suppressErrors = false,
    bool checkDartPluginRegistry = false,
    File? dartPluginRegistrant,
    Uri? nativeAssetsYaml,
    bool recompileRestart = false,
  }) async {
    recompileCalled = true;
    receivedNativeAssetsYaml = nativeAssetsYaml;
    didSuppressErrors = suppressErrors;
    return nextOutput ?? const CompilerOutput('foo.dill', 0, <Uri>[]);
  }

  @override
  void accept() {}

  @override
  void reset() {}
}

class FakeProjectFileInvalidator extends Fake implements ProjectFileInvalidator {
  @override
  Future<InvalidationResult> findInvalidated({
    required DateTime? lastCompiled,
    required List<Uri> urisToMonitor,
    required String packagesPath,
    required PackageConfig packageConfig,
    bool asyncScanning = false,
  }) async {
    return InvalidationResult(
      packageConfig: packageConfig,
      uris: <Uri>[Uri.parse('file:///hello_world/main.dart')],
    );
  }
}

class FakeDevice extends Fake implements Device {
  FakeDevice({
    this._sdkNameAndVersion = 'Android',
    this._targetPlatform = TargetPlatform.android_arm,
    this._isLocalEmulator = false,
    this.supportsHotRestart = true,
    this.supportsScreenshot = true,
    this.supportsFlutterExit = true,
  });

  final bool _isLocalEmulator;
  final TargetPlatform _targetPlatform;
  final String _sdkNameAndVersion;

  bool disposed = false;
  bool appStopped = false;
  bool failScreenshot = false;

  @override
  bool supportsHotRestart;

  @override
  bool supportsScreenshot;

  @override
  bool supportsFlutterExit;

  @override
  PlatformType get platformType =>
      _targetPlatform == TargetPlatform.web_javascript ? PlatformType.web : PlatformType.android;

  @override
  Future<String> get sdkNameAndVersion async => _sdkNameAndVersion;

  @override
  Future<TargetPlatform> get targetPlatform async => _targetPlatform;

  @override
  Future<bool> get isLocalEmulator async => _isLocalEmulator;

  @override
  String get name => 'FakeDevice';

  @override
  String get displayName => name;

  @override
  Uri? devToolsUri;

  @override
  late DartDevelopmentService dds = FakeDartDevelopmentService();

  @override
  Future<void> dispose() async {
    disposed = true;
  }

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async {
    appStopped = true;
    return true;
  }

  @override
  Future<void> takeScreenshot(File outputFile) async {
    if (failScreenshot) {
      throw Exception();
    }
    outputFile.writeAsBytesSync(List<int>.generate(1024, (int i) => i));
  }

  @override
  FutureOr<DeviceLogReader> getLogReader({ApplicationPackage? app, bool includePastLogs = false}) =>
      NoOpDeviceLogReader(name);

  @override
  DevicePortForwarder portForwarder = const NoOpDevicePortForwarder();
}

class FakeDevFS extends Fake implements DevFS {
  @override
  DateTime? lastCompiled = DateTime(2000);

  @override
  PackageConfig? lastPackageConfig = PackageConfig.empty;

  @override
  List<Uri> sources = <Uri>[];

  @override
  Uri baseUri = Uri();

  @override
  Future<void> destroy() async {}

  @override
  Set<String> assetPathsToEvict = <String>{};

  @override
  Set<String> shaderPathsToEvict = <String>{};

  @override
  bool didUpdateFontManifest = false;

  UpdateFSReport nextUpdateReport = UpdateFSReport(success: true);

  @override
  bool hasSetAssetDirectory = false;

  @override
  Future<Uri> create() async {
    return Uri();
  }

  @override
  void resetLastCompiled() {
    lastCompiled = null;
  }

  @override
  Future<UpdateFSReport> update({
    required Uri mainUri,
    required ResidentCompiler generator,
    required bool trackWidgetCreation,
    required String pathToReload,
    required List<Uri> invalidatedFiles,
    required PackageConfig packageConfig,
    required String dillOutputPath,
    required DevelopmentShaderCompiler shaderCompiler,
    DevFSWriter? devFSWriter,
    String? target,
    AssetBundle? bundle,
    bool bundleFirstUpload = false,
    bool fullRestart = false,
    bool resetCompiler = false,
    String? projectRootPath,
    File? dartPluginRegistrant,
  }) async {
    return nextUpdateReport;
  }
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
