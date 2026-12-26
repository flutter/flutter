// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

import 'package:dwds/dwds.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/dds.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/tools/shader_compiler.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/isolated/devfs_web.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/isolated/web_flutter_device.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:flutter_tools/src/web/chrome.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:flutter_tools/src/web/web_device.dart';
import 'package:package_config/package_config.dart';
import 'package:test/fake.dart';
import 'package:vm_service/vm_service.dart' as vm_service;
import 'package:webkit_inspection_protocol/webkit_inspection_protocol.dart';

import '../src/fake_process_manager.dart';
import '../src/fake_vm_services.dart';
import '../src/fake_web_devfs.dart' show FakeShaderCompiler;
import '../src/fakes.dart' show FakePlistParser, FakeToolContext;
import '../src/package_config.dart';
import 'resident_runner_helpers.dart' show TestFlutterDeviceFactoryContext;

export '../src/fake_web_devfs.dart' show FakeShaderCompiler;

typedef JsonRpcLoopback = ({
  Future<void> Function() close,
  FakeDebugConnection debugConnection,
  StreamController<String> input,
  List<Map<String, Object?>> responses,
  vm_service.VmService vmService,
});

typedef WebDeviceHarness = ({
  AssetBundleFactory assetBundleFactory,
  ApplicationPackageFactory packageFactory,
  ToolContext toolContext,
  WebFlutterDevice webDevice,
});

void setUpWebProject(MemoryFileSystem fileSystem) {
  fileSystem.file('pubspec.yaml').writeAsStringSync('name: my_app\n');
  writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
  fileSystem.file(fileSystem.path.join('lib', 'main.dart')).createSync(recursive: true);
  fileSystem.file(fileSystem.path.join('web', 'index.html')).createSync(recursive: true);
}

WebDeviceHarness createWebDeviceHarness({
  required BuildInfo buildInfo,
  required WebDevFS devFS,
  required Device device,
  required FileSystem fileSystem,
  required Logger logger,
  Config? config,
  ResidentCompiler? generator,
  Map<String, Object?> platformArgs = const <String, Object?>{},
  WebDebugConfig webConfig = const WebDebugConfig(),
}) {
  final toolContext = FakeToolContext(
    config: config,
    fs: fileSystem,
    logger: logger,
    processManager: FakeProcessManager.any(),
    systemClock: SystemClock.fixed(DateTime(2001)),
  );
  final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
  final webDevice = WebFlutterDevice(
    device,
    buildInfo: buildInfo,
    context: TestFlutterDeviceFactoryContext(toolContext: toolContext),
    developmentShaderCompiler: const FakeShaderCompiler(),
    flutterProject: projectFactory.fromDirectory(fs.currentDirectory),
    generator: generator,
    platformArgs: platformArgs,
    targetPlatform: TargetPlatform.web_javascript,
    templateRenderer: const MustacheTemplateRenderer(),
    webConfig: webConfig,
  )..devFS = devFS;
  return (
    assetBundleFactory: AssetBundleFactory.defaultInstance(
      fileSystem: fileSystem,
      flutterRoot: '',
      logger: logger,
      platform: FakePlatform(),
    ),
    packageFactory: FlutterApplicationPackageFactory(
      androidSdkBuilder: () => null,
      plistParserBuilder: FakePlistParser.new,
      templateLocator: const TemplateLocator(flutterRoot: ''),
      toolContext: toolContext,
    ),
    toolContext: toolContext,
    webDevice: webDevice,
  );
}

GoogleChromeDevice createChromeDevice({
  required FakeChromeTab chromeTab,
  required FileSystem fileSystem,
  required Logger logger,
}) {
  final chromiumLauncher = TestChromiumLauncher();
  chromiumLauncher.setInstance(
    Chromium(
      1,
      FakeChromeConnection()..tabs.add(chromeTab),
      chromiumLauncher: chromiumLauncher,
      process: FakeProcess(),
      logger: logger,
    ),
  );
  return GoogleChromeDevice(
    fileSystem: fileSystem,
    chromiumLauncher: chromiumLauncher,
    logger: logger,
    platform: FakePlatform(),
    processManager: FakeProcessManager.any(),
  );
}

JsonRpcLoopback createJsonRpcLoopback({
  required String uri,
  String? devToolsUri,
  Future<Map<String, Object?>?> Function(String method, Map<String, Object?>? params)? onMethod,
}) {
  final input = StreamController<String>();
  final output = StreamController<String>.broadcast();
  final responses = <Map<String, Object?>>[];
  final StreamSubscription<String> outputSub = output.stream.listen((String data) async {
    final decoded = json.decode(data) as Map<String, Object?>;
    final method = decoded['method'] as String?;
    if (method == null) {
      responses.add(decoded);
      return;
    }
    final Map<String, Object?>? customResult = await onMethod?.call(
      method,
      decoded['params'] as Map<String, Object?>?,
    );
    if (!input.isClosed) {
      input.add(
        json.encode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': decoded['id'],
          'result': customResult ?? <String, Object>{'type': 'Success'},
        }),
      );
    }
  });
  final vmService = vm_service.VmService(input.stream, output.add);
  return (
    close: () async {
      await outputSub.cancel();
      await input.close();
      await output.close();
    },
    debugConnection: FakeDebugConnection()
      ..customVmService = vmService
      ..uri = uri
      ..devToolsUri = devToolsUri,
    input: input,
    responses: responses,
    vmService: vmService,
  );
}

class FakeWebDevice extends Fake implements WebDevice {
  @override
  String name = 'FakeWebDevice';
  @override
  String get displayName => name;
  @override
  Uri? devToolsUri;
  @override
  final DartDevelopmentService dds = FakeDartDevelopmentService();
  @override
  bool get supportsHotRestart => true;
  @override
  Future<TargetPlatform> get targetPlatform async => TargetPlatform.web_javascript;
  @override
  Future<bool> get isLocalEmulator async => false;
  @override
  Future<String> get sdkNameAndVersion async => 'Flutter Tools';

  int disposeCount = 0;
  Map<String, Object?>? lastPlatformArgs;
  void Function()? onStartApp;
  DeviceLogReader? _logReader;

  @override
  DeviceLogReader getLogReader({ApplicationPackage? app, bool includePastLogs = false}) =>
      _logReader ??= WebDeviceLogReader(app?.name);

  @override
  Future<LaunchResult> startApp(
    ApplicationPackage? package, {
    DebuggingOptions? debuggingOptions,
    String? mainPath,
    Map<String, Object?>? platformArgs,
    bool prebuiltApplication = false,
    String? route,
    String? userIdentifier,
  }) async {
    onStartApp?.call();
    lastPlatformArgs = platformArgs;
    return LaunchResult.succeeded();
  }

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async => true;
  @override
  Future<void> dispose() async {
    disposeCount += 1;
    await _logReader?.dispose();
  }
}

class FakeDebugConnection extends Fake implements DebugConnection {
  late FakeVmServiceHost Function() fakeVmServiceHost;
  vm_service.VmService? customVmService;
  @override
  vm_service.VmService get vmService => customVmService ?? fakeVmServiceHost().vmService.service;
  @override
  late String uri;
  @override
  String? devToolsUri;
  @override
  String? dtdUri;
  final completer = Completer<void>();
  @override
  Future<void> get onDone => completer.future;
}

class FakeWebDevFS extends Fake implements WebDevFS {
  FakeWebDevFS({this.defaultResultBuilder});

  final ConnectionResult Function()? defaultResultBuilder;
  bool autoConnect = true;
  void Function()? onConnect;
  final resultCompleter = Completer<ConnectionResult?>();
  UpdateFSReport report = UpdateFSReport(success: true);

  Uri? mainUri;
  bool wasMarkedReady = false;
  bool wasDestroyed = false;
  bool connectCalled = false;
  bool? lastUseDebugExtension;
  final resetCompilerHistory = <bool>[];
  final fullRestartHistory = <bool>[];

  @override
  List<Uri> sources = <Uri>[];
  @override
  Uri baseUri = Uri.parse('http://localhost:12345');
  @override
  DateTime? lastCompiled = DateTime(2000);
  @override
  PackageConfig? lastPackageConfig = PackageConfig.empty;
  @override
  final assetPathsToEvict = <String>{};
  @override
  final shaderPathsToEvict = <String>{};
  @override
  bool didUpdateFontManifest = false;
  @override
  bool hasSetAssetDirectory = false;

  @override
  Future<Uri> create() async => baseUri;
  @override
  void markReady() => wasMarkedReady = true;
  @override
  Future<void> destroy() async => wasDestroyed = true;
  @override
  void resetLastCompiled() => lastCompiled = null;

  @override
  Future<UpdateFSReport> update({
    required String dillOutputPath,
    required ResidentCompiler generator,
    required List<Uri> invalidatedFiles,
    required Uri mainUri,
    required PackageConfig packageConfig,
    required String pathToReload,
    required DevelopmentShaderCompiler shaderCompiler,
    required bool trackWidgetCreation,
    AssetBundle? bundle,
    bool bundleFirstUpload = false,
    File? dartPluginRegistrant,
    DevFSWriter? devFSWriter,
    bool fullRestart = false,
    String? projectRootPath,
    bool resetCompiler = false,
    String? target,
  }) async {
    this.mainUri = mainUri;
    resetCompilerHistory.add(resetCompiler);
    fullRestartHistory.add(fullRestart);
    return report;
  }

  @override
  Future<ConnectionResult?> connect(
    bool useDebugExtension, {
    VmServiceFactory vmServiceFactory = createVmServiceDelegate,
  }) async {
    connectCalled = true;
    lastUseDebugExtension = useDebugExtension;
    onConnect?.call();
    if (autoConnect && !resultCompleter.isCompleted) {
      if (defaultResultBuilder?.call() case final ConnectionResult resolved) {
        resultCompleter.complete(resolved);
      }
    }
    return resultCompleter.future;
  }
}

class FakeChromeConnection extends Fake implements ChromeConnection {
  final tabs = <ChromeTab>[];
  @override
  Future<ChromeTab> getTab(bool Function(ChromeTab tab) accept, {Duration? retryFor}) async =>
      tabs.firstWhere(accept);
  @override
  void close() {}
}

class FakeChromeTab extends Fake implements ChromeTab {
  FakeChromeTab(this.url, {this._connectException});
  @override
  final String url;
  final Exception? _connectException;
  final connection = FakeWipConnection();
  @override
  Future<WipConnection> connect({Function? onError}) async =>
      _connectException != null ? throw _connectException : connection;
}

class FakeWipConnection extends Fake implements WipConnection {
  final commands = <Map<String, Object?>>[];
  bool wasClosed = false;
  @override
  Future<WipResponse> sendCommand(String method, [Map<String, Object?>? params]) async {
    commands.add(<String, Object?>{'method': method, 'params': params});
    return WipResponse(<String, Object?>{'id': 0, 'result': <String, Object?>{}});
  }

  @override
  Future<void> close() async => wasClosed = true;
}

class TestChromiumLauncher extends Fake implements ChromiumLauncher {
  var _hasInstance = false;
  void setInstance(Chromium chromium) {
    _hasInstance = true;
    currentCompleter.complete(chromium);
  }

  @override
  Completer<Chromium> currentCompleter = Completer<Chromium>();
  @override
  bool canFindExecutable() => true;
  @override
  Future<Chromium> get connectedInstance => currentCompleter.future;
  @override
  String findExecutable() => 'chrome';
  @override
  bool get hasChromeInstance => _hasInstance;
  @override
  Future<Chromium> launch(
    String url, {
    Directory? cacheDir,
    int? debugPort,
    bool headless = false,
    bool skipCheck = false,
    List<String> webBrowserFlags = const <String>[],
    bool webBrowserDefaultFlags = true,
    List<String> webBrowserOmitFlags = const <String>[],
  }) => currentCompleter.future;
}

class FakeDartDevelopmentService extends Fake implements DartDevelopmentService {
  @override
  Uri? get dtdUri => null;
  @override
  Future<void> handleHotRestart(FlutterDevice? device) async {}
  @override
  Future<void> shutdown() async {}
}
