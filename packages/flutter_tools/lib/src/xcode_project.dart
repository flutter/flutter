// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'ios/mac.dart';
library;

import 'dart:async';

import 'package:process/process.dart';
import 'package:yaml/yaml.dart' as yaml;

import 'base/common.dart';
import 'base/config.dart';
import 'base/error_handling_io.dart';
import 'base/file_system.dart';
import 'base/io.dart';
import 'base/logger.dart';
import 'base/platform.dart';
import 'base/process.dart';
import 'base/template.dart';
import 'base/terminal.dart';
import 'base/utils.dart';
import 'base/version.dart';
import 'build_info.dart';
import 'build_system/build_system.dart';
import 'bundle.dart' as bundle;
import 'cache.dart';
import 'context/tool_context.dart';
import 'convert.dart';
import 'darwin/darwin.dart';
import 'features.dart';
import 'flutter_plugins.dart';
import 'ios/code_signing.dart';
import 'ios/plist_parser.dart';
import 'ios/xcode_build_settings.dart' as xcode;
import 'ios/xcodeproj.dart';
import 'macos/swift_package_manager.dart';
import 'macos/xcode.dart';
import 'platform_plugins.dart';
import 'plugins.dart';
import 'project.dart';
import 'template.dart';

/// Represents an Xcode-based sub-project.
///
/// This defines interfaces common to iOS and macOS projects.
abstract class XcodeBasedProject extends FlutterProjectPlatform {
  XcodeBasedProject({this._featureFlags, this._xcode, this._xcodeProjectInterpreter});

  static const _defaultHostAppName = 'Runner';

  final FeatureFlags? _featureFlags;
  final Xcode? _xcode;
  final XcodeProjectInterpreter? _xcodeProjectInterpreter;

  FileSystem get _fileSystem => parent.directory.fileSystem;
  Logger get _logger => parent.manifest.logger;

  /// The Xcode workspace (.xcworkspace directory) of the host app.
  Directory? get xcodeWorkspace {
    if (!hostAppRoot.existsSync()) {
      return null;
    }
    return _xcodeDirectoryWithExtension('.xcworkspace');
  }

  /// The project name (.xcodeproj basename) of the host app.
  late final String hostAppProjectName = () {
    if (!hostAppRoot.existsSync()) {
      return _defaultHostAppName;
    }
    final Directory? xcodeProjectDirectory = _xcodeDirectoryWithExtension('.xcodeproj');
    return xcodeProjectDirectory != null
        ? xcodeProjectDirectory.fileSystem.path.basenameWithoutExtension(xcodeProjectDirectory.path)
        : _defaultHostAppName;
  }();

  Directory? _xcodeDirectoryWithExtension(String extension) {
    final List<FileSystemEntity> contents = hostAppRoot.listSync();
    for (final entity in contents) {
      if (hostAppRoot.fileSystem.path.extension(entity.path) == extension &&
          !hostAppRoot.fileSystem.path.basename(entity.path).startsWith('.')) {
        return hostAppRoot.childDirectory(entity.basename);
      }
    }
    return null;
  }

  /// The parent of this project.
  FlutterProject get parent;

  Directory get hostAppRoot;

  FlutterDarwinPlatform get darwinPlatform;

  /// Cached list of [Plugin]s for the [FlutterProject].
  List<Plugin>? _plugins;

  /// Returns the list of [Plugin]s for the [FlutterProject].
  ///
  /// On the first call, this will find plugins in the project.
  /// On subsequent calls, this will return the cached list of plugins.
  Future<List<Plugin>> getPlugins() async {
    _plugins ??= await findPlugins(parent, logger: _logger);
    return _plugins!;
  }

  /// The directory in [root] that contains the host app's source files.
  ///
  /// This is the directory named after the Xcode project, if it exists. Otherwise, it is 'Runner',
  /// since renaming the Xcode project does not require renaming the source directory.
  Directory _hostAppSourceDirectory(Directory root) {
    final Directory renamedDirectory = root.childDirectory(hostAppProjectName);
    return renamedDirectory.existsSync()
        ? renamedDirectory
        : root.childDirectory(_defaultHostAppName);
  }

  /// The default 'Info.plist' file of the host app. The developer can change this location in Xcode.
  File get defaultHostInfoPlist => _hostAppSourceDirectory(hostAppRoot).childFile('Info.plist');

  /// The Xcode project (.xcodeproj directory) of the host app.
  Directory get xcodeProject => hostAppRoot.childDirectory('$hostAppProjectName.xcodeproj');

  /// The 'project.pbxproj' file of [xcodeProject].
  File get xcodeProjectInfoFile => xcodeProject.childFile('project.pbxproj');

  /// The 'Runner.xcscheme' file of [xcodeProject].
  File xcodeProjectSchemeFile({String? scheme}) {
    final String schemeName = scheme ?? 'Runner';
    return xcodeProject
        .childDirectory('xcshareddata')
        .childDirectory('xcschemes')
        .childFile('$schemeName.xcscheme');
  }

  File get xcodeProjectWorkspaceData =>
      xcodeProject.childDirectory('project.xcworkspace').childFile('contents.xcworkspacedata');

  /// Xcode workspace shared data directory for the host app.
  Directory? get xcodeWorkspaceSharedData => xcodeWorkspace?.childDirectory('xcshareddata');

  /// Xcode workspace shared workspace settings file for the host app.
  File? get xcodeWorkspaceSharedSettings =>
      xcodeWorkspaceSharedData?.childFile('WorkspaceSettings.xcsettings');

  /// Contains definitions for FLUTTER_ROOT, LOCAL_ENGINE, and more flags for
  /// the Xcode build.
  File get generatedXcodePropertiesFile;

  /// The Flutter-managed Xcode config file for [mode].
  File xcodeConfigFor(String mode);

  /// The script that exports environment variables needed for Flutter tools.
  /// Can be run first in a Xcode Script build phase to make FLUTTER_ROOT,
  /// LOCAL_ENGINE, and other Flutter variables available to any flutter
  /// tooling (`flutter build`, etc) to convert into flags.
  File get generatedEnvironmentVariableExportScript;

  /// This file contains the environment variables needed for Flutter tools.
  /// It contains the same variables as [generatedEnvironmentVariableExportScript] but without the
  /// 'export' commands. This file is used in SwiftPM Add to App.
  File get generatedNativeIntegrationEnvironmentFile =>
      ephemeralDirectory.childFile('flutter_native_integration.env');

  /// The CocoaPods 'Podfile'.
  File get podfile => hostAppRoot.childFile('Podfile');

  /// The CocoaPods 'Podfile.lock'.
  File get podfileLock => hostAppRoot.childFile('Podfile.lock');

  /// The CocoaPods 'Manifest.lock'.
  File get podManifestLock => hostAppRoot.childDirectory('Pods').childFile('Manifest.lock');

  /// The CocoaPods generated 'Pods-Runner-frameworks.sh'.
  File get podRunnerFrameworksScript =>
      podRunnerTargetSupportFiles.childFile('Pods-Runner-frameworks.sh');

  /// The CocoaPods generated directory 'Pods-Runner'.
  Directory get podRunnerTargetSupportFiles => hostAppRoot
      .childDirectory('Pods')
      .childDirectory('Target Support Files')
      .childDirectory('Pods-Runner');

  /// The directory in the project that is managed by Flutter. As much as
  /// possible, files that are edited by Flutter tooling after initial project
  /// creation should live here.
  Directory get managedDirectory => hostAppRoot.childDirectory('Flutter');

  /// The subdirectory of [managedDirectory] that contains files that are
  /// generated on the fly. All generated files that are not intended to be
  /// checked in should live here.
  Directory get ephemeralDirectory => managedDirectory.childDirectory('ephemeral');

  /// The Flutter generated directory for generated Swift packages.
  Directory get flutterSwiftPackagesDirectory => ephemeralDirectory.childDirectory('Packages');

  /// Flutter plugins that support SwiftPM will be symlinked in this directory to keep all
  /// Swift packages relative to each other.
  Directory get relativeSwiftPackagesDirectory =>
      flutterSwiftPackagesDirectory.childDirectory('.packages');

  /// The Flutter generated directory for the Swift package handling plugin
  /// dependencies.
  Directory get flutterPluginSwiftPackageDirectory =>
      flutterSwiftPackagesDirectory.childDirectory(kFlutterGeneratedPluginSwiftPackageName);

  /// The Flutter generated directory for the Swift package handling the Flutter framework.
  Directory get flutterFrameworkSwiftPackageDirectory => relativeSwiftPackagesDirectory
      .childDirectory(kFlutterGeneratedFrameworkSwiftPackageTargetName);

  /// The Flutter generated Swift package manifest (Package.swift) for plugin
  /// dependencies.
  File get flutterPluginSwiftPackageManifest =>
      flutterPluginSwiftPackageDirectory.childFile('Package.swift');

  /// Checks if FlutterGeneratedPluginSwiftPackage has been added to the
  /// project's build settings by checking the contents of the pbxproj.
  bool get flutterPluginSwiftPackageInProjectSettings {
    return xcodeProjectInfoFile.existsSync() &&
        xcodeProjectInfoFile.readAsStringSync().contains(kFlutterGeneratedPluginSwiftPackageName);
  }

  /// Checks if FlutterFramework has been added to the project's build settings by checking the
  /// contents of the pbxproj.
  bool get flutterFrameworkSwiftPackageInProjectSettings {
    return xcodeProjectInfoFile.existsSync() &&
        xcodeProjectInfoFile.readAsStringSync().contains(
          kFlutterGeneratedFrameworkSwiftPackageTargetName,
        );
  }

  /// Return true if the project meets the following requirements:
  ///   - Xcode project exists
  ///   - Xcode version is greater or equal to 15
  bool get compatibleWithSwiftPackageManager {
    if (!existsSync()) {
      return false;
    }

    final Xcode? xcode = _xcode;
    if (xcode == null || !xcode.isInstalled) {
      return false;
    }

    return true;
  }

  /// Return true if the Swift Package Manager feature is enabled and the project is
  /// [compatibleWithSwiftPackageManager].
  bool get usesSwiftPackageManager =>
      (_featureFlags?.isSwiftPackageManagerEnabled ?? false) && compatibleWithSwiftPackageManager;

  Future<XcodeProjectInfo?> projectInfo() async {
    final XcodeProjectInterpreter? interpreter = _xcodeProjectInterpreter;
    if (!xcodeProject.existsSync() || interpreter == null || !interpreter.isInstalled) {
      return null;
    }
    return _projectInfo ??= await interpreter.getInfo(
      this,
      buildDirectory: _fileSystem.directory(
        _fileSystem.path.join(parent.buildDirectory.basename, darwinPlatform.name),
      ),
    );
  }

  XcodeProjectInfo? _projectInfo;

  /// Get the scheme using the Xcode's project [XcodeProjectInfo.schemes] and
  /// the [BuildInfo.flavor].
  Future<String?> schemeForBuildInfo(BuildInfo buildInfo, {Logger? logger}) async {
    final XcodeProjectInfo? info = await projectInfo();
    if (info == null) {
      logger?.printError('Xcode project info not found.');
      return null;
    }

    final String? scheme = info.schemeFor(buildInfo);
    if (scheme == null) {
      info.reportFlavorNotFoundAndExit();
    }
    return scheme;
  }

  /// The build settings for the host app of this project, as a detached map.
  ///
  /// Returns null, if Xcode tooling is unavailable.
  Future<Map<String, String>?> buildSettingsForBuildInfo(
    BuildInfo? buildInfo, {
    String? scheme,
    String? configuration,
    String? target,
    EnvironmentType environmentType = EnvironmentType.physical,
    String? deviceId,
    bool isWatch = false,
  }) async {
    if (!existsSync()) {
      return null;
    }
    final XcodeProjectInfo? info = await projectInfo();
    if (info == null) {
      return null;
    }

    scheme ??= info.schemeFor(buildInfo);
    if (scheme == null) {
      info.reportFlavorNotFoundAndExit();
    }

    configuration ??= (await projectInfo())?.buildConfigurationFor(buildInfo, scheme);

    final XcodeSdk sdk = switch ((environmentType, this)) {
      (EnvironmentType.physical, _) when isWatch => XcodeSdk.WatchOS,
      (EnvironmentType.simulator, _) when isWatch => XcodeSdk.WatchSimulator,
      (EnvironmentType.physical, IosProject _) => XcodeSdk.IPhoneOS,
      (EnvironmentType.simulator, IosProject _) => XcodeSdk.IPhoneSimulator,
      (EnvironmentType.physical, MacOSProject _) => XcodeSdk.MacOSX,
      (_, _) => throw ArgumentError('Unsupported SDK'),
    };

    return _buildSettingsForXcodeProjectBuildContext(
      XcodeProjectBuildContext(
        scheme: scheme,
        configuration: configuration,
        sdk: sdk,
        target: target,
        deviceId: deviceId,
      ),
    );
  }

  Future<Map<String, String>?> _buildSettingsForXcodeProjectBuildContext(
    XcodeProjectBuildContext buildContext,
  ) async {
    if (!existsSync()) {
      return null;
    }
    final Map<String, String>? currentBuildSettings = _buildSettingsByBuildContext[buildContext];
    if (currentBuildSettings == null) {
      final Map<String, String>? calculatedBuildSettings = await _xcodeProjectBuildSettings(
        buildContext,
      );
      if (calculatedBuildSettings != null) {
        _buildSettingsByBuildContext[buildContext] = calculatedBuildSettings;
      }
    }
    return _buildSettingsByBuildContext[buildContext];
  }

  final _buildSettingsByBuildContext = <XcodeProjectBuildContext, Map<String, String>>{};

  Future<Map<String, String>?> _xcodeProjectBuildSettings(
    XcodeProjectBuildContext buildContext,
  ) async {
    final XcodeProjectInterpreter? interpreter = _xcodeProjectInterpreter;
    if (interpreter == null || !interpreter.isInstalled) {
      return null;
    }

    final Map<String, String> buildSettings = await interpreter.getBuildSettings(
      this,
      buildContext: buildContext,
    );
    if (buildSettings.isNotEmpty) {
      // No timeouts, flakes, or errors.
      return buildSettings;
    }
    return null;
  }

  /// When flutter assemble runs within an Xcode run script, it does not know
  /// the scheme and therefore doesn't know what flavor is being used. This
  /// makes a best effort to parse the scheme name from the [kXcodeConfiguration].
  /// Most flavor's [kXcodeConfiguration] should follow the naming convention
  /// of '$baseConfiguration-$scheme'. This is only semi-enforced by
  /// [buildXcodeProject], so it may not work. Also check if separated by a
  /// space instead of a `-`. Once parsed, match it with a scheme/flavor name.
  /// If the flavor cannot be parsed or matched, use the [kFlavor] environment
  /// variable, which may or may not be set/correct, as a fallback.
  Future<String?> parseFlavorFromConfiguration(Environment environment) async {
    final String? configuration = environment.defines[kXcodeConfiguration];
    final String? flavor = environment.defines[kFlavor];
    if (configuration == null) {
      return flavor;
    }
    List<String> splitConfiguration = configuration.split('-');
    if (splitConfiguration.length == 1) {
      splitConfiguration = configuration.split(' ');
    }
    if (splitConfiguration.length == 1) {
      return flavor;
    }
    final String parsedScheme = splitConfiguration[1];

    final XcodeProjectInfo? info = await projectInfo();
    if (info == null) {
      return flavor;
    }
    for (final String schemeName in info.schemes) {
      if (schemeName.toLowerCase() == parsedScheme.toLowerCase()) {
        return schemeName;
      }
    }
    return flavor;
  }

  /// The process used to fetch Swift packages.
  Process? _swiftPackageFetchProcess;

  /// The stdout subscription for the Swift package fetch process.
  StreamSubscription<String>? _swiftPackageFetchStdoutSubscription;

  /// The stderr subscription for the Swift package fetch process.
  StreamSubscription<String>? _swiftPackageFetchStderrSubscription;

  /// Prefetches Swift packages for the Xcode project if the project has migrated to SwiftPM.
  Future<void> prefetchSwiftPackages({
    required List<String> xcodebuildProjectCommandArguments,
    required ProcessUtils processUtils,
    required Logger logger,
  }) async {
    // If the project has not migrated to SwiftPM, we don't need to prefetch Swift packages.
    if (!usesSwiftPackageManager || !flutterPluginSwiftPackageInProjectSettings) {
      return;
    }

    Status? status;
    try {
      final command = <String>[...xcodebuildProjectCommandArguments, '-resolvePackageDependencies'];
      if (_swiftPackageFetchProcess != null) {
        return;
      }
      final Process process = await processUtils.start(command, workingDirectory: hostAppRoot.path);
      _swiftPackageFetchProcess = process;
      var printFetchWarnings = false;
      _swiftPackageFetchStdoutSubscription ??= process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((String line) {
            if (line.startsWith('Fetching')) {
              status?.cancel();
              if (!printFetchWarnings) {
                logger.printStatus(
                  'Xcode is fetching Swift Package Manager dependencies. This may take several minutes...',
                );
                printFetchWarnings = true;
              }
              status = logger.startProgress('  $line...');
            }
          });
      final stderrBuffer = StringBuffer();
      _swiftPackageFetchStderrSubscription ??= process.stderr
          .transform<String>(const Utf8Decoder(reportErrors: false))
          .listen(stderrBuffer.write);

      final int exitCode = await process.exitCode.whenComplete(() async {
        await _swiftPackageFetchStdoutSubscription?.cancel();
        await _swiftPackageFetchStderrSubscription?.cancel();
      });
      if (exitCode != 0) {
        final stderrString = stderrBuffer.toString();

        final List<Plugin> plugins = await getPlugins();
        final String? pluginError = SwiftPackageManager.parsePluginError(
          stderrString,
          pluginNames: plugins.map((p) => p.name),
        );

        if (pluginError != null) {
          logger.printError(stderrString);
          throwToolExit(pluginError);
        }
        throwToolExit('Xcode failed to resolve Swift Package Manager dependencies:\n$stderrString');
      }
    } finally {
      status?.cancel();
    }
  }
}

/// Represents the iOS sub-project of a Flutter project.
///
/// Instances will reflect the contents of the `ios/` sub-folder of
/// Flutter applications and the `.ios/` sub-folder of Flutter module projects.
class IosProject extends XcodeBasedProject {
  IosProject.fromFlutter(
    this.parent, {
    super.featureFlags,
    this._plistParser,
    super.xcode,
    super.xcodeProjectInterpreter,
  });

  @override
  final FlutterProject parent;

  final PlistParser? _plistParser;

  @override
  String get pluginConfigKey => IOSPlugin.kConfigKey;

  @override
  FlutterDarwinPlatform get darwinPlatform => FlutterDarwinPlatform.ios;

  // build setting keys
  static const kProductBundleIdKey = 'PRODUCT_BUNDLE_IDENTIFIER';
  static const kTeamIdKey = 'DEVELOPMENT_TEAM';
  static const kEntitlementFilePathKey = 'CODE_SIGN_ENTITLEMENTS';
  static const kProductNameKey = 'PRODUCT_NAME';

  static final _productBundleIdPattern = RegExp(
    '^\\s*$kProductBundleIdKey\\s*=\\s*(["\']?)(.*?)\\1;\\s*\$',
  );
  static const _kProductBundleIdVariable = '\$($kProductBundleIdKey)';

  // The string starts with `applinks:` and ignores the query param which starts with `?`.
  static final _associatedDomainPattern = RegExp(r'^applinks:([^?]+)');

  static const _lldbPythonHelperTemplateName = 'flutter_lldb_helper.py';

  static const _lldbInitTemplate =
      '''
#
# Generated file, do not edit.
#

command script import --relative-to-command-file $_lldbPythonHelperTemplateName
''';

  static const _lldbPythonHelperTemplate = r'''
#
# Generated file, do not edit.
#

import lldb

def handle_new_rx_page(frame: lldb.SBFrame, bp_loc, extra_args, intern_dict):
    """Intercept NOTIFY_DEBUGGER_ABOUT_RX_PAGES and touch the pages."""
    base = frame.register["x0"].GetValueAsAddress()
    page_len = frame.register["x1"].GetValueAsUnsigned()

    # Note: NOTIFY_DEBUGGER_ABOUT_RX_PAGES will check contents of the
    # first page to see if handled it correctly. This makes diagnosing
    # misconfiguration (e.g. missing breakpoint) easier.
    data = bytearray(page_len)
    data[0:8] = b'IHELPED!'

    error = lldb.SBError()
    frame.GetThread().GetProcess().WriteMemory(base, data, error)
    if not error.Success():
        print(f'Failed to write into {base}[+{page_len}]', error)
        return

def __lldb_init_module(debugger: lldb.SBDebugger, _):
    target = debugger.GetDummyTarget()
    # Caveat: must use BreakpointCreateByRegEx here and not
    # BreakpointCreateByName. For some reasons callback function does not
    # get carried over from dummy target for the later.
    bp = target.BreakpointCreateByRegex("^NOTIFY_DEBUGGER_ABOUT_RX_PAGES$")
    bp.SetScriptCallbackFunction('{}.handle_new_rx_page'.format(__name__))
    bp.SetAutoContinue(True)
    print("-- LLDB integration loaded --")
''';

  Directory get ephemeralModuleDirectory => parent.directory.childDirectory('.ios');
  Directory get _editableDirectory => parent.directory.childDirectory('ios');

  /// This parent folder of `Runner.xcodeproj`.
  @override
  Directory get hostAppRoot {
    if (!isEphemeralModule || _editableDirectory.existsSync()) {
      return _editableDirectory;
    }
    return ephemeralModuleDirectory;
  }

  /// The root directory of the iOS wrapping of Flutter and plugins. This is the
  /// parent of the `Flutter/` folder into which Flutter artifacts are written
  /// during build.
  ///
  /// This is the same as [hostAppRoot] except when the project is
  /// a Flutter module with an editable host app.
  Directory get _flutterLibRoot =>
      isEphemeralModule ? ephemeralModuleDirectory : _editableDirectory;

  @override
  /// Return true if the Swift Package Manager feature is enabled, the project is
  /// [compatibleWithSwiftPackageManager], and the project is not an ephemeral module.
  bool get usesSwiftPackageManager {
    if (isEphemeralModule) {
      // Ephemeral modules have custom CocoaPod logic that make it difficult to integrate with SwiftPM.
      // To use SwiftPM, they should convert to non-ephemeral modules.
      return false;
    }

    return super.usesSwiftPackageManager;
  }

  /// Returns `true` if the project is a module (`flutter create --template module`) and does not
  /// have `iosEphemeral` set to false in it's `pubspec.yaml`.
  ///
  /// Ephemeral modules use a generated `.ios` project (see [ephemeralModuleDirectory]) with files
  /// specific to legacy Add-to-App CocoaPods integration
  /// (see https://docs.flutter.dev/add-to-app/ios/project-setup-legacy). They are not compatible
  /// with SwiftPM.
  ///
  /// Ephemeral modules can be converted to non-ephemeral projects by setting `iosEphemeral: false`
  /// option in their `pubspec.yaml` and then running `flutter create .` within their project's
  /// root directory.
  ///
  /// Non-ephemeral modules are compatible with SwiftPM as they use a standard `ios` project (see
  /// [_editableDirectory]) like normal Flutter apps. They are not compatible with legacy
  /// Add-to-App CocoaPods integration.
  bool get isEphemeralModule => parent.isModule && parent.manifest.iosEphemeralModule != false;

  /// Whether the Flutter application has an iOS project.
  bool get exists => hostAppRoot.existsSync();

  @override
  Directory get managedDirectory => _flutterLibRoot.childDirectory('Flutter');

  @override
  File xcodeConfigFor(String mode) => managedDirectory.childFile('$mode.xcconfig');

  @override
  File get generatedEnvironmentVariableExportScript =>
      managedDirectory.childFile('flutter_export_environment.sh');

  File get appFrameworkInfoPlist => managedDirectory.childFile('AppFrameworkInfo.plist');

  /// The 'AppDelegate.swift' file of the host app. This file might not exist if the app project uses Objective-C.
  File get appDelegateSwift =>
      _hostAppSourceDirectory(_editableDirectory).childFile('AppDelegate.swift');

  /// The 'AppDelegate.m' file of the host app. This file might not exist if the app project uses Swift.
  File get appDelegateObjcImplementation =>
      _hostAppSourceDirectory(_editableDirectory).childFile('AppDelegate.m');

  /// The 'AppDelegate.h' file of the host app. This file might not exist if the app project uses Swift.
  File get appDelegateObjcHeader =>
      _hostAppSourceDirectory(_editableDirectory).childFile('AppDelegate.h');

  File get infoPlist => _hostAppSourceDirectory(_editableDirectory).childFile('Info.plist');

  Directory get symlinks => _flutterLibRoot.childDirectory('.symlinks');

  /// True if the app project uses Swift.
  bool get isSwift => appDelegateSwift.existsSync();

  /// Returns true if all plugins and their dependencies support arm64.
  ///
  /// When using Xcode 26+, print a warning if a plugin or its dependencies does not support
  /// arm64.
  Future<bool> pluginsSupportArmSimulator({required bool printWarnings}) async {
    final Version? xcodeVersion = _xcode?.currentVersion;
    final Directory podXcodeProject = hostAppRoot
        .childDirectory('Pods')
        .childDirectory('Pods.xcodeproj');
    if (!podXcodeProject.existsSync()) {
      return true;
    }

    final XcodeProjectInterpreter? xcodeProjectInterpreter = _xcodeProjectInterpreter;
    if (xcodeProjectInterpreter == null) {
      // Xcode isn't installed, don't try to check.
      return true;
    }
    final String? buildSettings = await xcodeProjectInterpreter.pluginsBuildSettingsOutput(
      podXcodeProject,
    );
    if (buildSettings == null || buildSettings.isEmpty) {
      _logger.printTrace('Unable to get build settings for Pods.');
      return true;
    }

    // When using Xcode 26, print a warning if a target does not support arm.
    if (xcodeVersion != null && xcodeVersion.major >= 26 && printWarnings) {
      final List<({String target, String? plugin})> targetsExcludingArm =
          await _targetsExcludingArm(buildSettings);
      if (targetsExcludingArm.isNotEmpty) {
        final String list = targetsExcludingArm
            .map((target) {
              var targetItem = '  - ${target.target}';
              if (target.target == target.plugin) {
                targetItem = '$targetItem (Flutter plugin)';
              } else if (target.plugin != null) {
                targetItem =
                    '$targetItem (transitive dependency of Flutter plugin ${target.plugin})';
              }
              return targetItem;
            })
            .join('\n');
        _logger.printWarning(
          'The following target(s) do not support arm64 architecture, which is a requirement for '
          'Apple Silicon iOS 26+ simulators:\n'
          '$list\n\n'
          'Please contact plugin maintainers to request arm64 support to continue to be able to '
          'use the plugin on a simulator.',
        );
      }
    }

    return !buildSettings.contains(RegExp(r'EXCLUDED_ARCHS.*\barm64\b'));
  }

  /// Returns a list of targets and their associated plugin (if found) that exclude arm64 architecture.
  Future<List<({String target, String? plugin})>> _targetsExcludingArm(String buildSettings) async {
    final Map<String, List<String>> cocoapodsDependencyGraph = _cocoapodsDependencyGraph();
    final pluginNames = <String>{
      for (final Plugin plugin in await getPlugins())
        if (plugin.platforms.containsKey(IOSPlugin.kConfigKey)) plugin.name,
    };
    final targetHeaderPattern = RegExp(
      r'^Build settings for action build and target "?([^":\r\n]+)"?:\s*$',
    );

    final List<({String target, String? plugin})> foundTargets = [];
    String? currentTarget;
    for (final String eachLine in buildSettings.split('\n')) {
      final String settingsLine = eachLine.trim();
      final RegExpMatch? headerMatch = targetHeaderPattern.firstMatch(settingsLine);
      if (headerMatch != null) {
        currentTarget = headerMatch.group(1)!.trim();
        continue;
      }
      if (currentTarget == null ||
          !settingsLine.startsWith('EXCLUDED_ARCHS') ||
          !settingsLine.contains('=')) {
        continue;
      }
      final Iterable<String> tokens = settingsLine.split(' ');
      if (!tokens.contains('arm64')) {
        continue;
      }

      if (pluginNames.contains(currentTarget)) {
        foundTargets.add((target: currentTarget, plugin: currentTarget));
      } else {
        // If it's not a plugin, it may be a transitive dependency of a plugin
        final String? parentPlugin = _pluginUsingDependency(
          targetName: currentTarget,
          pluginNames: pluginNames.toList(),
          cocoapodsDependencyGraph: cocoapodsDependencyGraph,
        );
        if (parentPlugin != null) {
          foundTargets.add((target: currentTarget, plugin: parentPlugin));
        } else if (currentTarget.startsWith('Pods-')) {
          // Skip Pods- targets since they are not actual dependencies.
          continue;
        } else {
          foundTargets.add((target: currentTarget, plugin: null));
        }
      }
    }
    return foundTargets;
  }

  /// Returns the plugin that uses the given target.
  String? _pluginUsingDependency({
    required String targetName,
    required List<String> pluginNames,
    required Map<String, List<String>> cocoapodsDependencyGraph,
  }) {
    final String? pluginName = _findPluginForDependency(
      targetName,
      cocoapodsDependencyGraph,
      pluginNames,
    );
    if (pluginName != null) {
      return pluginName;
    }
    if (targetName.contains('-')) {
      // Resource bundle targets are prefixed with the name of the pod and then the name of the
      // resource. Strip the resource name to get the pod name.
      return _findPluginForDependency(
        targetName.split('-').first,
        cocoapodsDependencyGraph,
        pluginNames,
      );
    } else {
      // Sometimes the target name is a prefix of pod name.
      // Example: target name "GoogleMLKit" and pod name "GoogleMLKit/Translate".
      return _findPluginForDependency(
        targetName,
        cocoapodsDependencyGraph,
        pluginNames,
        searchByPrefix: true,
      );
    }
  }

  /// Returns a map of pods and their dependencies.
  Map<String, List<String>> _cocoapodsDependencyGraph() {
    final Map<String, List<String>> podDependencies = {};
    try {
      if (podfileLock.existsSync()) {
        final String podfileLockString = podfileLock.readAsStringSync().split('\n\n').first;
        final dynamic podsYaml = yaml.loadYaml(podfileLockString);
        if (podsYaml is yaml.YamlMap) {
          final dynamic podsList = podsYaml['PODS'];
          if (podsList is List<dynamic>) {
            // ignore: specify_nonobvious_local_variable_types
            for (final dynamic pod in podsList) {
              if (pod is yaml.YamlMap) {
                final name = pod.keys.first as String;
                final dynamic value = pod.value[name];
                if (value is yaml.YamlList) {
                  podDependencies[name.split(' ').first] = value
                      .map((dep) => (dep as String).split(' ').first)
                      .toList();
                }
              }
            }
          }
        }
      }
    } on Exception catch (e) {
      _logger.printTrace('Failed to parse podfile.lock: $e');
    }

    return podDependencies;
  }

  /// Recursively searches the pod dependency graph for a Flutter plugin that uses the given target.
  String? _findPluginForDependency(
    String targetName,
    Map<String, List<String>> cocoapodTree,
    List<String> pluginNames, {
    bool searchByPrefix = false,
  }) {
    for (final MapEntry<String, List<String>> pod in cocoapodTree.entries) {
      final String podName = pod.key;
      final List<String> podDependencies = pod.value;
      bool podHasTargetAsDependency;
      if (searchByPrefix) {
        podHasTargetAsDependency = podDependencies.any((dep) => dep.startsWith('$targetName/'));
      } else {
        podHasTargetAsDependency = podDependencies.contains(targetName);
      }
      if (podHasTargetAsDependency) {
        if (pluginNames.contains(podName)) {
          return podName;
        }
        return _findPluginForDependency(podName, cocoapodTree, pluginNames);
      }
    }
    return null;
  }

  @override
  bool existsSync() {
    return isEphemeralModule || _editableDirectory.existsSync();
  }

  /// Outputs universal link related project settings of the iOS sub-project into
  /// a json file.
  ///
  /// The return future will resolve to string path to the output file.
  Future<String> outputsUniversalLinkSettings({
    required String configuration,
    required String target,
  }) async {
    final context = XcodeProjectBuildContext(configuration: configuration, target: target);
    final File file = await parent.buildDirectory
        .childDirectory('deeplink_data')
        .childFile('universal-link-settings-$configuration-$target.json')
        .create(recursive: true);

    await file.writeAsString(
      jsonEncode(<String, Object?>{
        'bundleIdentifier': await _productBundleIdentifierWithBuildContext(context),
        'teamIdentifier': await _getTeamIdentifier(context),
        'associatedDomains': await _getAssociatedDomains(context),
      }),
    );
    return file.absolute.path;
  }

  /// The product bundle identifier of the host app, or null if not set or if
  /// iOS tooling needed to read it is not installed.
  Future<String?> productBundleIdentifier(BuildInfo? buildInfo) async {
    if (!existsSync()) {
      return null;
    }

    XcodeProjectBuildContext? buildContext;
    final XcodeProjectInfo? info = await projectInfo();
    if (info != null) {
      final String? scheme = info.schemeFor(buildInfo);
      if (scheme == null) {
        info.reportFlavorNotFoundAndExit();
      }
      final String? configuration = info.buildConfigurationFor(buildInfo, scheme);
      buildContext = XcodeProjectBuildContext(configuration: configuration, scheme: scheme);
    }
    return _productBundleIdentifierWithBuildContext(buildContext);
  }

  Future<String?> _productBundleIdentifierWithBuildContext(
    XcodeProjectBuildContext? buildContext,
  ) async {
    if (!existsSync()) {
      return null;
    }
    if (_productBundleIdentifiers.containsKey(buildContext)) {
      return _productBundleIdentifiers[buildContext];
    }
    return _productBundleIdentifiers[buildContext] = await _parseProductBundleIdentifier(
      buildContext,
    );
  }

  final _productBundleIdentifiers = <XcodeProjectBuildContext?, String?>{};

  Future<String?> _parseProductBundleIdentifier(XcodeProjectBuildContext? buildContext) async {
    String? fromPlist;
    final File defaultInfoPlist = defaultHostInfoPlist;
    // Users can change the location of the Info.plist.
    // Try parsing the default, first.
    if (defaultInfoPlist.existsSync()) {
      try {
        fromPlist = _plistParser?.getValueFromFile<String>(
          defaultHostInfoPlist.path,
          PlistParser.kCFBundleIdentifierKey,
        );
      } on FileNotFoundException {
        // iOS tooling not found; likely not running OSX; let [fromPlist] be null
      }
      if (fromPlist != null && !fromPlist.contains(r'$')) {
        // Info.plist has no build variables in product bundle ID.
        return fromPlist;
      }
    }
    if (buildContext == null) {
      // Getting build settings to evaluate info.Plist requires a context.
      return null;
    }

    final Map<String, String>? allBuildSettings = await _buildSettingsForXcodeProjectBuildContext(
      buildContext,
    );
    if (allBuildSettings != null) {
      if (fromPlist != null) {
        // Perform variable substitution using build settings.
        return substituteXcodeVariables(fromPlist, allBuildSettings);
      }
      return allBuildSettings[kProductBundleIdKey];
    }

    // On non-macOS platforms, parse the first PRODUCT_BUNDLE_IDENTIFIER from
    // the project file. This can return the wrong bundle identifier if additional
    // bundles have been added to the project and are found first, like frameworks
    // or companion watchOS projects. However, on non-macOS platforms this is
    // only used for display purposes and to regenerate organization names, so
    // best-effort is probably fine.
    final String? fromPbxproj = firstMatchInFile(
      xcodeProjectInfoFile,
      _productBundleIdPattern,
    )?.group(2);
    if (fromPbxproj != null && (fromPlist == null || fromPlist == _kProductBundleIdVariable)) {
      return fromPbxproj;
    }
    return null;
  }

  Future<String?> _getTeamIdentifier(XcodeProjectBuildContext buildContext) async {
    final Map<String, String>? buildSettings = await _buildSettingsForXcodeProjectBuildContext(
      buildContext,
    );
    return buildSettings?[kTeamIdKey];
  }

  Future<List<String>> _getAssociatedDomains(XcodeProjectBuildContext buildContext) async {
    final Map<String, String>? buildSettings = await _buildSettingsForXcodeProjectBuildContext(
      buildContext,
    );
    if (buildSettings != null) {
      final String? entitlementPath = buildSettings[kEntitlementFilePathKey];
      if (entitlementPath != null) {
        final File entitlement = hostAppRoot.childFile(entitlementPath);
        if (entitlement.existsSync()) {
          final List<String>? domains = _plistParser
              ?.getValueFromFile<List<Object>>(entitlement.path, PlistParser.kAssociatedDomainsKey)
              ?.cast<String>();

          if (domains != null) {
            return <String>[
              for (final String domain in domains)
                if (_associatedDomainPattern.firstMatch(domain) case final RegExpMatch match)
                  match.group(1)!,
            ];
          }
        }
      }
    }
    return const <String>[];
  }

  /// The product name of the app, `My App`.
  Future<String?> productName(BuildInfo? buildInfo) async {
    if (!existsSync()) {
      return null;
    }
    return _productName ??= await _parseProductName(buildInfo);
  }

  String? _productName;

  Future<String> _parseProductName(BuildInfo? buildInfo) async {
    // The product name and bundle name are derived from the display name, which the user
    // is instructed to change in Xcode as part of deploying to the App Store.
    // https://flutter.dev/to/xcode-name-config
    // The only source of truth for the name is Xcode's interpretation of the build settings.
    String? productName;
    if (_xcodeProjectInterpreter?.isInstalled ?? false) {
      final Map<String, String>? xcodeBuildSettings = await buildSettingsForBuildInfo(buildInfo);
      if (xcodeBuildSettings != null) {
        productName = xcodeBuildSettings[kProductNameKey];
      }
    }
    if (productName == null) {
      _logger.printTrace('$kProductNameKey not present, defaulting to $hostAppProjectName');
    }
    return productName ?? XcodeBasedProject._defaultHostAppName;
  }

  Future<void> ensureReadyForPlatformSpecificTooling({
    required PlistParser plistParser,
    required TemplateLocator templateLocator,
    required TemplateRenderer templateRenderer,
    required ToolContext toolContext,
  }) async {
    final Cache cache = toolContext.cache;
    await _regenerateModuleFromTemplateIfNeeded(
      plistParser: plistParser,
      templateLocator: templateLocator,
      templateRenderer: templateRenderer,
      toolContext: toolContext,
    );
    await _updateLLDBIfNeeded(cache: cache, templateRenderer: templateRenderer);
    if (!_flutterLibRoot.existsSync()) {
      return;
    }
    await _updateGeneratedXcodeConfigIfNeeded(toolContext: toolContext);
  }

  /// Check if one the [XcodeProjectInfo.targets] of the project is
  /// a watchOS companion app target.
  Future<bool> containsWatchCompanion({
    required XcodeProjectInfo projectInfo,
    required BuildInfo buildInfo,
    String? deviceId,
  }) async {
    final String? bundleIdentifier = await productBundleIdentifier(buildInfo);
    // A bundle identifier is required for a companion app.
    if (bundleIdentifier == null) {
      return false;
    }
    for (final String target in projectInfo.targets) {
      // Create Info.plist file of the target.
      final File infoFile = hostAppRoot.childDirectory(target).childFile('Info.plist');
      // In older versions of Xcode, if the target was a watchOS companion app,
      // the Info.plist file of the target contained the key WKCompanionAppBundleIdentifier.
      if (infoFile.existsSync()) {
        final String? fromPlist = _plistParser?.getValueFromFile<String>(
          infoFile.path,
          'WKCompanionAppBundleIdentifier',
        );
        if (bundleIdentifier == fromPlist) {
          return true;
        }

        // The key WKCompanionAppBundleIdentifier might contain an xcode variable
        // that needs to be substituted before comparing it with bundle id
        if (fromPlist != null && fromPlist.contains(r'$')) {
          final Map<String, String>? allBuildSettings = await buildSettingsForBuildInfo(
            buildInfo,
            deviceId: deviceId,
          );
          if (allBuildSettings != null) {
            final String substitutedVariable = substituteXcodeVariables(
              fromPlist,
              allBuildSettings,
            );
            if (substitutedVariable == bundleIdentifier) {
              return true;
            }
          }
        }
      }
    }

    // If key not found in Info.plist above, do more expensive check of build settings.
    // In newer versions of Xcode, the build settings of the watchOS companion
    // app's scheme should contain the key INFOPLIST_KEY_WKCompanionAppBundleIdentifier.
    final bool watchIdentifierFound = xcodeProjectInfoFile.readAsStringSync().contains(
      'WKCompanionAppBundleIdentifier',
    );
    if (!watchIdentifierFound) {
      return false;
    }

    final String? defaultScheme = projectInfo.schemeFor(buildInfo);
    if (defaultScheme == null) {
      projectInfo.reportFlavorNotFoundAndExit();
    }
    for (final String scheme in projectInfo.schemes) {
      // Flutter assumes single build target per scheme, so skip default scheme.
      if (scheme == defaultScheme) {
        continue;
      }

      final Map<String, String>? allBuildSettings = await buildSettingsForBuildInfo(
        buildInfo,
        scheme: scheme,
        isWatch: true,
      );
      if (allBuildSettings != null) {
        final String? fromBuild = allBuildSettings['INFOPLIST_KEY_WKCompanionAppBundleIdentifier'];
        if (bundleIdentifier == fromBuild) {
          return true;
        }
        if (fromBuild != null && fromBuild.contains(r'$')) {
          final String substitutedVariable = substituteXcodeVariables(fromBuild, allBuildSettings);
          if (substitutedVariable == bundleIdentifier) {
            return true;
          }
        }
      }
    }
    return false;
  }

  Future<void> _updateGeneratedXcodeConfigIfNeeded({required ToolContext toolContext}) async {
    if (toolContext.cache.isOlderThanToolsStamp(generatedXcodePropertiesFile)) {
      await xcode.updateGeneratedXcodeProperties(
        project: parent,
        buildInfo: BuildInfo.dummy,
        targetOverride: bundle.defaultMainPath(parent.directory.fileSystem),
        toolContext: toolContext,
      );
    }
  }

  Future<void> _updateLLDBIfNeeded({
    required Cache cache,
    required TemplateRenderer templateRenderer,
  }) async {
    if (cache.isOlderThanToolsStamp(lldbInitFile) ||
        cache.isOlderThanToolsStamp(lldbHelperPythonFile)) {
      await _renderTemplateToFile(_lldbInitTemplate, null, lldbInitFile, templateRenderer);
      await _renderTemplateToFile(
        _lldbPythonHelperTemplate,
        null,
        lldbHelperPythonFile,
        templateRenderer,
      );
    }
  }

  Future<void> _renderTemplateToFile(
    String template,
    Object? context,
    File file,
    TemplateRenderer templateRenderer,
  ) async {
    final String renderedTemplate = templateRenderer.renderString(template, context);
    await file.create(recursive: true);
    await file.writeAsString(renderedTemplate);
  }

  Future<void> _regenerateModuleFromTemplateIfNeeded({
    required PlistParser plistParser,
    required TemplateLocator templateLocator,
    required TemplateRenderer templateRenderer,
    required ToolContext toolContext,
  }) async {
    if (!isEphemeralModule) {
      return;
    }
    final ToolContext(:Cache cache, :FileSystemUtils fileSystemUtils) = toolContext;
    final bool pubspecChanged = fileSystemUtils.isOlderThanReference(
      entity: ephemeralModuleDirectory,
      referenceFile: parent.pubspecFile,
    );
    final bool toolingChanged = cache.isOlderThanToolsStamp(ephemeralModuleDirectory);
    if (!pubspecChanged && !toolingChanged) {
      return;
    }

    ErrorHandlingFileSystem.deleteIfExists(ephemeralModuleDirectory, recursive: true);
    await _overwriteFromTemplate(
      _fileSystem.path.join('module', 'ios', 'library'),
      ephemeralModuleDirectory,
      plistParser: plistParser,
      templateLocator: templateLocator,
      templateRenderer: templateRenderer,
      toolContext: toolContext,
    );
    // Add ephemeral host app, if a editable host app does not already exist.
    if (!_editableDirectory.existsSync()) {
      await _overwriteFromTemplate(
        _fileSystem.path.join('module', 'ios', 'host_app_ephemeral'),
        ephemeralModuleDirectory,
        plistParser: plistParser,
        templateLocator: templateLocator,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
      );
      if (hasPlugins(parent)) {
        await _overwriteFromTemplate(
          _fileSystem.path.join('module', 'ios', 'host_app_ephemeral_cocoapods'),
          ephemeralModuleDirectory,
          plistParser: plistParser,
          templateLocator: templateLocator,
          templateRenderer: templateRenderer,
          toolContext: toolContext,
        );
      }
    }
  }

  @override
  File get generatedXcodePropertiesFile =>
      _flutterLibRoot.childDirectory('Flutter').childFile('Generated.xcconfig');

  /// No longer compiled to this location.
  ///
  /// Used only for "flutter clean" to remove old references.
  Directory get deprecatedCompiledDartFramework =>
      _flutterLibRoot.childDirectory('Flutter').childDirectory('App.framework');

  /// No longer copied to this location.
  ///
  /// Used only for "flutter clean" to remove old references.
  Directory get deprecatedProjectFlutterFramework =>
      _flutterLibRoot.childDirectory('Flutter').childDirectory('Flutter.framework');

  /// Used only for "flutter clean" to remove old references.
  File get flutterPodspec => _flutterLibRoot.childDirectory('Flutter').childFile('Flutter.podspec');

  Directory get pluginRegistrantHost {
    return isEphemeralModule
        ? _flutterLibRoot.childDirectory('Flutter').childDirectory('FlutterPluginRegistrant')
        : _hostAppSourceDirectory(hostAppRoot);
  }

  File get pluginRegistrantHeader {
    final Directory registryDirectory = isEphemeralModule
        ? pluginRegistrantHost.childDirectory('Classes')
        : pluginRegistrantHost;
    return registryDirectory.childFile('GeneratedPluginRegistrant.h');
  }

  File get pluginRegistrantImplementation {
    final Directory registryDirectory = isEphemeralModule
        ? pluginRegistrantHost.childDirectory('Classes')
        : pluginRegistrantHost;
    return registryDirectory.childFile('GeneratedPluginRegistrant.m');
  }

  File get lldbInitFile {
    return ephemeralDirectory.childFile('flutter_lldbinit');
  }

  File get lldbHelperPythonFile {
    return ephemeralDirectory.childFile(_lldbPythonHelperTemplateName);
  }

  Future<void> _overwriteFromTemplate(
    String path,
    Directory target, {
    required PlistParser plistParser,
    required TemplateLocator templateLocator,
    required TemplateRenderer templateRenderer,
    required ToolContext toolContext,
  }) async {
    final ToolContext(
      :Config config,
      :FileSystemUtils fileSystemUtils,
      :Platform platform,
      :ProcessManager processManager,
      :AnsiTerminal terminal,
    ) = toolContext;
    final Template template = await Template.fromName(
      path,
      fileSystem: _fileSystem,
      templateManifest: null,
      logger: _logger,
      templateLocator: templateLocator,
      templateRenderer: templateRenderer,
    );
    final String iosBundleIdentifier =
        parent.manifest.iosBundleIdentifier ?? 'com.example.${parent.manifest.appName}';

    final String? iosDevelopmentTeam = await getCodeSigningIdentityDevelopmentTeam(
      processManager: processManager,
      platform: platform,
      logger: _logger,
      config: config,
      terminal: terminal,
      fileSystem: _fileSystem,
      fileSystemUtils: fileSystemUtils,
      plistParser: plistParser,
    );

    final String projectName = parent.manifest.appName;

    // The dart project_name is in snake_case, this variable is the Title Case of the Project Name.
    final String titleCaseProjectName = snakeCaseToTitleCase(projectName);

    template.render(target, <String, Object>{
      'ios': true,
      'projectName': projectName,
      'titleCaseProjectName': titleCaseProjectName,
      'iosIdentifier': iosBundleIdentifier,
      'hasIosDevelopmentTeam': iosDevelopmentTeam != null && iosDevelopmentTeam.isNotEmpty,
      'iosDevelopmentTeam': iosDevelopmentTeam ?? '',
    }, printStatusWhenWriting: false);
  }
}

/// The macOS sub project.
class MacOSProject extends XcodeBasedProject {
  MacOSProject.fromFlutter(
    this.parent, {
    super.featureFlags,
    super.xcode,
    super.xcodeProjectInterpreter,
  });

  @override
  final FlutterProject parent;

  @override
  String get pluginConfigKey => MacOSPlugin.kConfigKey;

  @override
  FlutterDarwinPlatform get darwinPlatform => FlutterDarwinPlatform.macos;

  @override
  bool existsSync() => hostAppRoot.existsSync();

  @override
  Directory get hostAppRoot => parent.directory.childDirectory('macos');

  /// The xcfilelist used to track the inputs for the Flutter script phase in
  /// the Xcode build.
  File get inputFileList => ephemeralDirectory.childFile('FlutterInputs.xcfilelist');

  /// The xcfilelist used to track the outputs for the Flutter script phase in
  /// the Xcode build.
  File get outputFileList => ephemeralDirectory.childFile('FlutterOutputs.xcfilelist');

  @override
  File get generatedXcodePropertiesFile =>
      ephemeralDirectory.childFile('Flutter-Generated.xcconfig');

  File get pluginRegistrantImplementation =>
      managedDirectory.childFile('GeneratedPluginRegistrant.swift');

  /// The 'AppDelegate.swift' file of the host app. This file might not exist if the app project uses Objective-C.
  File get appDelegateSwift => _hostAppSourceDirectory(hostAppRoot).childFile('AppDelegate.swift');

  @override
  File xcodeConfigFor(String mode) => managedDirectory.childFile('Flutter-$mode.xcconfig');

  @override
  File get generatedEnvironmentVariableExportScript =>
      ephemeralDirectory.childFile('flutter_export_environment.sh');

  /// The file where the Xcode build will write the name of the built app.
  ///
  /// Ideally this will be replaced in the future with inspection of the Runner
  /// scheme's target.
  File get nameFile => ephemeralDirectory.childFile('.app_filename');

  Future<void> ensureReadyForPlatformSpecificTooling({required ToolContext toolContext}) async {
    // TODO(stuartmorgan): Add create-from-template logic here.
    await _updateGeneratedXcodeConfigIfNeeded(toolContext: toolContext);
    _ensureFileListsExist();
  }

  /// Xcode refuses to build the Flutter Assemble target when these file lists
  /// are missing, so create them before the project is opened in Xcode.
  /// See https://github.com/flutter/flutter/issues/115804.
  void _ensureFileListsExist() {
    for (final fileList in <File>[inputFileList, outputFileList]) {
      if (!fileList.existsSync()) {
        fileList.createSync(recursive: true);
      }
    }
  }

  Future<void> _updateGeneratedXcodeConfigIfNeeded({required ToolContext toolContext}) async {
    if (toolContext.cache.isOlderThanToolsStamp(generatedXcodePropertiesFile)) {
      await xcode.updateGeneratedXcodeProperties(
        project: parent,
        buildInfo: BuildInfo.dummy,
        useMacOSConfig: true,
        toolContext: toolContext,
      );
    }
  }
}
