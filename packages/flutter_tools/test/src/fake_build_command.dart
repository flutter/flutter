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
    implements BuildCommandContext, VisualStudioContext {
  TestBuildCommandContext({
    this._androidBuilder,
    AndroidSdk? androidSdk,
    AndroidSdkLocator? androidSdkLocator,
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
    super.userMessages,
  }) : assert(
         androidSdk == null || androidSdkLocator == null,
         'Cannot provide both androidSdk and androidSdkLocator.',
       ),
       androidSdkLocator = androidSdkLocator ?? AndroidSdkLocator.fixed(androidSdk);

  final AndroidBuilder? _androidBuilder;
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
  final AndroidSdkLocator androidSdkLocator;

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      FakeIOSApplicationPackageFactory(
        cache: cache,
        config: config,
        fs: fs,
        logger: logger,
        platform: platform,
        projectFactory: projectFactory,
        templatePathProvider: templatePathProvider,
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
  VisualStudio get visualStudio => _visualStudio ?? VisualStudio(context: this);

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
  final Cache targetCache = cache ?? FakeCache(fileSystem: fs);
  final Config targetConfig = config ?? FakeConfig();
  final PlistParser targetPlistParser = plistParser ?? FakePlistParser();
  final Xcode targetXcode = xcode ?? FakeXcode();
  final XcodeProjectInterpreter targetXcodeProjectInterpreter =
      xcodeProjectInterpreter ?? FakeXcodeProjectInterpreter();
  final TemplatePathProvider targetTemplatePathProvider =
      templatePathProvider ?? TemplatePathProvider(flutterRoot: targetCache.flutterRoot);
  final targetProjectFactory = FlutterProjectFactory(
    config: targetConfig,
    featureFlags: targetFeatureFlags,
    fileSystem: fs,
    logger: targetLogger,
    plistParser: targetPlistParser,
    xcode: targetXcode,
    xcodeProjectInterpreter: targetXcodeProjectInterpreter,
  );
  final ApplicationPackageFactory packageFactory =
      applicationPackageFactory ??
      FakeIOSApplicationPackageFactory(
        cache: targetCache,
        config: targetConfig,
        fs: fs,
        logger: targetLogger,
        platform: targetPlatform,
        projectFactory: targetProjectFactory,
        templatePathProvider: targetTemplatePathProvider,
      );
  final context = TestBuildCommandContext(
    analytics: analytics,
    androidBuilder: androidBuilder ?? FakeAndroidBuilder(),
    androidSdk: androidSdk,
    applicationPackageFactory: packageFactory,
    artifacts: switch (artifacts) {
      final DeferredArtifacts deferredArtifacts => deferredArtifacts,
      final Artifacts providedArtifacts => DeferredArtifacts(providedArtifacts),
      null => DeferredArtifacts(FakeArtifacts(fileSystem: fs)),
    },
    buildSystem: buildSystem ?? FakeBuildSystem(),
    cache: targetCache,
    config: targetConfig,
    extensionBuildManager: extensionBuildManager,
    featureFlags: targetFeatureFlags,
    fileSystemUtils: fileSystemUtils,
    flutterVersion: flutterVersion ?? FakeFlutterVersion(),
    fs: fs,
    logger: targetLogger,
    os: targetOsUtils,
    platform: targetPlatform,
    plistParser: targetPlistParser,
    processManager: targetProcessManager,
    processUtils:
        processUtils ?? ProcessUtils(processManager: targetProcessManager, logger: targetLogger),
    projectFactory: targetProjectFactory,
    templatePathProvider: targetTemplatePathProvider,
    templateRenderer: templateRenderer ?? FakeTemplateRenderer(),
    terminal: terminal ?? FakeTerminal(),
    xcode: targetXcode,
    xcodeProjectInterpreter: targetXcodeProjectInterpreter,
  );
  return BuildCommand(context: context, verboseHelp: verboseHelp);
}

class FakeIOSApplicationPackageFactory extends Fake
    implements ApplicationPackageFactory, IOSAppContext {
  FakeIOSApplicationPackageFactory({
    required this.cache,
    required this.config,
    required this.fs,
    required this.logger,
    OperatingSystemUtils? os,
    required this.platform,
    PlistParser? plistParser,
    required this.projectFactory,
    required this.templatePathProvider,
  }) : os = os ?? FakeOperatingSystemUtils(),
       plistParser = plistParser ?? FakePlistParser();

  @override
  final Cache cache;

  @override
  final Config config;

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final OperatingSystemUtils os;

  @override
  final Platform platform;

  @override
  final PlistParser plistParser;

  final FlutterProjectFactory projectFactory;

  @override
  final TemplatePathProvider templatePathProvider;

  @override
  Future<ApplicationPackage?> getPackageForPlatform(
    TargetPlatform platform, {
    BuildInfo? buildInfo,
    File? applicationBinary,
  }) async {
    if (platform != TargetPlatform.ios) {
      return null;
    }
    final FlutterProject project = projectFactory.fromDirectory(fs.currentDirectory);
    if (!project.ios.exists) {
      return null;
    }
    return BuildableIOSApp(project.ios, 'com.example.test', 'Runner', context: this);
  }
}
