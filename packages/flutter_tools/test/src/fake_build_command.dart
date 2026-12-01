// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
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
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'android_common.dart';
import 'contexts/build_command_context.dart';
import 'fake_process_manager.dart';
import 'fakes.dart';

BuildCommand createFakeBuildCommand({
  Analytics? analytics,
  AndroidBuilder? androidBuilder,
  AndroidSdk? androidSdk,
  ApplicationPackageFactory? applicationPackageFactory,
  Artifacts? artifacts,
  BotDetector? botDetector,
  BuildSystem? buildSystem,
  BuildTargets? buildTargets,
  Cache? cache,
  CocoaPods? cocoaPods,
  Config? config,
  BuildCommandContext? context,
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
  FlutterProjectFactory? projectFactory,
  TemplatePathProvider? templatePathProvider,
  TemplateRenderer? templateRenderer,
  AnsiTerminal? terminal,
  bool verboseHelp = false,
  VisualStudio? visualStudio,
  Xcode? xcode,
  XcodeProjectInterpreter? xcodeProjectInterpreter,
}) {
  final FileSystem fs = fileSystem ?? MemoryFileSystem.test();
  final Platform targetPlatform = platform ?? FakePlatform();
  final Logger targetLogger = logger ?? BufferLogger.test();
  final ProcessManager targetProcessManager = processManager ?? FakeProcessManager.any();
  final OperatingSystemUtils targetOsUtils = osUtils ?? FakeOperatingSystemUtils();
  final FeatureFlags targetFeatureFlags = featureFlags ?? TestFeatureFlags();
  final Config targetConfig = config ?? FakeConfig();
  final PlistParser targetPlistParser = plistParser ?? FakePlistParser();
  final Xcode targetXcode = xcode ?? FakeXcode();
  final XcodeProjectInterpreter targetXcodeProjectInterpreter =
      xcodeProjectInterpreter ?? FakeXcodeProjectInterpreter();
  final Cache targetCache = cache ?? FakeCache();
  final TemplatePathProvider targetTemplatePathProvider =
      templatePathProvider ?? TemplatePathProvider(flutterRoot: targetCache.flutterRoot);
  final BuildCommandContext commandContext =
      context ??
      TestBuildCommandContext(
        analytics: analytics ?? const NoOpAnalytics(),
        androidBuilder: androidBuilder ?? FakeAndroidBuilder(),
        androidSdk: androidSdk,
        artifacts: artifacts ?? FakeArtifacts(),
        botDetector: botDetector ?? const FakeBotDetector(false),
        buildSystem: buildSystem ?? FakeBuildSystem(),
        buildTargets: buildTargets ?? const BuildTargetsImpl(),
        cache: targetCache,
        cocoaPods: cocoaPods,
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
            processUtils ??
            ProcessUtils(processManager: targetProcessManager, logger: targetLogger),
        projectFactory:
            projectFactory ??
            FlutterProjectFactory(
              config: targetConfig,
              featureFlags: targetFeatureFlags,
              fileSystem: fs,
              logger: targetLogger,
              plistParser: targetPlistParser,
              xcode: targetXcode,
              xcodeProjectInterpreter: targetXcodeProjectInterpreter,
            ),
        templatePathProvider: targetTemplatePathProvider,
        templateRenderer: templateRenderer ?? FakeTemplateRenderer(),
        terminal: terminal ?? FakeTerminal(),
        visualStudio: visualStudio,
        xcode: targetXcode,
        xcodeProjectInterpreter: targetXcodeProjectInterpreter,
      );
  final command = BuildCommand(context: commandContext, verboseHelp: verboseHelp);
  final ApplicationPackageFactory packageFactory =
      applicationPackageFactory ??
      FakeIOSApplicationPackageFactory(
        context: commandContext,
        templatePathProvider: commandContext.templatePathProvider,
      );
  command.applicationPackages = packageFactory;
  for (final Command<void> subcommand in command.subcommands.values) {
    if (subcommand is FlutterCommand) {
      subcommand.applicationPackages = packageFactory;
    }
  }
  return command;
}

/// Concrete test implementation of [IOSAppContext].
class _TestIOSAppContext({
  @override required final Cache cache,
  @override required final Config config,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final PlistParser plistParser,
  @override required final TemplatePathProvider templatePathProvider,
}) implements IOSAppContext;

class FakeIOSApplicationPackageFactory extends Fake implements ApplicationPackageFactory {
  FakeIOSApplicationPackageFactory({required this.context, required this.templatePathProvider});

  final FlutterCommandContext context;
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
    final FlutterProject project = context.projectFactory.fromDirectory(
      context.fs.currentDirectory,
    );
    if (!project.ios.exists) {
      return null;
    }
    return BuildableIOSApp(
      project.ios,
      'com.example.test',
      'Runner',
      context: _TestIOSAppContext(
        cache: context.cache,
        config: context.config,
        fs: context.fs,
        logger: context.logger,
        os: context.os,
        platform: context.platform,
        plistParser: context.plistParser,
        templatePathProvider: templatePathProvider,
      ),
    );
  }
}
