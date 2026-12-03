// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' hide Directory, File;

import 'package:dwds/dwds.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/net.dart';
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
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/drive/web_driver_service.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/isolated/devfs_web.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/web/chrome.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:flutter_tools/src/web/devfs_config.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:package_config/package_config.dart';
import 'package:process/process.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import 'fakes.dart';
import 'test_build_system.dart';

class _TestWebDevFSContext implements WebDevFSContext {
  _TestWebDevFSContext(this.toolContext);

  @override
  final ToolContext toolContext;

  @override
  Artifacts get artifacts => toolContext.artifacts;

  @override
  Cache get cache => toolContext.cache;

  @override
  Config get config => toolContext.config;

  @override
  FlutterVersion get flutterVersion => toolContext.flutterVersion;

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
}

/// Helper function to create a [WebDevFS] with sensible defaults.
WebDevFS createWebDevFS({
  String packagesFilePath = '.dart_tool/package_config.json',
  UrlTunneller? urlTunneller,
  bool useSseForDebugProxy = false,
  bool useSseForDebugBackend = false,
  bool useSseForInjectedClient = false,
  BuildInfo buildInfo = BuildInfo.debug,
  bool enableDwds = false,
  DartDevelopmentServiceConfiguration ddsConfig = const DartDevelopmentServiceConfiguration(),
  Uri? entrypoint,
  ExpressionCompiler? expressionCompiler,
  ChromiumLauncher? chromiumLauncher,
  bool nativeNullAssertions = true,
  WebDevServerConfig webDevServerConfig = const WebDevServerConfig(),
  WebRendererMode webRenderer = WebRendererMode.canvaskit,
  bool isWasm = false,
  bool useLocalCanvasKit = false,
  Directory? rootDirectory,
  bool useDwdsWebSocketConnection = false,
  bool webCrossOriginIsolation = false,
  bool testMode = true,
  required ToolContext toolContext,
  Map<String, String> webDefines = const <String, String>{},
}) {
  final FileSystem fs = toolContext.fs;
  return WebDevFS(
    packagesFilePath: packagesFilePath,
    urlTunneller: urlTunneller,
    buildInfo: buildInfo,
    enableDwds: enableDwds,
    ddsConfig: ddsConfig,
    entrypoint: entrypoint ?? fs.file('lib/main.dart').uri,
    expressionCompiler: expressionCompiler,
    chromiumLauncher: chromiumLauncher,
    useLocalCanvasKit: useLocalCanvasKit,
    rootDirectory: rootDirectory ?? fs.currentDirectory,
    useDwdsWebSocketConnection: useDwdsWebSocketConnection,
    context: _TestWebDevFSContext(toolContext),
    testMode: testMode,
    webConfig: WebDebugConfig(
      useSseForDebugProxy: useSseForDebugProxy,
      useSseForDebugBackend: useSseForDebugBackend,
      useSseForInjectedClient: useSseForInjectedClient,
      nativeNullAssertions: nativeNullAssertions,
      devServerConfig: webDevServerConfig,
      renderer: webRenderer,
      useWasm: isWasm,
      crossOriginIsolation: webCrossOriginIsolation,
      webDefines: webDefines,
    ),
  );
}

/// A fake [HttpServer] for testing.
class FakeHttpServer extends Fake implements HttpServer {
  bool closed = false;

  @override
  Future<void> close({bool force = false}) async {
    closed = true;
  }
}

/// A fake [ResidentCompiler] for testing.
class FakeResidentCompiler extends Fake implements ResidentCompiler {
  CompilerOutput? output;

  @override
  void addFileSystemRoot(String root) {}

  @override
  Future<CompilerOutput?> recompile(
    Uri mainUri,
    List<Uri>? invalidatedFiles, {
    String? outputPath,
    PackageConfig? packageConfig,
    String? projectRootPath,
    FileSystem? fs,
    bool suppressErrors = false,
    bool checkDartPluginRegistry = false,
    File? dartPluginRegistrant,
    Uri? nativeAssetsYaml,
    bool recompileRestart = false,
  }) async {
    return output;
  }
}

/// A fake [DevelopmentShaderCompiler] for testing.
class FakeShaderCompiler implements DevelopmentShaderCompiler {
  const FakeShaderCompiler({this.returnNull = false});

  final bool returnNull;

  @override
  void configureCompiler(TargetPlatform? platform) {}

  @override
  Future<DevFSContent?> recompileShader(DevFSContent inputShader) async {
    if (returnNull) {
      return null;
    }
    final String source = utf8.decode(await inputShader.contentsAsBytes());
    return DevFSStringContent('compiled_shader: $source');
  }

  @override
  bool areDependenciesModified(DevFSContent shaderContent) => false;
}

/// A fake [AssetBundle] for testing.
class FakeAssetBundle extends Fake implements AssetBundle {
  @override
  final Map<String, AssetBundleEntry> entries = <String, AssetBundleEntry>{};
}

/// A fake [Dwds] service for testing.
class FakeDwds extends Fake implements Dwds {
  FakeDwds(Iterable<AppConnection> connectedAppsIterable)
    : connectedApps = Stream<AppConnection>.fromIterable(connectedAppsIterable);

  @override
  final Stream<AppConnection> connectedApps;

  @override
  Future<DebugConnection> debugConnection(AppConnection appConnection) =>
      Future<DebugConnection>.value(FakeDebugConnection());
}

/// A fake [AppConnection] for testing.
class FakeAppConnection extends Fake implements AppConnection {
  @override
  void runMain() {}
}

/// A fake [DebugConnection] for testing.
class FakeDebugConnection extends Fake implements DebugConnection {
  FakeDebugConnection({this.uri = 'http://foo'});

  @override
  final String uri;
}

/// A fake [vm_service.VmService] for testing.
class FakeVmService extends Fake implements vm_service.VmService {}

/// Shared strict test context for [WebDriverService].
class TestWebDriverServiceContext implements WebDriverServiceContext {
  TestWebDriverServiceContext({this._flutterRoot = '', ToolContext? toolContext, this._xcode})
    : toolContext = toolContext ?? FakeToolContext();

  final String _flutterRoot;
  final Xcode? _xcode;

  @override
  final ToolContext toolContext;

  @override
  Analytics get analytics => const NoOpAnalytics();

  @override
  late final ApplicationPackageFactory applicationPackageFactory = FlutterApplicationPackageFactory(
    androidSdkBuilder: () => null,
    plistParserBuilder: FakePlistParser.new,
    templateLocator: const TemplateLocator(flutterRoot: ''),
    toolContext: toolContext,
  );

  @override
  Artifacts get artifacts => toolContext.artifacts;

  @override
  late final AssetBundleFactory assetBundleFactory = AssetBundleFactory.defaultInstance(
    fileSystem: fs,
    flutterRoot: _flutterRoot,
    logger: logger,
    platform: platform,
  );

  @override
  final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true));

  @override
  BuildTargets get buildTargets => const BuildTargetsImpl();

  @override
  Cache get cache => toolContext.cache;

  @override
  Config get config => toolContext.config;

  @override
  final FeatureFlags featureFlags = TestFeatureFlags(isWebEnabled: true);

  @override
  FlutterHookRunner? get flutterHookRunner => null;

  @override
  FlutterVersion get flutterVersion => toolContext.flutterVersion;

  @override
  FileSystem get fs => toolContext.fs;

  @override
  Logger get logger => toolContext.logger;

  @override
  OperatingSystemUtils get os => toolContext.os;

  @override
  OutputPreferences get outputPreferences => toolContext.outputPreferences;

  @override
  Platform get platform => toolContext.platform;

  @override
  ProcessManager get processManager => toolContext.processManager;

  @override
  ProcessUtils get processUtils => toolContext.processUtils;

  @override
  FlutterProjectFactory get projectFactory => toolContext.projectFactory;

  @override
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;

  @override
  SystemClock get systemClock => toolContext.systemClock;

  @override
  AnsiTerminal get terminal => toolContext.terminal;

  @override
  VisualStudio get visualStudio => VisualStudio(toolContext: toolContext);

  @override
  late final Xcode xcode = _xcode ?? FakeXcode();
}
