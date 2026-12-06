// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';
import 'package:process/process.dart';

import '../artifacts.dart';
import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/targets/macos.dart';
import '../cache.dart';
import '../context/apple_context.dart';
import '../context/tool_context.dart';
import '../darwin/darwin.dart';
import '../flutter_plugins.dart';
import '../ios/plist_parser.dart';
import '../ios/xcodeproj.dart';
import '../macos/cocoapod_utils.dart';
import '../macos/xcode.dart';
import '../project.dart';
import '../runner/flutter_command.dart';
import '../version.dart';
import 'build_ios_framework.dart';
import 'darwin_add_to_app.dart';

/// Produces a .framework for integration into a host macOS app. The .framework
/// contains the Flutter engine and framework code as well as plugins. It can
/// be integrated into plain Xcode projects without using or other package
/// managers.
class BuildMacOSFrameworkCommand extends BuildFrameworkCommand {
  BuildMacOSFrameworkCommand({
    required super.appleContext,
    required super.buildSystem,
    required super.codesign,
    required super.templateRenderer,
    required super.toolContext,
    required super.verboseHelp,
  });

  @override
  final name = 'macos-framework';

  @override
  final description =
      'Produces .xcframeworks for a Flutter project '
      'and its plugins for integration into existing, plain macOS Xcode projects.\n'
      'This can only be run on macOS hosts.';

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => const <DevelopmentArtifact>{
    DevelopmentArtifact.macOS,
  };

  @override
  bool get regeneratePlatformSpecificToolingDuringVerify => false;

  @override
  bool get deprecated => true;

  @override
  String get deprecationWarning {
    return '${toolContext.logger.terminal.warningMark} The "flutter build macos-framework" command is '
        'deprecated and has been replaced by "flutter build swift-package --platform macos". '
        'For more information, see: https://docs.flutter.dev/add-to-app/macos/project-setup\n';
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(
      :Cache cache,
      :Config config,
      :FileSystem fs,
      :Logger logger,
      :ProcessManager processManager,
    ) = toolContext;

    final String outputArgument =
        getValue(BuildFrameworkCommand.output) ??
        fs.path.join(fs.currentDirectory.path, getBuildDirectory(config, fs), 'macos', 'framework');

    if (outputArgument.isEmpty) {
      throwToolExit('--output is required.');
    }

    if (!project.macos.existsSync()) {
      throwToolExit('Project does not support macOS');
    }

    final Directory outputDirectory = fs.directory(
      fs.path.absolute(fs.path.normalize(outputArgument)),
    );

    final List<BuildInfo> buildInfos = await getBuildInfos();

    final String? codesignIdentity = await getCodesignIdentity(
      buildInfo: buildInfos.first,
      outputDirectory: outputDirectory,
      xcodeProject: project.macos,
    );

    for (final buildInfo in buildInfos) {
      logger.printStatus('Building macOS frameworks in ${buildInfo.mode.cliName} mode...');
      // Create the build-mode specific metadata.
      //
      // This normally would be done in the verifyAndRun step of FlutterCommand, but special "meta"
      // build commands (like flutter build ios-framework) make multiple builds, and do not have a
      // single "buildInfo", so the step has to be done manually for each build.
      //
      // See regeneratePlatformSpecificToolingDurifyVerify.
      await regeneratePlatformSpecificToolingIfApplicable(
        project,
        releaseMode: buildInfo.mode.isRelease,
      );

      final String xcodeBuildConfiguration = buildInfo.mode.uppercaseName;
      final Directory modeDirectory = outputDirectory.childDirectory(xcodeBuildConfiguration);

      if (modeDirectory.existsSync()) {
        modeDirectory.deleteSync(recursive: true);
      }

      if (getValue(BuildFrameworkCommand.cocoapods)) {
        produceFlutterPodspec(
          buildInfo.mode,
          modeDirectory,
          force: getValue(BuildFrameworkCommand.force),
        );
      } else {
        await _produceFlutterFramework(buildInfo, modeDirectory, codesignIdentity);
      }

      final Directory buildOutput = modeDirectory.childDirectory('macos');

      // Build aot, create App.framework. Make XCFrameworks.
      await _produceAppFramework(buildInfo, modeDirectory, buildOutput, codesignIdentity);

      // Build and copy plugins.
      if (getValue(BuildFrameworkCommand.plugins)) {
        await processPodsIfNeeded(
          project.macos,
          getMacOSBuildDirectory(config: config, fileSystem: fs),
          buildInfo.mode,
          cocoaPods: appleContext.cocoaPods,
          featureFlags: runner!.featureFlags,
          templateRenderer: templateRenderer,
          toolContext: toolContext,
          forceCocoaPodsOnly: true,
        );
        if (hasPlugins(project)) {
          await _producePlugins(
            xcodeBuildConfiguration,
            buildOutput,
            modeDirectory,
            buildInfo.mode,
            codesignIdentity,
          );
        }
      }

      logger.printStatus(' └─Moving to ${fs.path.relative(modeDirectory.path)}');

      // Package native assets.
      final Iterable<String> frameworkNames = BuildFrameworkCommand.findCodeAssetFrameworkNames(
        buildOutput,
      );
      for (final frameworkName in frameworkNames) {
        final Directory frameworkDirectory = buildOutput
            .childDirectory('native_assets')
            .childDirectory(frameworkName);
        await BuildFrameworkCommand.produceXCFramework(
          <Directory>[frameworkDirectory],
          frameworkName.replaceAll('.framework', ''),
          modeDirectory,
          processManager,
          codesignIdentity,
          buildInfo.mode,
        );
      }

      // Delete the intermediaries since they would have been copied into our
      // output frameworks.
      if (buildOutput.existsSync()) {
        buildOutput.deleteSync(recursive: true);
      }
    }

    logger.printStatus('Frameworks written to ${outputDirectory.path}.');

    if (hasPlugins(project)) {
      // Apps do not generate a FlutterPluginRegistrant.framework. Users will need
      // to copy GeneratedPluginRegistrant.swift to their project manually.
      final File pluginRegistrantImplementation = project.macos.pluginRegistrantImplementation;
      pluginRegistrantImplementation.copySync(
        outputDirectory.childFile(pluginRegistrantImplementation.basename).path,
      );
      logger.printStatus(
        '\nCopy ${fs.path.basename(pluginRegistrantImplementation.path)} into your project.',
      );
    }

    return FlutterCommandResult.success();
  }

  /// Create podspec that will download and unzip remote engine assets so host apps can leverage CocoaPods
  /// vendored framework caching.
  @visibleForTesting
  void produceFlutterPodspec(BuildMode mode, Directory modeDirectory, {bool force = false}) {
    final Status status = logger.startProgress(' ├─Creating FlutterMacOS.podspec...');
    try {
      final GitTagVersion gitTagVersion = flutterVersion.gitTagVersion;
      if (!force &&
          (gitTagVersion.x == null ||
              gitTagVersion.y == null ||
              gitTagVersion.z == null ||
              gitTagVersion.commits != 0)) {
        throwToolExit(
          '--cocoapods is only supported on the beta or stable channel. Detected version is ${flutterVersion.frameworkVersion}',
        );
      }

      // Podspecs use semantic versioning, which don't support hotfixes.
      // Fake out a semantic version with major.minor.(patch * 100) + hotfix.
      // A real increasing version is required to prompt CocoaPods to fetch
      // new artifacts when the source URL changes.
      final int minorHotfixVersion = (gitTagVersion.z ?? 0) * 100 + (gitTagVersion.hotfix ?? 0);

      final File license = cache.getLicenseFile();
      if (!license.existsSync()) {
        throwToolExit('Could not find license at ${license.path}');
      }
      final String licenseSource = license.readAsStringSync();
      final String artifactsMode = FlutterDarwinPlatform.macos.artifactName(mode);
      final String frameworkName = FlutterDarwinPlatform.macos.frameworkName;

      final podspecContents =
          '''
Pod::Spec.new do |s|
  s.name                  = '${FlutterDarwinPlatform.macos.binaryName}'
  s.version               = '${gitTagVersion.x}.${gitTagVersion.y}.$minorHotfixVersion' # ${flutterVersion.frameworkVersion}
  s.summary               = 'A UI toolkit for beautiful and fast apps.'
  s.description           = <<-DESC
Flutter is Google's UI toolkit for building beautiful, fast apps for mobile, web, desktop, and embedded devices from a single codebase.
This pod vends the macOS Flutter engine framework. It is compatible with application frameworks created with this version of the engine and tools.
The pod version matches Flutter version major.minor.(patch * 100) + hotfix.
DESC
  s.homepage              = 'https://flutter.dev'
  s.license               = { :type => 'BSD', :text => <<-LICENSE
$licenseSource
LICENSE
  }
  s.author                = { 'Flutter Dev Team' => 'flutter-dev@googlegroups.com' }
  s.source                = { :http => '${cache.storageBaseUrl}/flutter_infra_release/flutter/${cache.engineRevision}/$artifactsMode/$frameworkName.zip' }
  s.documentation_url     = 'https://docs.flutter.dev'
  s.osx.deployment_target = '12.0'
  s.vendored_frameworks   = '$frameworkName'
  s.prepare_command       = 'unzip $frameworkName -d $frameworkName'
end
''';

      final File podspec = modeDirectory.childFile('FlutterMacOS.podspec')
        ..createSync(recursive: true);
      podspec.writeAsStringSync(podspecContents);
    } finally {
      status.stop();
    }
  }

  Future<void> _produceAppFramework(
    BuildInfo buildInfo,
    Directory outputBuildDirectory,
    Directory macosBuildOutput,
    String? codesignIdentity,
  ) async {
    final ToolContext(
      :Artifacts artifacts,
      :Cache cache,
      :FileSystem fs,
      :Logger logger,
      :Platform platform,
      :ProcessManager processManager,
      :FlutterProjectFactory projectFactory,
    ) = toolContext;

    final Status status = logger.startProgress(' ├─Building App.xcframework...');
    try {
      final environment = Environment(
        projectDir: fs.currentDirectory,
        packageConfigPath: packageConfigPath(),
        outputDir: macosBuildOutput,
        buildDir: project.dartTool.childDirectory('flutter_build'),
        cacheDir: cache.getRoot(),
        flutterRootDir: fs.directory(cache.flutterRoot),
        defines: <String, String>{
          kTargetFile: targetFile,
          kTargetPlatform: TargetPlatform.darwin.getName(),
          kDarwinArchs: defaultMacOSArchsForEnvironment(artifacts)
              .map((CpuArch e) => e.darwinArchName)
              .join(' '),
          kSdkRoot: await appleContext.xcode.sdkLocation(XcodeSdk.MacOSX),
          ...buildInfo.toBuildSystemEnvironment(),
        },
        artifacts: artifacts,
        fileSystem: fs,
        logger: logger,
        processManager: processManager,
        platform: platform,
        analytics: analytics,
        androidSdkBuilder: null,
        featureFlags: runner!.featureFlags,
        projectFactory: projectFactory,
        visualStudio: null,
        xcode: appleContext.xcode,
        engineVersion: artifacts.usesLocalArtifacts ? null : flutterVersion.engineRevision,
        generateDartPluginRegistry: true,
      );
      Target target;
      // Always build debug for simulator.
      if (buildInfo.isDebug) {
        target = const DebugMacOSBundleFlutterAssets();
      } else if (buildInfo.isProfile) {
        target = const ProfileMacOSBundleFlutterAssets();
      } else {
        target = const ReleaseMacOSBundleFlutterAssets();
      }

      final BuildResult result = await buildSystem.build(target, environment);
      if (!result.success) {
        for (final ExceptionMeasurement measurement in result.exceptions.values) {
          logger.printError(measurement.exception.toString());
        }
        throwToolExit('The App.xcframework build failed.');
      }
    } finally {
      status.stop();
    }

    final Directory appFramework = macosBuildOutput.childDirectory('App.framework');
    await BuildFrameworkCommand.produceXCFramework(
      <Directory>[appFramework],
      'App',
      outputBuildDirectory,
      processManager,
      codesignIdentity,
      buildInfo.mode,
    );
    appFramework.deleteSync(recursive: true);

    if (buildInfo.isProfile) {
      final Directory vmServiceFramework = macosBuildOutput.childDirectory('VMService.framework');
      await BuildFrameworkCommand.produceXCFramework(
        <Directory>[vmServiceFramework],
        'VMService',
        outputBuildDirectory,
        processManager,
        codesignIdentity,
        buildInfo.mode,
      );
      vmServiceFramework.deleteSync(recursive: true);
    }
  }

  Future<void> _produceFlutterFramework(
    BuildInfo buildInfo,
    Directory modeDirectory,
    String? codesignIdentity,
  ) async {
    final ToolContext(
      :Artifacts artifacts,
      :FileSystem fs,
      :Logger logger,
      :ProcessManager processManager,
    ) = toolContext;

    final Status status = logger.startProgress(' ├─Copying FlutterMacOS.xcframework...');
    final String engineCacheFlutterFrameworkDirectory = artifacts.getArtifactPath(
      Artifact.flutterMacOSXcframework,
      platform: TargetPlatform.darwin,
      mode: buildInfo.mode,
    );
    final String flutterFrameworkFileName = fs.path.basename(engineCacheFlutterFrameworkDirectory);
    final Directory flutterFrameworkCopy = modeDirectory.childDirectory(flutterFrameworkFileName);

    try {
      // Copy xcframework engine cache framework to mode directory.
      copyDirectory(
        fs.directory(engineCacheFlutterFrameworkDirectory),
        flutterFrameworkCopy,
        followLinks: false,
      );
      if (codesignIdentity != null) {
        await DarwinAddToAppCodesigning.codesignFlutterXCFramework(
          codesignIdentity: codesignIdentity,
          xcframework: flutterFrameworkCopy,
          processManager: processManager,
          buildMode: buildInfo.mode,
        );
      }
    } finally {
      status.stop();
    }
  }

  Future<void> _producePlugins(
    String xcodeBuildConfiguration,
    Directory buildOutput,
    Directory modeDirectory,
    BuildMode mode,
    String? codesignIdentity,
  ) async {
    final ToolContext(
      :FileSystem fs,
      :Logger logger,
      :ProcessManager processManager,
      :ProcessUtils processUtils,
    ) = toolContext;
    final AppleContext(:PlistParser plistParser, :Xcode xcode) = appleContext;

    final Status status = logger.startProgress(' ├─Building plugins...');
    try {
      final pluginsBuildCommand = <String>[
        ...xcode.xcrunCommand(),
        'xcodebuild',
        '-alltargets',
        '-sdk',
        XcodeSdk.MacOSX.platformName,
        '-configuration',
        xcodeBuildConfiguration,
        'SYMROOT=${buildOutput.path}',
        'ONLY_ACTIVE_ARCH=NO', // No device targeted, so build all valid architectures.
        'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
        if (getValue(BuildFrameworkCommand.staticFrameworks)) 'MACH_O_TYPE=staticlib',
      ];

      final RunResult buildPluginsResult = await processUtils.run(
        pluginsBuildCommand,
        workingDirectory: project.macos.hostAppRoot.childDirectory('Pods').path,
      );

      if (buildPluginsResult.exitCode != 0) {
        throwToolExit('Unable to build plugin frameworks: ${buildPluginsResult.stderr}');
      }

      final Directory buildConfiguration = buildOutput.childDirectory(xcodeBuildConfiguration);

      final Iterable<Directory> products = buildConfiguration
          .listSync(followLinks: false)
          .whereType<Directory>();
      for (final builtProduct in products) {
        for (final FileSystemEntity podProduct in builtProduct.listSync(followLinks: false)) {
          final String podFrameworkName = podProduct.basename;
          if (fs.path.extension(podFrameworkName) != '.framework') {
            continue;
          }
          final String binaryName = fs.path.basenameWithoutExtension(podFrameworkName);

          await BuildFrameworkCommand.produceXCFramework(
            <Directory>[podProduct as Directory],
            binaryName,
            modeDirectory,
            processManager,
            codesignIdentity,
            mode,
          );
        }
      }

      // Copy vendored frameworks from CocoaPods plugins.
      await copyVendoredFrameworks(modeDirectory, project.macos.hostAppRoot, plistParser);
    } finally {
      status.stop();
    }
  }
}
