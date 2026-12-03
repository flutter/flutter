// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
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
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_cold.dart';
import 'package:flutter_tools/src/run_hot.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:flutter_tools/src/web/web_runner.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:package_config/package_config.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../src/fake_process_manager.dart';
import '../src/fake_vm_services.dart';
import '../src/fakes.dart';

class TestFlutterDeviceContext implements FlutterDeviceContext {
  TestFlutterDeviceContext({
    this._artifacts,
    this._config,
    this._flutterVersion,
    this._fs,
    this._logger,
    this._os,
    this._platform,
    this._processManager,
    this._projectFactory,
    this._shutdownHooks,
  });

  final Artifacts? _artifacts;
  final Config? _config;
  final FlutterVersion? _flutterVersion;
  final FileSystem? _fs;
  final Logger? _logger;
  final OperatingSystemUtils? _os;
  final Platform? _platform;
  final ProcessManager? _processManager;
  final FlutterProjectFactory? _projectFactory;
  final ShutdownHooks? _shutdownHooks;

  @override
  late final Artifacts artifacts = _artifacts ?? Artifacts.test();

  @override
  late final Config config = _config ?? FakeConfig();

  @override
  late final FlutterVersion flutterVersion = _flutterVersion ?? FakeFlutterVersion();

  @override
  late final FileSystem fs = _fs ?? MemoryFileSystem.test();

  @override
  late final Logger logger = _logger ?? BufferLogger.test();

  @override
  late final OperatingSystemUtils os = _os ?? FakeOperatingSystemUtils();

  @override
  late final Platform platform = _platform ?? FakePlatform();

  @override
  late final ProcessManager processManager = _processManager ?? FakeProcessManager.any();

  @override
  late final FlutterProjectFactory projectFactory =
      _projectFactory ??
      FlutterProjectFactory(
        config: config,
        featureFlags: TestFeatureFlags(),
        fileSystem: fs,
        logger: logger,
        plistParser: FakePlistParser(),
        xcode: FakeXcode(),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      );

  @override
  late final ShutdownHooks shutdownHooks = _shutdownHooks ?? ShutdownHooks();
}

class TestResidentRunnerContext extends TestFlutterDeviceContext
    implements ResidentRunnerContext, VisualStudioContext {
  TestResidentRunnerContext({
    Analytics? analytics,
    this._applicationPackageFactory,
    super.artifacts,
    this._assetBundleFactory,
    this._buildSystem,
    BuildTargets? buildTargets,
    this._cache,
    super.config,
    FeatureFlags? featureFlags,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    this._outputPreferences,
    super.platform,
    super.processManager,
    this._processUtils,
    super.projectFactory,
    super.shutdownHooks,
    this._terminal,
    this._visualStudio,
    this.xcode,
  }) : analytics = analytics ?? const NoOpAnalytics(),
       buildTargets = buildTargets ?? const BuildTargetsImpl(),
       featureFlags = featureFlags ?? TestFeatureFlags();

  final ApplicationPackageFactory? _applicationPackageFactory;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final Cache? _cache;
  final OutputPreferences? _outputPreferences;
  final ProcessUtils? _processUtils;
  final AnsiTerminal? _terminal;
  final VisualStudio? _visualStudio;

  @override
  final Analytics analytics;

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      FlutterApplicationPackageFactory(
        context: TestFlutterApplicationPackageFactoryContext(
          cache: cache,
          config: config,
          fs: fs,
          logger: logger,
          os: os,
          platform: platform,
          processManager: processManager,
          processUtils: processUtils,
          projectFactory: projectFactory,
          templatePathProvider: TemplatePathProvider(flutterRoot: cache.flutterRoot),
        ),
      );

  @override
  late final AssetBundleFactory assetBundleFactory =
      _assetBundleFactory ??
      AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: cache.flutterRoot,
        logger: logger,
        platform: platform,
      );

  @override
  late final BuildSystem buildSystem =
      _buildSystem ?? FlutterBuildSystem(fileSystem: fs, logger: logger, platform: platform);

  @override
  final BuildTargets buildTargets;

  @override
  late final Cache cache = _cache ?? FakeCache(fileSystem: fs);

  @override
  final FeatureFlags featureFlags;

  @override
  late final OutputPreferences outputPreferences = _outputPreferences ?? OutputPreferences.test();

  @override
  late final ProcessUtils processUtils =
      _processUtils ?? ProcessUtils(processManager: processManager, logger: logger);

  @override
  late final AnsiTerminal terminal =
      _terminal ?? AnsiTerminal(stdio: FakeStdio(), platform: platform);

  @override
  late final VisualStudio visualStudio = _visualStudio ?? VisualStudio(context: this);

  @override
  final Xcode? xcode;
}

class TestFlutterApplicationPackageFactoryContext
    implements FlutterApplicationPackageFactoryContext {
  TestFlutterApplicationPackageFactoryContext({
    AndroidSdk? androidSdk,
    this._cache,
    this._config,
    this._fs,
    this._logger,
    this._os,
    this._platform,
    PlistParser? plistParser,
    this._processManager,
    this._processUtils,
    this._projectFactory,
    TemplatePathProvider? templatePathProvider,
  }) : androidSdkLocator = AndroidSdkLocator.fixed(androidSdk),
       plistParser = plistParser ?? FakePlistParser(),
       templatePathProvider = templatePathProvider ?? const TemplatePathProvider(flutterRoot: '');

  final Cache? _cache;
  final Config? _config;
  final FileSystem? _fs;
  final Logger? _logger;
  final OperatingSystemUtils? _os;
  final Platform? _platform;
  final ProcessManager? _processManager;
  final ProcessUtils? _processUtils;
  final FlutterProjectFactory? _projectFactory;

  @override
  final AndroidSdkLocator androidSdkLocator;

  @override
  final PlistParser plistParser;

  @override
  final TemplatePathProvider templatePathProvider;

  @override
  late final Cache cache = _cache ?? FakeCache(fileSystem: fs);

  @override
  late final Config config = _config ?? FakeConfig();

  @override
  late final FileSystem fs = _fs ?? MemoryFileSystem.test();

  @override
  late final Logger logger = _logger ?? BufferLogger.test();

  @override
  late final OperatingSystemUtils os = _os ?? FakeOperatingSystemUtils();

  @override
  late final Platform platform = _platform ?? FakePlatform();

  @override
  late final ProcessManager processManager = _processManager ?? FakeProcessManager.any();

  @override
  late final ProcessUtils processUtils =
      _processUtils ?? ProcessUtils(processManager: processManager, logger: logger);

  @override
  late final FlutterProjectFactory projectFactory =
      _projectFactory ??
      FlutterProjectFactory(
        config: config,
        featureFlags: TestFeatureFlags(),
        fileSystem: fs,
        logger: logger,
        plistParser: plistParser,
        xcode: FakeXcode(),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      );
}

class TestWebRunnerContext extends TestResidentRunnerContext implements WebRunnerContext {
  TestWebRunnerContext({
    super.analytics,
    super.applicationPackageFactory,
    super.artifacts,
    super.assetBundleFactory,
    super.buildSystem,
    super.buildTargets,
    super.cache,
    super.config,
    super.featureFlags,
    this.flutterHookRunner,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.processManager,
    super.processUtils,
    super.projectFactory,
    super.shutdownHooks,
    SystemClock? systemClock,
    super.terminal,
    super.visualStudio,
    super.xcode,
  }) : systemClock = systemClock ?? const SystemClock();

  @override
  final FlutterHookRunner? flutterHookRunner;

  @override
  final SystemClock systemClock;
}

HotRunner createHotRunner(
  List<FlutterDevice> flutterDevices, {
  required DebuggingOptions debuggingOptions,
  required String target,
  Analytics? analytics,
  File? applicationBinary,
  ApplicationPackageFactory? applicationPackageFactory,
  Artifacts? artifacts,
  AssetBundleFactory? assetBundleFactory,
  bool benchmarkMode = false,
  BuildSystem? buildSystem,
  BuildTargets? buildTargets,
  Cache? cache,
  Config? config,
  FlutterHookRunner? dartBuilder,
  String? dillOutputPath,
  FeatureFlags? featureFlags,
  FlutterVersion? flutterVersion,
  FileSystem? fs,
  bool hostIsIde = false,
  HotRunnerConfig? hotRunnerConfig,
  Logger? logger,
  bool machine = false,
  String? nativeAssetsYamlFile,
  OperatingSystemUtils? os,
  OutputPreferences? outputPreferences,
  Platform? platform,
  ProcessManager? processManager,
  ProjectFileInvalidator? projectFileInvalidator,
  FlutterProjectFactory? projectFactory,
  String? projectRootPath,
  ReassembleHelper? reassembleHelper,
  ReloadSourcesHelper reloadSourcesHelper = defaultReloadSourcesHelper,
  ShutdownHooks? shutdownHooks,
  bool stayResident = true,
  StopwatchFactory stopwatchFactory = const StopwatchFactory(),
  AnsiTerminal? terminal,
  Xcode? xcode,
}) {
  return HotRunner(
    flutterDevices,
    context: TestResidentRunnerContext(
      analytics: analytics,
      applicationPackageFactory: applicationPackageFactory,
      artifacts: artifacts,
      assetBundleFactory: assetBundleFactory,
      buildSystem: buildSystem,
      buildTargets: buildTargets,
      cache: cache,
      config: config,
      featureFlags: featureFlags,
      flutterVersion: flutterVersion,
      fs: fs,
      logger: logger,
      os: os,
      outputPreferences: outputPreferences,
      platform: platform,
      processManager: processManager,
      projectFactory: projectFactory,
      shutdownHooks: shutdownHooks,
      terminal: terminal,
      xcode: xcode,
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
  Artifacts? artifacts,
  AssetBundleFactory? assetBundleFactory,
  bool awaitFirstFrameWhenTracing = true,
  BuildSystem? buildSystem,
  BuildTargets? buildTargets,
  Cache? cache,
  Config? config,
  FlutterHookRunner? dartBuilder,
  FeatureFlags? featureFlags,
  FlutterVersion? flutterVersion,
  FileSystem? fs,
  Logger? logger,
  bool machine = false,
  OperatingSystemUtils? os,
  OutputPreferences? outputPreferences,
  Platform? platform,
  ProcessManager? processManager,
  FlutterProjectFactory? projectFactory,
  ShutdownHooks? shutdownHooks,
  bool stayResident = true,
  AnsiTerminal? terminal,
  bool traceStartup = false,
  Xcode? xcode,
}) {
  return ColdRunner(
    flutterDevices,
    context: TestResidentRunnerContext(
      analytics: analytics,
      applicationPackageFactory: applicationPackageFactory,
      artifacts: artifacts,
      assetBundleFactory: assetBundleFactory,
      buildSystem: buildSystem,
      buildTargets: buildTargets,
      cache: cache,
      config: config,
      featureFlags: featureFlags,
      flutterVersion: flutterVersion,
      fs: fs,
      logger: logger,
      os: os,
      outputPreferences: outputPreferences,
      platform: platform,
      processManager: processManager,
      projectFactory: projectFactory,
      shutdownHooks: shutdownHooks,
      terminal: terminal,
      xcode: xcode,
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
        context: TestFlutterDeviceContext(),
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
         context: TestFlutterDeviceContext(),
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
