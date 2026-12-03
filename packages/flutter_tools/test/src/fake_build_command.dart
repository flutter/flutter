// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/build.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/application_package.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'android_common.dart';
import 'contexts.dart';
import 'fake_process_manager.dart';
import 'fakes.dart';

class TestBuildCommandContext extends TestPubAndToolingCommandContext
    implements BuildCommandContext {
  TestBuildCommandContext({
    this._androidBuilder,
    this._androidSdk,
    this._applicationPackageFactory,
    this._artifacts,
    this._botDetector,
    this._buildSystem,
    this._buildTargets,
    this._extensionBuildManager,
    this._processManager,
    this._processUtils,
    this._terminal,
    this._visualStudio,
    this._xcode,
    this._xcodeProjectInterpreter,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.cocoaPods,
    super.config,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.gradleUtils,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.plistParser,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.pub,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templatePathProvider,
    super.templateRenderer,
    super.toolContext,
    super.userMessages,
  });

  final AndroidBuilder? _androidBuilder;
  final AndroidSdk? _androidSdk;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final Artifacts? _artifacts;
  final BotDetector? _botDetector;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final ExtensionBuildManager? _extensionBuildManager;
  final ProcessManager? _processManager;
  final ProcessUtils? _processUtils;
  final AnsiTerminal? _terminal;
  final VisualStudio? _visualStudio;
  final Xcode? _xcode;
  final XcodeProjectInterpreter? _xcodeProjectInterpreter;

  @override
  late final AndroidBuilder androidBuilder = _androidBuilder ?? FakeAndroidBuilder();

  @override
  AndroidSdk? get androidSdk => _androidSdk;

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      FakeIOSApplicationPackageFactory(
        templatePathProvider: templatePathProvider,
        toolContext: toolContext,
      );

  @override
  late final Artifacts artifacts = _artifacts ?? Artifacts.test();

  @override
  late final BotDetector botDetector = _botDetector ?? const FakeBotDetector(false);

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  late final BuildTargets buildTargets = _buildTargets ?? const BuildTargetsImpl();

  @override
  late final ExtensionBuildManager extensionBuildManager =
      _extensionBuildManager ??
      ExtensionBuildManager(
        extensionManager: FakeExtensionManager(),
        featureFlags: featureFlags,
        logger: logger,
      );

  @override
  late final ProcessManager processManager = _processManager ?? FakeProcessManager.empty();

  @override
  late final ProcessUtils processUtils =
      _processUtils ?? ProcessUtils(processManager: processManager, logger: logger);

  @override
  late final AnsiTerminal terminal = _terminal ?? AnsiTerminal(platform: platform, stdio: stdio);

  @override
  VisualStudio get visualStudio => _visualStudio ?? VisualStudio(toolContext: toolContext);

  @override
  late final Xcode xcode = _xcode ?? FakeXcode();

  @override
  late final XcodeProjectInterpreter xcodeProjectInterpreter =
      _xcodeProjectInterpreter ?? FakeXcodeProjectInterpreter();
}

BuildCommand createFakeBuildCommand({
  Analytics? analytics,
  AndroidBuilder? androidBuilder,
  AndroidSdk? androidSdk,
  ApplicationPackageFactory? applicationPackageFactory,
  Artifacts? artifacts,
  BuildSystem? buildSystem,
  Cache? cache,
  Config? config,
  ExtensionBuildManager? extensionBuildManager,
  FeatureFlags? featureFlags,
  FileSystem? fileSystem,
  FileSystemUtils? fileSystemUtils,
  FlutterVersion? flutterVersion,
  Logger? logger,
  OperatingSystemUtils? osUtils,
  Platform? platform,
  PlistParser? plistParser,
  ProcessManager? processManager,
  ProcessUtils? processUtils,
  TemplatePathProvider? templatePathProvider,
  TemplateRenderer? templateRenderer,
  AnsiTerminal? terminal,
  ToolContext? toolContext,
  bool verboseHelp = false,
  Xcode? xcode,
  XcodeProjectInterpreter? xcodeProjectInterpreter,
}) {
  final FileSystem fs = fileSystem ?? MemoryFileSystem.test();
  final Platform targetPlatform = platform ?? FakePlatform();
  final Logger targetLogger = logger ?? BufferLogger.test();
  final ProcessManager targetProcessManager = processManager ?? FakeProcessManager.any();
  final OperatingSystemUtils targetOsUtils = osUtils ?? FakeOperatingSystemUtils();
  final FeatureFlags targetFeatureFlags = featureFlags ?? TestFeatureFlags();
  final appleCtx = FakeAppleContext(
    plistParser: plistParser ?? FakePlistParser(),
    xcode: xcode ?? FakeXcode(),
    xcodeProjectInterpreter: xcodeProjectInterpreter,
  );
  final Cache targetCache = cache ?? FakeCache();
  final TemplatePathProvider targetTemplatePathProvider =
      templatePathProvider ?? TemplatePathProvider(flutterRoot: targetCache.flutterRoot);
  final ToolContext targetToolContext =
      toolContext ??
      FakeToolContext(
        artifacts: artifacts ?? FakeArtifacts(),
        cache: targetCache,
        config: config ?? FakeConfig(),
        fs: fs,
        flutterVersion: flutterVersion ?? FakeFlutterVersion(),
        logger: targetLogger,
        os: targetOsUtils,
        platform: targetPlatform,
        processManager: targetProcessManager,
        processUtils:
            processUtils ??
            ProcessUtils(processManager: targetProcessManager, logger: targetLogger),
        projectFactory: FlutterProjectFactory(
          config: config ?? FakeConfig(),
          featureFlags: targetFeatureFlags,
          fileSystem: fs,
          logger: targetLogger,
          plistParser: appleCtx.plistParser,
          xcode: appleCtx.xcode,
          xcodeProjectInterpreter: appleCtx.xcodeProjectInterpreter,
        ),
        terminal: terminal ?? FakeTerminal(),
      );
  final ApplicationPackageFactory packageFactory =
      applicationPackageFactory ??
      FakeIOSApplicationPackageFactory(
        templatePathProvider: targetTemplatePathProvider,
        toolContext: targetToolContext,
      );
  final context = TestBuildCommandContext(
    analytics: analytics,
    androidBuilder: androidBuilder ?? FakeAndroidBuilder(),
    androidContext: FakeAndroidContext(androidSdk: androidSdk),
    androidSdk: androidSdk,
    appleContext: appleCtx,
    applicationPackageFactory: packageFactory,
    artifacts: targetToolContext.artifacts,
    buildSystem: buildSystem ?? FakeBuildSystem(),
    cocoaPods: appleCtx.cocoaPods,
    extensionBuildManager: extensionBuildManager,
    featureFlags: targetFeatureFlags,
    fileSystemUtils: fileSystemUtils,
    plistParser: appleCtx.plistParser,
    processManager: targetToolContext.processManager,
    processUtils: processUtils ?? targetToolContext.processUtils,
    templatePathProvider: targetTemplatePathProvider,
    templateRenderer: templateRenderer ?? FakeTemplateRenderer(),
    terminal: terminal ?? targetToolContext.terminal,
    toolContext: targetToolContext,
    xcode: appleCtx.xcode,
    xcodeProjectInterpreter: appleCtx.xcodeProjectInterpreter,
  );
  return BuildCommand(context: context, verboseHelp: verboseHelp);
}

class FakeIOSApplicationPackageFactory extends Fake implements ApplicationPackageFactory {
  FakeIOSApplicationPackageFactory({required this.templatePathProvider, required this.toolContext});

  final TemplatePathProvider templatePathProvider;
  final ToolContext toolContext;

  @override
  Future<ApplicationPackage?> getPackageForPlatform(
    TargetPlatform platform, {
    BuildInfo? buildInfo,
    File? applicationBinary,
  }) async {
    if (platform != TargetPlatform.ios) {
      return null;
    }
    final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
    final FlutterProject project = projectFactory.fromDirectory(fs.currentDirectory);
    if (!project.ios.exists) {
      return null;
    }
    return BuildableIOSApp(
      project.ios,
      'com.example.test',
      'Runner',
      context: _FakeBuildableIOSAppContext(
        templatePathProvider: templatePathProvider,
        toolContext: toolContext,
      ),
    );
  }
}

class _FakeBuildableIOSAppContext implements BuildableIOSAppContext {
  _FakeBuildableIOSAppContext({required this.templatePathProvider, required this.toolContext});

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
  Platform get platform => toolContext.platform;

  @override
  final TemplatePathProvider templatePathProvider;
}
