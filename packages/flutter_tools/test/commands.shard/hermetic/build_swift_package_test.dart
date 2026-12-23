// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/build_swift_package.dart';
import 'package:flutter_tools/src/commands/darwin_add_to_app.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/darwin/darwin.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/swift_package_manager.dart';
import 'package:flutter_tools/src/macos/swift_packages.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/platform_plugins.dart';
import 'package:flutter_tools/src/plugins.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:test_api/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../integration.shard/test_utils.dart';
import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';
import '../../src/test_flutter_command_runner.dart';

const _flutterAppPath = '/path/to/my_flutter_app';
const _flutterRoot = '/path/to/flutter';
const String _engineVersion = '1234567890abcdef1234567890abcdef12345678';
const String _iosSdkRoot =
    '/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS26.2.sdk';
const String _macosSdkRoot =
    '/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.2.sdk';
const _flutterCachePath = '/path/to/flutter/bin/cache';
const _engineArtifactPath = '$_flutterCachePath/artifacts/engine/ios/Flutter.xcframework';

void main() {
  const flutterAppDartToolPath = '$_flutterAppPath/.dart_tool';
  const flutterAppBuildPath = '$flutterAppDartToolPath/flutter_build';
  const commandFilePath =
      '/path/to/flutter/packages/flutter_tools/lib/src/commands/build_swift_package.dart';
  const nativeIntegrationSwiftPackagePath = 'output/FlutterNativeIntegration';
  const pluginRegistrantSwiftPackagePath =
      '$nativeIntegrationSwiftPackagePath/FlutterPluginRegistrant';
  const debugModeDirectoryPath = '$nativeIntegrationSwiftPackagePath/Debug';
  const debugFrameworksDirectoryPath = '$debugModeDirectoryPath/Frameworks';
  const debugNativeAssetsDirectoryPath = '$debugFrameworksDirectoryPath/NativeAssets';
  const debugCocoaPodsDirectoryPath = '$debugFrameworksDirectoryPath/CocoaPods';
  const debugPackagesDirectoryPath = '$debugModeDirectoryPath/Packages';
  const releaseModeDirectoryPath = '$nativeIntegrationSwiftPackagePath/Release';
  const releaseFrameworksDirectoryPath = '$releaseModeDirectoryPath/Frameworks';
  const releaseNativeAssetsDirectoryPath = '$releaseFrameworksDirectoryPath/NativeAssets';
  const cacheDirectoryPath = 'output/.cache';
  const scriptsDirectoryPath = 'output/Scripts';
  const debugCocoapodCache = '$cacheDirectoryPath/Debug/CocoaPods';
  const pluginsDirectoryPath = '$nativeIntegrationSwiftPackagePath/.plugins';
  const codesignIdentity = 'Apple Development: Company (TEAM_ID)';
  const codesignIdentityFile = '$cacheDirectoryPath/.codesign_identity';

  BuildSwiftPackage createCommand({
    required FileSystem fs,
    required Logger logger,
    required ProcessManager processManager,
    CocoaPods? cocoaPods,
    Platform? platform,
    FlutterVersion? flutterVersion,
  }) {
    return BuildSwiftPackage(
      codesign: FakeDarwinAddToAppCodesigning(),
      context: TestBuildCommandContext(
        analytics: FakeAnalytics(),
        buildSystem: FakeBuildSystem(),
        cocoaPods: cocoaPods ?? FakeCocoaPods(),
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
        templateLocator: TemplateLocator(flutterRoot: getFlutterRoot()),
        templateRenderer: const MustacheTemplateRenderer(),
        toolContext: FakeToolContext(
          artifacts: FakeArtifacts(_engineArtifactPath),
          cache: FakeCache(fs, _flutterRoot),
          config: Config.test(),
          flutterVersion: flutterVersion ?? FakeFlutterVersion(engineRevision: _engineVersion),
          fs: fs,
          logger: logger,
          platform: platform ?? FakePlatform(),
          processManager: processManager,
          signals: FakeSignals(),
        ),
        xcode: FakeXcode(),
      ),
      verboseHelp: false,
    );
  }

  group('BuildSwiftPackage', () {
    group('Argument Validation', () {
      test('validate platform argument', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        final BuildSwiftPackage command = createCommand(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        final runner = TestFlutterCommandRunner(
          toolContext: command.context.toolContext,
          verboseHelp: true,
        );
        runner.addCommand(command);

        expect(
          () => runner.run(<String>['swift-package', '--platform', 'invalid']),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains('"invalid" is not an allowed value for option "--platform"'),
            ),
          ),
        );
      });

      test('validate build modes argument', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        final BuildSwiftPackage command = createCommand(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        final runner = TestFlutterCommandRunner(
          toolContext: command.context.toolContext,
          verboseHelp: true,
        );
        runner.addCommand(command);

        expect(
          () => runner.run(<String>['swift-package', '--build-mode', 'invalid']),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains('"invalid" is not an allowed value for option "--build-mode"'),
            ),
          ),
        );
      });

      test(
        'generateTests is only true when --ci flag is passed, not when LUCI_CI env is set',
        () async {
          final fs = MemoryFileSystem.test();
          final logger = BufferLogger.test();
          final processManager = FakeProcessManager.list([]);
          final BuildSwiftPackage command = createCommand(
            fs: fs,
            logger: logger,
            platform: FakePlatform(environment: <String, String>{'LUCI_CI': 'True'}),
            processManager: processManager,
          );

          final runner = TestFlutterCommandRunner(
            toolContext: command.context.toolContext,
            verboseHelp: true,
          );
          runner.addCommand(command);

          await expectLater(
            () => runner.run(<String>['swift-package', '--no-pub']),
            throwsToolExit(),
          );
          expect(command.generateTests, isFalse);

          await expectLater(
            () => runner.run(<String>['--ci', 'swift-package', '--no-pub']),
            throwsToolExit(),
          );
          expect(command.generateTests, isTrue);
        },
      );

      group('for --remote flag', () {
        test('throws when version is unknown', () async {
          const frameworkVersion = '0.0.0-unknown';
          final fs = MemoryFileSystem.test();
          final logger = BufferLogger.test();
          final processManager = FakeProcessManager.list([]);
          final BuildSwiftPackage command = createCommand(
            fs: fs,
            logger: logger,
            processManager: processManager,
            flutterVersion: FakeFlutterVersion(
              frameworkVersion: frameworkVersion,
              engineRevision: _engineVersion,
            ),
          );

          final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
          fs.currentDirectory = projectDir;
          projectDir.childDirectory('ios').createSync();
          projectDir.childFile('pubspec.yaml').createSync();
          projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);

          final runner = TestFlutterCommandRunner(
            toolContext: command.context.toolContext,
            verboseHelp: true,
          );
          runner.addCommand(command);

          await expectLater(
            () => runner.run(<String>['swift-package', '--remote', '--output', '', '--no-pub']),
            throwsToolExit(
              message:
                  '--remote is only supported on the beta or stable channel. '
                  'Detected version is $frameworkVersion',
            ),
          );
        });

        test('throws when not on a released version', () async {
          const frameworkVersion = '3.24.0-0.1.pre.2';
          const gitTagVersion = GitTagVersion(
            x: 3,
            y: 24,
            z: 0,
            commits: 2,
            hash: '',
            gitTag: frameworkVersion,
          );
          final fs = MemoryFileSystem.test();
          final logger = BufferLogger.test();
          final processManager = FakeProcessManager.list([]);
          final BuildSwiftPackage command = createCommand(
            fs: fs,
            logger: logger,
            processManager: processManager,
            flutterVersion: FakeFlutterVersion(
              gitTagVersion: gitTagVersion,
              frameworkVersion: frameworkVersion,
              engineRevision: _engineVersion,
            ),
          );

          final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
          fs.currentDirectory = projectDir;
          projectDir.childDirectory('ios').createSync();
          projectDir.childFile('pubspec.yaml').createSync();
          projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);

          final runner = TestFlutterCommandRunner(
            toolContext: command.context.toolContext,
            verboseHelp: true,
          );
          runner.addCommand(command);

          await expectLater(
            () => runner.run(<String>['swift-package', '--remote', '--output', '', '--no-pub']),
            throwsToolExit(
              message:
                  '--remote is only supported on the beta or stable channel. '
                  'Detected version is $frameworkVersion',
            ),
          );
        });

        test('succeeds validation when on a released version', () async {
          const gitTagVersion = GitTagVersion(
            x: 3,
            y: 24,
            z: 0,
            commits: 0,
            hash: '',
            gitTag: '3.24.0',
          );
          final fs = MemoryFileSystem.test();
          final logger = BufferLogger.test();
          final processManager = FakeProcessManager.list([]);
          final BuildSwiftPackage command = createCommand(
            fs: fs,
            logger: logger,
            processManager: processManager,
            flutterVersion: FakeFlutterVersion(
              gitTagVersion: gitTagVersion,
              frameworkVersion: '3.24.0',
              engineRevision: _engineVersion,
            ),
          );

          final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
          fs.currentDirectory = projectDir;
          projectDir.childDirectory('ios').createSync();
          projectDir.childFile('pubspec.yaml').createSync();
          projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);

          final runner = TestFlutterCommandRunner(
            toolContext: command.context.toolContext,
            verboseHelp: true,
          );
          runner.addCommand(command);

          await expectLater(
            () => runner.run(<String>['swift-package', '--remote', '--output', '', '--no-pub']),
            throwsToolExit(message: 'Please provide a value for --output.'),
          );
        });

        test('bypasses channel validation when --ci flag is passed', () async {
          final fs = MemoryFileSystem.test();
          final logger = BufferLogger.test();
          final processManager = FakeProcessManager.list([]);
          final BuildSwiftPackage command = createCommand(
            fs: fs,
            logger: logger,
            processManager: processManager,
            flutterVersion: FakeFlutterVersion(
              frameworkVersion: '0.0.0-unknown',
              engineRevision: _engineVersion,
            ),
          );

          final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
          fs.currentDirectory = projectDir;
          projectDir.childDirectory('ios').createSync();
          projectDir.childFile('pubspec.yaml').createSync();
          projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);

          final runner = TestFlutterCommandRunner(
            toolContext: command.context.toolContext,
            verboseHelp: true,
          );
          runner.addCommand(command);

          await expectLater(
            () => runner.run(<String>[
              '--ci',
              'swift-package',
              '--remote',
              '--output',
              '',
              '--no-pub',
            ]),
            throwsToolExit(message: 'Please provide a value for --output.'),
          );
        });

        test('bypasses channel validation when LUCI_CI env is set', () async {
          final fs = MemoryFileSystem.test();
          final logger = BufferLogger.test();
          final processManager = FakeProcessManager.list([]);
          final BuildSwiftPackage command = createCommand(
            fs: fs,
            logger: logger,
            platform: FakePlatform(environment: <String, String>{'LUCI_CI': 'True'}),
            processManager: processManager,
            flutterVersion: FakeFlutterVersion(
              frameworkVersion: '0.0.0-unknown',
              engineRevision: _engineVersion,
            ),
          );

          final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
          fs.currentDirectory = projectDir;
          projectDir.childDirectory('ios').createSync();
          projectDir.childFile('pubspec.yaml').createSync();
          projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);

          final runner = TestFlutterCommandRunner(
            toolContext: command.context.toolContext,
            verboseHelp: true,
          );
          runner.addCommand(command);

          await expectLater(
            () => runner.run(<String>['swift-package', '--remote', '--output', '', '--no-pub']),
            throwsToolExit(message: 'Please provide a value for --output.'),
          );
        });
      });

      group('for output directory', () {
        late MemoryFileSystem fs;
        late FakeProcessManager processManager;
        setUpAll(() {
          fs = MemoryFileSystem.test();
          processManager = FakeProcessManager.list([]);
        });

        test('with relative path', () async {
          final logger = BufferLogger.test();
          final BuildSwiftPackage command = createCommand(
            fs: fs,
            logger: logger,
            processManager: processManager,
          );

          final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
          fs.currentDirectory = projectDir;
          projectDir.childDirectory('ios').createSync();
          projectDir.childFile('pubspec.yaml').createSync();
          projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);

          final runner = TestFlutterCommandRunner(
            toolContext: command.context.toolContext,
            verboseHelp: true,
          );
          runner.addCommand(command);

          // We expect this to fail because we're not competely mocking it out, we're just testing the output creation
          await expectLater(
            () => runner.run(<String>[
              'swift-package',
              '--output',
              'custom_output',
              '--target',
              '/project/lib/main.dart',
              '--no-pub',
            ]),
            throwsToolExit(),
          );

          expect(
            fs.directory('/project/custom_output/.cache').existsSync(),
            isTrue,
            reason: 'Directory should exist at /project/custom_output/.cache',
          );
        });

        test('with absolute path', () async {
          final logger = BufferLogger.test();
          final BuildSwiftPackage command = createCommand(
            fs: fs,
            logger: logger,
            processManager: processManager,
          );

          final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
          fs.currentDirectory = projectDir;
          projectDir.childDirectory('ios').createSync();
          projectDir.childFile('pubspec.yaml').createSync();
          projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);

          final runner = TestFlutterCommandRunner(
            toolContext: command.context.toolContext,
            verboseHelp: true,
          );
          runner.addCommand(command);

          // We expect this to fail because we're not competely mocking it out, we're just testing the output creation
          await expectLater(
            () => runner.run(<String>[
              'swift-package',
              '--output',
              '/custom_output',
              '--target',
              '/project/lib/main.dart',
              '--no-pub',
            ]),
            throwsToolExit(),
          );

          expect(
            fs.directory('/custom_output/.cache').existsSync(),
            isTrue,
            reason: 'Directory should exist at /custom_output/.cache',
          );
        });
      });

      test('module layout validation warns when targeting iOS with an ephemeral module', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        final BuildSwiftPackage command = createCommand(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
        fs.currentDirectory = projectDir;
        projectDir.childDirectory('.ios').createSync();
        projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_module
flutter:
  module:
    iosBundleIdentifier: com.example.my_module
''');
        projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);

        final runner = TestFlutterCommandRunner(
          toolContext: command.context.toolContext,
          verboseHelp: true,
        );
        runner.addCommand(command);

        await expectLater(
          () => runner.run(<String>[
            'swift-package',
            '--platform',
            'ios',
            '--target',
            '/project/lib/main.dart',
            '--no-pub',
          ]),
          throwsToolExit(),
        );

        expect(
          logger.warningText,
          contains(
            "When integrating into a native app with Swift Package Manager, it's recommended to "
            'convert the ephemeral iOS module to use a standard iOS project. Migrating to a standard '
            'project will make it incompatible with legacy CocoaPods integration.\n\n'
            '$kConvertIOSEphemeralModule',
          ),
        );
      });
    });

    test('createSourcesSymlink', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final processManager = FakeProcessManager.list([]);
      final BuildSwiftPackage command = createCommand(
        fs: fs,
        logger: logger,
        processManager: processManager,
      );
      final Directory swiftPackageOutput = fs.directory(nativeIntegrationSwiftPackagePath);
      swiftPackageOutput.createSync(recursive: true);
      command.createSourcesSymlink(swiftPackageOutput, 'Debug');
      final Link generatedSourcesLink = fs.link(pluginRegistrantSwiftPackagePath);
      expect(generatedSourcesLink, exists);
      expect(generatedSourcesLink.targetSync(), './Debug');
    });

    test('generateLLDBInitFile', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final processManager = FakeProcessManager.list([]);
      final BuildSwiftPackage command = createCommand(
        fs: fs,
        logger: logger,
        processManager: processManager,
      );
      final Directory appPath = fs.currentDirectory.childDirectory('my_flutter_app');
      appPath.childFile('ios/Flutter/ephemeral/flutter_lldbinit').createSync(recursive: true);
      appPath.childFile('ios/Flutter/ephemeral/flutter_lldb_helper.py').createSync(recursive: true);
      final Directory scriptsOutput = fs.directory(scriptsDirectoryPath);
      command.generateLLDBInitFile(
        scriptsDirectory: scriptsOutput,
        buildInfos: [BuildInfo.debug],
        project: FakeIosProject(directory: appPath),
      );
      final File lldbInitFile = scriptsOutput.childFile('flutter_lldbinit');
      final File lldbHelperPythonFile = scriptsOutput.childFile('flutter_lldb_helper.py');
      expect(lldbInitFile, exists);
      expect(lldbHelperPythonFile, exists);
    });
  });

  group('ios', () {
    group('FlutterPluginRegistrantSwiftPackage', () {
      test('generateSwiftPackage', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final package = FlutterPluginRegistrantSwiftPackage(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final pluginSwiftDependencies = FlutterPluginSwiftDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final flutterFrameworkDependency = FlutterFrameworkDependency(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        late final cocoapodDependencies = CocoaPodPluginDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        // Plugin A represents a SwiftPM plugin
        final Directory modeDirectory = fs.directory(debugModeDirectoryPath);
        final pluginA = FakePlugin(name: 'PluginA', darwinPlatform: targetPlatform);
        pluginSwiftDependencies.copiedPlugins.add((
          name: pluginA.name,
          swiftPackagePath: '$pluginsDirectoryPath/PluginA',
          packageMinimumSupportedPlatform: SwiftPackageSupportedPlatform(
            platform: SwiftPackagePlatform.ios,
            version: Version(13, 0, 0),
          ),
        ));

        // Plugin B represents a CocoaPod plugin
        final pluginB = FakePlugin(
          name: 'PluginB',
          darwinPlatform: targetPlatform,
          supportsSwiftPM: false,
        );
        fs
            .directory('$debugCocoaPodsDirectoryPath/PluginB.xcframework')
            .createSync(recursive: true);

        // Plugin C represents a Native Asset
        fs
            .directory('$debugNativeAssetsDirectoryPath/PluginC.xcframework')
            .createSync(recursive: true);

        await package.generateSwiftPackage(
          modeDirectory: modeDirectory,
          plugins: [pluginA, pluginB],
          xcodeBuildConfiguration: 'Debug',
          pluginSwiftDependencies: pluginSwiftDependencies,
          flutterFrameworkDependency: flutterFrameworkDependency,
          appAndNativeAssetsDependencies: appAndNativeAssetsDependencies,
          cocoapodDependencies: cocoapodDependencies,
          packagesForConfiguration: fs.directory(debugPackagesDirectoryPath),
          xcframeworkOutput: fs.directory(debugFrameworksDirectoryPath),
        );

        expect(logger.traceText, isEmpty);
        expect(processManager, hasNoRemainingExpectations);
        final File generatedPackageManifest = modeDirectory.childFile('Package.swift');
        expect(generatedPackageManifest, exists);
        expect(generatedPackageManifest.readAsStringSync(), '''
// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.
//
// Generated file. Do not edit.
//

import PackageDescription

// Debug

let package = Package(
    name: "FlutterPluginRegistrant",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "FlutterPluginRegistrant", type: .static, targets: ["FlutterPluginRegistrant"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "Packages/FlutterFramework"),
        .package(name: "PluginA", path: "Packages/PluginA")
    ],
    targets: [
        .target(
            name: "FlutterPluginRegistrant",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "PluginA", package: "PluginA"),
                .target(name: "PluginC"),
                .target(name: "App"),
                .target(name: "PluginB")
            ]
        ),
        .binaryTarget(
            name: "PluginC",
            path: "Frameworks/NativeAssets/PluginC.xcframework"
        ),
        .binaryTarget(
            name: "App",
            path: "Frameworks/App.xcframework"
        ),
        .binaryTarget(
            name: "PluginB",
            path: "Frameworks/CocoaPods/PluginB.xcframework"
        )
    ]
)
''');
        final File generatedSource = modeDirectory
            .childDirectory('Sources')
            .childDirectory('FlutterPluginRegistrant')
            .childFile('GeneratedPluginRegistrant.swift');
        expect(generatedSource, exists);
        expect(generatedSource.readAsStringSync(), '''
//
//  Generated file. Do not edit.
//
import Flutter
import UIKit

import PluginA
import PluginB

@objc public class GeneratedPluginRegistrant: NSObject {
    @objc public static func register(with registry: FlutterPluginRegistry) {
        if let pluginAPlugin = registry.registrar(forPlugin: "PluginAPlugin") {
            PluginAPlugin.register(with: pluginAPlugin)
        }
        if let pluginBPlugin = registry.registrar(forPlugin: "PluginBPlugin") {
            PluginBPlugin.register(with: pluginBPlugin)
        }
    }
}
''');
      });
    });

    group('FlutterFrameworkDependency', () {
      test('generateArtifacts', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: [
              'rsync',
              '-av',
              '--delete',
              '--filter',
              '- .DS_Store/',
              '--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r',
              _engineArtifactPath,
              xcframeworkOutput.path,
            ],
          ),
          FakeCommand(
            command: <String>[
              'chmod',
              '-R',
              'u+w',
              xcframeworkOutput.childDirectory('Flutter.xcframework').path,
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final flutterFrameworkDependency = FlutterFrameworkDependency(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await flutterFrameworkDependency.generateArtifacts(
          buildMode: BuildMode.debug,
          xcframeworkOutput: xcframeworkOutput,
          codesignIdentity: null,
        );
        expect(processManager, hasNoRemainingExpectations);
      });

      test('generateArtifacts and codesign', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        final Directory flutterXCFramework = xcframeworkOutput.childDirectory(
          'Flutter.xcframework',
        );
        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: [
              'rsync',
              '-av',
              '--delete',
              '--filter',
              '- .DS_Store/',
              '--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r',
              _engineArtifactPath,
              xcframeworkOutput.path,
            ],
          ),
          FakeCommand(command: <String>['chmod', '-R', 'u+w', flutterXCFramework.path]),
          FakeCommand(
            command: ['codesign', '-d', flutterXCFramework.path],
            stderr: '${flutterXCFramework.path}: code object is not signed at all',
          ),
          FakeCommand(
            command: [
              'codesign',
              '--force',
              '--sign',
              codesignIdentity,
              '--timestamp=none',
              flutterXCFramework.path,
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final flutterFrameworkDependency = FlutterFrameworkDependency(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await flutterFrameworkDependency.generateArtifacts(
          buildMode: BuildMode.debug,
          xcframeworkOutput: xcframeworkOutput,
          codesignIdentity: codesignIdentity,
        );
        expect(processManager, hasNoRemainingExpectations);
      });

      test('generateSwiftPackage', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();

        final processManager = FakeProcessManager.list([]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final flutterFrameworkDependency = FlutterFrameworkDependency(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final Directory packageDirectory = fs.directory(debugPackagesDirectoryPath);
        await flutterFrameworkDependency.generateSwiftPackage(
          packageDirectory,
          buildMode: BuildMode.debug,
          remote: false,
          requiredArtifacts: const <DevelopmentArtifact>{.iOS},
        );
        expect(packageDirectory.existsSync(), isTrue);
        final File manifest = packageDirectory
            .childDirectory('FlutterFramework')
            .childFile('Package.swift');
        expect(manifest.existsSync(), isTrue);
        expect(manifest.readAsStringSync(), '''
// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.
//
// Generated file. Do not edit.
//

import PackageDescription

let package = Package(
    name: "FlutterFramework",
    products: [
        .library(name: "FlutterFramework", targets: ["FlutterFramework"])
    ],
    dependencies: [\n        \n    ],
    targets: [
        .target(
            name: "FlutterFramework",
            dependencies: [
                .target(name: "Flutter")
            ]
        ),
        .binaryTarget(
            name: "Flutter",
            path: "../../Frameworks/Flutter.xcframework"
        )
    ]
)
''');
        final Directory xcframework = fs.directory(
          '$debugFrameworksDirectoryPath/Flutter.xcframework',
        )..createSync(recursive: true);
        expect(
          packageDirectory
              .childDirectory('FlutterFramework')
              .childDirectory('../../Frameworks/Flutter.xcframework')
              .resolveSymbolicLinksSync(),
          '/${xcframework.path}',
        );
      });

      test('generateSwiftPackage with remote = true uses checksum from engine cache', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final Directory packageDirectory = fs.directory(debugPackagesDirectoryPath);
        fs.file('$_flutterRoot/bin/cache/artifacts/engine/ios-release/artifacts.zip.checksum.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            json.encode(<String, String>{
              'url':
                  'https://storage.googleapis.com/flutter_infra_release/flutter/$_engineVersion/ios-release/artifacts.zip',
              'checksum': 'engine_cache_checksum_67890',
            }),
          );

        final processManager = FakeProcessManager.empty();
        final cache = FakeCache(fs, _flutterRoot);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          cache: cache,
        );
        final flutterFrameworkDependency = FlutterFrameworkDependency(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        await flutterFrameworkDependency.generateSwiftPackage(
          packageDirectory,
          buildMode: BuildMode.release,
          remote: true,
          requiredArtifacts: const <DevelopmentArtifact>{.iOS},
        );
        expect(processManager, hasNoRemainingExpectations);
        expect(cache.updateAllCalls, isEmpty);
        expect(packageDirectory.existsSync(), isTrue);
        final File manifest = packageDirectory
            .childDirectory('FlutterFramework')
            .childFile('Package.swift');
        expect(manifest.existsSync(), isTrue);
        expect(manifest.readAsStringSync(), '''
// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.
//
// Generated file. Do not edit.
//

import PackageDescription

let package = Package(
    name: "FlutterFramework",
    products: [
        .library(name: "FlutterFramework", targets: ["FlutterFramework"])
    ],
    dependencies: [\n        \n    ],
    targets: [
        .target(
            name: "FlutterFramework",
            dependencies: [
                .target(name: "Flutter")
            ]
        ),
        .binaryTarget(
            name: "Flutter",
            url: "https://storage.googleapis.com/flutter_infra_release/flutter/$_engineVersion/ios-release/artifacts.zip",
            checksum: "engine_cache_checksum_67890"
        )
    ]
)
''');
      });

      test('generateSwiftPackage with remote = true force updates cache when checksum is missing', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final Directory packageDirectory = fs.directory(debugPackagesDirectoryPath);
        final File checksumFile = fs.file(
          '$_flutterRoot/bin/cache/artifacts/engine/ios/artifacts.zip.checksum.json',
        );
        const expectedUrl =
            'https://storage.googleapis.com/flutter_infra_release/flutter/$_engineVersion/ios/artifacts.zip';
        final cache = FakeCache(
          fs,
          _flutterRoot,
          onUpdateAll: () {
            checksumFile
              ..createSync(recursive: true)
              ..writeAsStringSync(
                json.encode(<String, String>{
                  'url': expectedUrl,
                  'checksum': 'fake_checksum_12345',
                }),
              );
          },
        );

        final processManager = FakeProcessManager.empty();
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          cache: cache,
        );
        final flutterFrameworkDependency = FlutterFrameworkDependency(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        await flutterFrameworkDependency.generateSwiftPackage(
          packageDirectory,
          buildMode: BuildMode.debug,
          remote: true,
          requiredArtifacts: const <DevelopmentArtifact>{.iOS},
        );

        // Run again to verify checksum is read from cache without re-downloading.
        await flutterFrameworkDependency.generateSwiftPackage(
          packageDirectory,
          buildMode: BuildMode.debug,
          remote: true,
          requiredArtifacts: const <DevelopmentArtifact>{.iOS},
        );
        expect(processManager, hasNoRemainingExpectations);
        expect(cache.updateAllCalls, hasLength(1));
        expect(cache.updateAllCalls.single.artifacts, <DevelopmentArtifact>{.iOS});
        expect(cache.updateAllCalls.single.offline, isFalse);
        expect(cache.updateAllCalls.single.force, isTrue);
        final File manifest = packageDirectory
            .childDirectory('FlutterFramework')
            .childFile('Package.swift');
        expect(
          manifest.readAsStringSync(),
          contains('''
        .binaryTarget(
            name: "Flutter",
            url: "$expectedUrl",
            checksum: "fake_checksum_12345"
        )'''),
        );
      });

      test('generateSwiftPackage with remote = true throws ToolExit when checksum is still missing after force update', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final Directory packageDirectory = fs.directory(debugPackagesDirectoryPath);
        final cache = FakeCache(fs, _flutterRoot);
        final processManager = FakeProcessManager.empty();
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          cache: cache,
        );
        final flutterFrameworkDependency = FlutterFrameworkDependency(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await expectLater(
          () => flutterFrameworkDependency.generateSwiftPackage(
            packageDirectory,
            buildMode: BuildMode.release,
            remote: true,
            requiredArtifacts: const <DevelopmentArtifact>{.iOS},
          ),
          throwsToolExit(
            message:
                'Failed to get checksum for remote Flutter.xcframework. '
                'Please file an issue at https://github.com/flutter/flutter/issues/new/choose '
                'and include the verbose logs.',
          ),
        );
        expect(processManager, hasNoRemainingExpectations);
        expect(cache.updateAllCalls, hasLength(1));
        expect(cache.updateAllCalls.single.artifacts, <DevelopmentArtifact>{.iOS});
        expect(cache.updateAllCalls.single.offline, isFalse);
        expect(cache.updateAllCalls.single.force, isTrue);
        final File manifest = packageDirectory
            .childDirectory('FlutterFramework')
            .childFile('Package.swift');
        expect(manifest.existsSync(), isFalse);
      });
    });

    group('AppFrameworkAndNativeAssetsDependencies', () {
      test('generateArtifacts for Debug', () async {
        final fs = MemoryFileSystem.test();

        final logger = BufferLogger.test();
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        final Directory cacheDirectory = fs.directory(cacheDirectoryPath);
        final Directory appDirectory = fs.directory(_flutterAppPath)..createSync(recursive: true);

        fs.currentDirectory = appDirectory;

        final Directory generatedAppFramework = cacheDirectory.childDirectory(
          'Debug/macosx/App.framework',
        )..createSync(recursive: true);
        // Bundled code assets are recorded under their install name, which is
        // where the framework sits in the bundle prefixed with `@rpath/`.
        generatedAppFramework.childFile('Resources/flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '{"native-assets":{"macos_x64":{"package:my_native_asset/my_native_asset.dylib":["absolute","@rpath/my_native_asset.framework/my_native_asset"]},"macos_arm64":{"package:my_native_asset/my_native_asset.dylib":["absolute","@rpath/my_native_asset.framework/my_native_asset"]}}}',
          );
        final Directory nativeAssetFramework = cacheDirectory.childDirectory(
          'Debug/macosx/native_assets/my_native_asset.framework',
        )..createSync(recursive: true);

        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedAppFramework.path,
              '-output',
              '$debugFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              nativeAssetFramework.path,
              '-output',
              '$debugNativeAssetsDirectoryPath/my_native_asset.xcframework',
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .macos;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          buildSystem: FakeBuildSystem(
            expectations: [
              BuildExpectations(
                expectedTargetName: 'debug_macos_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Debug/macosx',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'darwin',
                  'DarwinArchs': 'x86_64 arm64',
                  'SdkRoot': _macosSdkRoot,
                  'BuildMode': 'debug',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'true',
                  'TreeShakeIcons': 'false',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
            ],
          ),
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await appAndNativeAssetsDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: cacheDirectory,
          packageConfigPath: '$flutterAppDartToolPath/package_config.json',
          targetFile: 'lib/main.dart',
          xcframeworkOutput: xcframeworkOutput,
          codesignIdentity: null,
        );
        expect(processManager, hasNoRemainingExpectations);
        expect(logger.warningText, isEmpty);
      });

      test('generateArtifacts for Release', () async {
        final fs = MemoryFileSystem.test();

        final logger = BufferLogger.test();
        final Directory xcframeworkOutput = fs.directory(releaseFrameworksDirectoryPath);
        final Directory cacheDirectory = fs.directory(cacheDirectoryPath);
        final Directory appDirectory = fs.directory(_flutterAppPath)..createSync(recursive: true);

        fs.currentDirectory = appDirectory;

        final Directory generatedAppFramework = cacheDirectory.childDirectory(
          'Release/macosx/App.framework',
        )..createSync(recursive: true);
        generatedAppFramework.childFile('Resources/flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '{"native-assets":{"macos_x64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset.framework/my_native_asset"]},"macos_arm64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset.framework/my_native_asset"]}}}',
          );
        final Directory nativeAssetFramework = cacheDirectory.childDirectory(
          'Release/macosx/native_assets/my_native_asset.framework',
        )..createSync(recursive: true);
        final Directory nativeAssetDsym = cacheDirectory.childDirectory(
          'Release/macosx/native_assets/my_native_asset.framework.dSYM',
        )..createSync(recursive: true);

        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedAppFramework.path,
              '-output',
              '$releaseFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              nativeAssetFramework.path,
              '-debug-symbols',
              nativeAssetDsym.path,
              '-output',
              '$releaseNativeAssetsDirectoryPath/my_native_asset.xcframework',
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .macos;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          buildSystem: FakeBuildSystem(
            expectations: [
              BuildExpectations(
                expectedTargetName: 'release_macos_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Release/macosx',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'darwin',
                  'DarwinArchs': 'x86_64 arm64',
                  'SdkRoot': _macosSdkRoot,
                  'BuildMode': 'release',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'false',
                  'TreeShakeIcons': 'true',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
            ],
          ),
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await appAndNativeAssetsDependencies.generateArtifacts(
          buildInfo: BuildInfo.release,
          cacheDirectory: cacheDirectory,
          packageConfigPath: '$flutterAppDartToolPath/package_config.json',
          targetFile: 'lib/main.dart',
          xcframeworkOutput: xcframeworkOutput,
          codesignIdentity: null,
        );
        expect(processManager, hasNoRemainingExpectations);
        expect(logger.warningText, isEmpty);
      });

      test('generateArtifacts and codesign', () async {
        final fs = MemoryFileSystem.test();

        final logger = BufferLogger.test();
        final Directory xcframeworkOutput = fs.directory(releaseFrameworksDirectoryPath);
        final Directory cacheDirectory = fs.directory(cacheDirectoryPath);
        final Directory appDirectory = fs.directory(_flutterAppPath)..createSync(recursive: true);

        fs.currentDirectory = appDirectory;

        final Directory generatedAppFramework = cacheDirectory.childDirectory(
          'Release/macosx/App.framework',
        )..createSync(recursive: true);
        generatedAppFramework.childFile('Resources/flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '{"native-assets":{"macos_x64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset.framework/my_native_asset"]},"macos_arm64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset.framework/my_native_asset"]}}}',
          );
        final Directory nativeAssetFramework = cacheDirectory.childDirectory(
          'Release/macosx/native_assets/my_native_asset.framework',
        )..createSync(recursive: true);
        final Directory nativeAssetDsym = cacheDirectory.childDirectory(
          'Release/macosx/native_assets/my_native_asset.framework.dSYM',
        )..createSync(recursive: true);

        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedAppFramework.path,
              '-output',
              '$releaseFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          const FakeCommand(
            command: [
              'codesign',
              '--force',
              '--sign',
              codesignIdentity,
              '$releaseFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              nativeAssetFramework.path,
              '-debug-symbols',
              nativeAssetDsym.path,
              '-output',
              '$releaseNativeAssetsDirectoryPath/my_native_asset.xcframework',
            ],
          ),
          const FakeCommand(
            command: [
              'codesign',
              '--force',
              '--sign',
              codesignIdentity,
              '$releaseNativeAssetsDirectoryPath/my_native_asset.xcframework',
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .macos;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          buildSystem: FakeBuildSystem(
            expectations: [
              BuildExpectations(
                expectedTargetName: 'release_macos_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Release/macosx',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'darwin',
                  'DarwinArchs': 'x86_64 arm64',
                  'SdkRoot': _macosSdkRoot,
                  'BuildMode': 'release',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'false',
                  'TreeShakeIcons': 'true',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
            ],
          ),
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await appAndNativeAssetsDependencies.generateArtifacts(
          buildInfo: BuildInfo.release,
          cacheDirectory: cacheDirectory,
          packageConfigPath: '$flutterAppDartToolPath/package_config.json',
          targetFile: 'lib/main.dart',
          xcframeworkOutput: xcframeworkOutput,
          codesignIdentity: codesignIdentity,
        );
        expect(processManager, hasNoRemainingExpectations);
        expect(logger.warningText, isEmpty);
      });

      test('generateArtifacts prints warning for missing native asset sdk', () async {
        final fs = MemoryFileSystem.test();

        final logger = BufferLogger.test();
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        final Directory cacheDirectory = fs.directory(cacheDirectoryPath);
        final Directory appDirectory = fs.directory(_flutterAppPath)..createSync(recursive: true);

        fs.currentDirectory = appDirectory;

        final Directory generatedAppFramework = cacheDirectory.childDirectory(
          'Debug/iphoneos/App.framework',
        )..createSync(recursive: true);
        generatedAppFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '{"native-assets":{"ios_arm64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset.framework/my_native_asset"]}}}',
          );
        final Directory nativeAssetFramework = cacheDirectory.childDirectory(
          'Debug/iphoneos/native_assets/my_native_asset.framework',
        )..createSync(recursive: true);
        final Directory generatedAppSimulatorFramework = cacheDirectory.childDirectory(
          'Debug/iphonesimulator/App.framework',
        )..createSync(recursive: true);
        generatedAppSimulatorFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync('{"native-assets":{}}');

        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedAppFramework.path,
              '-framework',
              generatedAppSimulatorFramework.path,
              '-output',
              '$debugFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              nativeAssetFramework.path,
              '-output',
              '$debugNativeAssetsDirectoryPath/my_native_asset.xcframework',
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          buildSystem: FakeBuildSystem(
            expectations: [
              BuildExpectations(
                expectedTargetName: 'debug_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Debug/iphoneos',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'debug',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'true',
                  'TreeShakeIcons': 'false',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
              BuildExpectations(
                expectedTargetName: 'debug_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Debug/iphonesimulator',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'x86_64 arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'debug',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'true',
                  'TreeShakeIcons': 'false',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
            ],
          ),
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await appAndNativeAssetsDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: cacheDirectory,
          packageConfigPath: '$flutterAppDartToolPath/package_config.json',
          targetFile: 'lib/main.dart',
          xcframeworkOutput: xcframeworkOutput,
          codesignIdentity: null,
        );

        expect(processManager, hasNoRemainingExpectations);
        expect(
          logger.warningText,
          contains('The asset "my_native_asset" does not support iOS Simulator (iphonesimulator)'),
        );
      });

      test('generateArtifacts throws error when native asset framework name mismatch', () async {
        final fs = MemoryFileSystem.test();

        final logger = BufferLogger.test();
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        final Directory cacheDirectory = fs.directory(cacheDirectoryPath);
        final Directory appDirectory = fs.directory(_flutterAppPath)..createSync(recursive: true);

        fs.currentDirectory = appDirectory;

        final Directory generatedAppFramework = cacheDirectory.childDirectory(
          'Debug/iphoneos/App.framework',
        )..createSync(recursive: true);
        generatedAppFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '{"native-assets":{"ios_arm64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset.framework/my_native_asset"]}}}',
          );
        cacheDirectory
            .childDirectory('Debug/iphoneos/native_assets/my_native_asset.framework')
            .createSync(recursive: true);
        final Directory generatedAppSimulatorFramework = cacheDirectory.childDirectory(
          'Debug/iphonesimulator/App.framework',
        )..createSync(recursive: true);
        generatedAppSimulatorFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '{"native-assets":{"ios_x64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset_sim.framework/my_native_asset"]},"ios_arm64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset_sim.framework/my_native_asset"]}}}',
          );
        cacheDirectory
            .childDirectory('Debug/iphonesimulator/native_assets/my_native_asset_sim.framework')
            .createSync(recursive: true);

        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedAppFramework.path,
              '-framework',
              generatedAppSimulatorFramework.path,
              '-output',
              '$debugFrameworksDirectoryPath/App.xcframework',
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          buildSystem: FakeBuildSystem(
            expectations: [
              BuildExpectations(
                expectedTargetName: 'debug_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Debug/iphoneos',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'debug',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'true',
                  'TreeShakeIcons': 'false',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
              BuildExpectations(
                expectedTargetName: 'debug_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Debug/iphonesimulator',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'x86_64 arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'debug',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'true',
                  'TreeShakeIcons': 'false',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
            ],
          ),
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        await expectLater(
          () => appAndNativeAssetsDependencies.generateArtifacts(
            buildInfo: BuildInfo.debug,
            cacheDirectory: cacheDirectory,
            packageConfigPath: '$flutterAppDartToolPath/package_config.json',
            targetFile: 'lib/main.dart',
            xcframeworkOutput: xcframeworkOutput,
            codesignIdentity: null,
          ),
          throwsToolExit(
            message:
                'The asset "my_native_asset" has different framework paths across platforms:\n'
                '  - iphoneos: my_native_asset.framework/my_native_asset\n'
                '  - iphonesimulator: my_native_asset_sim.framework/my_native_asset',
          ),
        );

        expect(processManager, hasNoRemainingExpectations);
        expect(logger.warningText, isEmpty);
      });

      test('generateDependencies', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        fs
            .directory('$debugNativeAssetsDirectoryPath/my_native_asset.xcframework')
            .createSync(recursive: true);
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final (
          List<SwiftPackageTargetDependency> targetDependencies,
          List<SwiftPackageTarget> packageTargets,
        ) = appAndNativeAssetsDependencies.generateDependencies(
          xcframeworkOutput: fs.directory(debugFrameworksDirectoryPath),
        );
        expect(targetDependencies.length, 2);
        expect(packageTargets.length, 2);
        expect(targetDependencies[0].format(), contains('.target(name: "my_native_asset")'));
        expect(packageTargets[0].format(), '''
.binaryTarget(
            name: "my_native_asset",
            path: "Frameworks/NativeAssets/my_native_asset.xcframework"
        )''');
        expect(targetDependencies[1].format(), contains('.target(name: "App")'));
        expect(packageTargets[1].format(), '''
.binaryTarget(
            name: "App",
            path: "Frameworks/App.xcframework"
        )''');
      });

      for (final targetPlatform in const <FlutterDarwinPlatform>[.ios, .macos]) {
        test(
          'generateDependencies includes VMService only when present (${targetPlatform.name})',
          () {
            final fs = MemoryFileSystem.test();
            final logger = BufferLogger.test();
            final processManager = FakeProcessManager.empty();
            final Directory frameworksDirectory = fs.directory(debugFrameworksDirectoryPath)
              ..createSync(recursive: true);
            final BuildSwiftPackageUtils testUtils = _createTestUtils(
              fs: fs,
              logger: logger,
              processManager: processManager,
            );
            final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
              targetPlatform: targetPlatform,
              utils: testUtils,
            );

            final (
              List<SwiftPackageTargetDependency> depsWithoutVmService,
              List<SwiftPackageTarget> targetsWithoutVmService,
            ) = appAndNativeAssetsDependencies.generateDependencies(
              xcframeworkOutput: frameworksDirectory,
            );
            expect(depsWithoutVmService.length, 1);
            expect(targetsWithoutVmService.length, 1);
            expect(depsWithoutVmService[0].format(), contains('.target(name: "App")'));

            frameworksDirectory.childDirectory('VMService.xcframework').createSync(recursive: true);
            final (
              List<SwiftPackageTargetDependency> depsWithVmService,
              List<SwiftPackageTarget> targetsWithVmService,
            ) = appAndNativeAssetsDependencies.generateDependencies(
              xcframeworkOutput: frameworksDirectory,
            );
            expect(depsWithVmService.length, 2);
            expect(targetsWithVmService.length, 2);
            expect(depsWithVmService[0].format(), contains('.target(name: "App")'));
            expect(targetsWithVmService[0].format(), '''
.binaryTarget(
            name: "App",
            path: "Frameworks/App.xcframework"
        )''');
            expect(depsWithVmService[1].format(), contains('.target(name: "VMService")'));
            expect(targetsWithVmService[1].format(), '''
.binaryTarget(
            name: "VMService",
            path: "Frameworks/VMService.xcframework"
        )''');
          },
        );
      }

      test('generateArtifacts creates VMService.xcframework only in profile mode', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const profileFrameworksDirectoryPath =
            '$nativeIntegrationSwiftPackagePath/Profile/Frameworks';
        const releaseFrameworksDirectoryPath =
            '$nativeIntegrationSwiftPackagePath/Release/Frameworks';
        final Directory profileXcframeworkOutput = fs.directory(profileFrameworksDirectoryPath);
        final Directory releaseXcframeworkOutput = fs.directory(releaseFrameworksDirectoryPath);
        final Directory cacheDirectory = fs.directory(cacheDirectoryPath);
        final Directory appDirectory = fs.directory(_flutterAppPath)..createSync(recursive: true);
        fs.currentDirectory = appDirectory;

        final Directory generatedAppFramework = cacheDirectory.childDirectory(
          'Profile/iphoneos/App.framework',
        )..createSync(recursive: true);
        generatedAppFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync('{"native-assets":{}}');
        final Directory generatedVmServiceFramework = cacheDirectory.childDirectory(
          'Profile/iphoneos/VMService.framework',
        )..createSync(recursive: true);
        final Directory generatedAppSimulatorFramework = cacheDirectory.childDirectory(
          'Profile/iphonesimulator/App.framework',
        )..createSync(recursive: true);
        generatedAppSimulatorFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync('{"native-assets":{}}');
        final Directory generatedVmServiceSimulatorFramework = cacheDirectory.childDirectory(
          'Profile/iphonesimulator/VMService.framework',
        )..createSync(recursive: true);
        final Directory generatedReleaseAppFramework = cacheDirectory.childDirectory(
          'Release/iphoneos/App.framework',
        )..createSync(recursive: true);
        generatedReleaseAppFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync('{"native-assets":{}}');
        final Directory generatedReleaseAppSimulatorFramework = cacheDirectory.childDirectory(
          'Release/iphonesimulator/App.framework',
        )..createSync(recursive: true);
        generatedReleaseAppSimulatorFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync('{"native-assets":{}}');

        final processManager = FakeProcessManager.list(<FakeCommand>[
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedAppFramework.path,
              '-framework',
              generatedAppSimulatorFramework.path,
              '-output',
              '$profileFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          const FakeCommand(
            command: <String>[
              'codesign',
              '--force',
              '--sign',
              codesignIdentity,
              '--timestamp=none',
              '$profileFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedVmServiceFramework.path,
              '-framework',
              generatedVmServiceSimulatorFramework.path,
              '-output',
              '$profileFrameworksDirectoryPath/VMService.xcframework',
            ],
            onRun: (_) {
              profileXcframeworkOutput
                  .childDirectory('VMService.xcframework')
                  .createSync(recursive: true);
            },
          ),
          const FakeCommand(
            command: <String>[
              'codesign',
              '--force',
              '--sign',
              codesignIdentity,
              '--timestamp=none',
              '$profileFrameworksDirectoryPath/VMService.xcframework',
            ],
          ),
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedReleaseAppFramework.path,
              '-framework',
              generatedReleaseAppSimulatorFramework.path,
              '-output',
              '$releaseFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          const FakeCommand(
            command: <String>[
              'codesign',
              '--force',
              '--sign',
              codesignIdentity,
              '$releaseFrameworksDirectoryPath/App.xcframework',
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          buildSystem: FakeBuildSystem(
            expectations: <BuildExpectations>[
              BuildExpectations(
                expectedTargetName: 'profile_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Profile/iphoneos',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'profile',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'false',
                  'TreeShakeIcons': 'true',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
              BuildExpectations(
                expectedTargetName: 'debug_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Profile/iphonesimulator',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'x86_64 arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'profile',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'false',
                  'TreeShakeIcons': 'true',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
              BuildExpectations(
                expectedTargetName: 'release_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Release/iphoneos',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'release',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'false',
                  'TreeShakeIcons': 'true',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
              BuildExpectations(
                expectedTargetName: 'debug_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Release/iphonesimulator',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'x86_64 arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'release',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'false',
                  'TreeShakeIcons': 'true',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
            ],
          ),
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await appAndNativeAssetsDependencies.generateArtifacts(
          buildInfo: BuildInfo.profile,
          cacheDirectory: cacheDirectory,
          packageConfigPath: '$flutterAppDartToolPath/package_config.json',
          targetFile: 'lib/main.dart',
          xcframeworkOutput: profileXcframeworkOutput,
          codesignIdentity: codesignIdentity,
        );
        expect(profileXcframeworkOutput.childDirectory('VMService.xcframework'), exists);

        await appAndNativeAssetsDependencies.generateArtifacts(
          buildInfo: BuildInfo.release,
          cacheDirectory: cacheDirectory,
          packageConfigPath: '$flutterAppDartToolPath/package_config.json',
          targetFile: 'lib/main.dart',
          xcframeworkOutput: releaseXcframeworkOutput,
          codesignIdentity: codesignIdentity,
        );
        expect(releaseXcframeworkOutput.childDirectory('VMService.xcframework'), isNot(exists));

        expect(processManager, hasNoRemainingExpectations);
        expect(logger.warningText, isEmpty);
      });

      test('determineTarget', () {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final Target iphoneDebugTarget = appAndNativeAssetsDependencies.determineTarget(
          targetPlatform,
          XcodeSdk.IPhoneOS,
          BuildInfo.debug,
        );
        final Target iphoneProfileTarget = appAndNativeAssetsDependencies.determineTarget(
          targetPlatform,
          XcodeSdk.IPhoneOS,
          BuildInfo.profile,
        );
        final Target iphoneReleaseTarget = appAndNativeAssetsDependencies.determineTarget(
          targetPlatform,
          XcodeSdk.IPhoneOS,
          BuildInfo.release,
        );
        final Target simulatorDebugTarget = appAndNativeAssetsDependencies.determineTarget(
          targetPlatform,
          XcodeSdk.IPhoneSimulator,
          BuildInfo.debug,
        );
        final Target simulatorProfileTarget = appAndNativeAssetsDependencies.determineTarget(
          targetPlatform,
          XcodeSdk.IPhoneSimulator,
          BuildInfo.profile,
        );
        final Target simulatorReleaseTarget = appAndNativeAssetsDependencies.determineTarget(
          targetPlatform,
          XcodeSdk.IPhoneSimulator,
          BuildInfo.release,
        );
        expect(iphoneDebugTarget.name, 'debug_ios_bundle_flutter_assets');
        expect(iphoneProfileTarget.name, 'profile_ios_bundle_flutter_assets');
        expect(iphoneReleaseTarget.name, 'release_ios_bundle_flutter_assets');
        expect(simulatorDebugTarget.name, 'debug_ios_bundle_flutter_assets');
        expect(simulatorProfileTarget.name, 'debug_ios_bundle_flutter_assets');
        expect(simulatorReleaseTarget.name, 'debug_ios_bundle_flutter_assets');
      });
    });

    group('CocoaPodPluginDependencies', () {
      test('generateArtifacts', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .ios;
        final Directory podsDirectory = fs.directory('$_flutterAppPath/${targetPlatform.name}/Pods')
          ..createSync(recursive: true);
        _createPodFingerprintFiles(fs: fs, platformName: targetPlatform.name);
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        const iphoneosDirPath = '$debugCocoapodCache/iphoneos';
        const iphoneosCocoapodPluginPath =
            '$iphoneosDirPath/Debug-iphoneos/cocoapod_plugin/cocoapod_plugin.framework';
        const simulatorDirPath = '$debugCocoapodCache/iphonesimulator';
        const simulatorCocoapodPluginPath =
            '$simulatorDirPath/Debug-iphonesimulator/cocoapod_plugin/cocoapod_plugin.framework';
        const cocoapodPluginXCFrameworkPath =
            '$debugCocoaPodsDirectoryPath/cocoapod_plugin.xcframework';
        final File identityFile = fs.file(codesignIdentityFile);
        identityFile
          ..createSync(recursive: true)
          ..writeAsStringSync('');

        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphoneos',
              '-configuration',
              'Debug',
              'SYMROOT=$iphoneosDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
            ],
            onRun: (command) {
              fs.directory(iphoneosCocoapodPluginPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphonesimulator',
              '-configuration',
              'Debug',
              'SYMROOT=$simulatorDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
            ],
            onRun: (command) {
              fs.directory(simulatorCocoapodPluginPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              iphoneosCocoapodPluginPath,
              '-framework',
              simulatorCocoapodPluginPath,
              '-output',
              cocoapodPluginXCFrameworkPath,
            ],
            onRun: (command) {
              fs.directory(cocoapodPluginXCFrameworkPath).createSync(recursive: true);
            },
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final cocoapodDependencies = CocoaPodPluginDependenciesSkipPodProcessing(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await cocoapodDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: fs.directory(cacheDirectoryPath),
          xcframeworkOutput: xcframeworkOutput,
          buildStatic: false,
          codesignIdentity: null,
          codesignIdentityFile: identityFile,
        );

        // Run again to verify fingerprinter caches
        await cocoapodDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: fs.directory(cacheDirectoryPath),
          xcframeworkOutput: xcframeworkOutput,
          buildStatic: false,
          codesignIdentity: null,
          codesignIdentityFile: identityFile,
        );
        expect(processManager, hasNoRemainingExpectations);
      });

      test('generateArtifacts module overwrites podspec and skips FlutterPluginRegistrant', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .ios;
        fs.directory('$_flutterAppPath/${targetPlatform.name}/Pods').createSync(recursive: true);
        _createPodFingerprintFiles(fs: fs, platformName: targetPlatform.name);
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        const iphoneosDirPath = '$debugCocoapodCache/iphoneos';
        const simulatorDirPath = '$debugCocoapodCache/iphonesimulator';
        const iphoneosRegistrantPath =
            '$iphoneosDirPath/Debug-iphoneos/FlutterPluginRegistrant/FlutterPluginRegistrant.framework';
        final File identityFile = fs.file(codesignIdentityFile);
        identityFile
          ..createSync(recursive: true)
          ..writeAsStringSync('');

        final Directory podsDirectory = fs.directory(
          '$_flutterAppPath/${targetPlatform.name}/Pods',
        );

        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphoneos',
              '-configuration',
              'Debug',
              'SYMROOT=$iphoneosDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
            ],
            onRun: (command) {
              fs.file(iphoneosRegistrantPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphonesimulator',
              '-configuration',
              'Debug',
              'SYMROOT=$simulatorDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
            ],
            onRun: (command) {
              const simulatorRegistrantPath =
                  '$simulatorDirPath/Debug-iphonesimulator/FlutterPluginRegistrant/FlutterPluginRegistrant.framework';
              fs.file(simulatorRegistrantPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          isModule: true,
        );
        final cocoapodDependencies = CocoaPodPluginDependenciesSkipPodProcessing(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await cocoapodDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: fs.directory(cacheDirectoryPath),
          xcframeworkOutput: xcframeworkOutput,
          buildStatic: false,
          codesignIdentity: null,
          codesignIdentityFile: identityFile,
        );

        final Directory moduleFlutterPluginRegistrant = fs
            .directory(_flutterAppPath)
            .childDirectory('ios/Flutter/FlutterPluginRegistrant');

        final File podspec = moduleFlutterPluginRegistrant.childFile(
          'FlutterPluginRegistrant.podspec',
        );
        expect(podspec.existsSync(), true);

        final File header = moduleFlutterPluginRegistrant
            .childDirectory('Classes')
            .childFile('GeneratedPluginRegistrant.h');
        expect(header.existsSync(), true);

        final File implementation = moduleFlutterPluginRegistrant
            .childDirectory('Classes')
            .childFile('GeneratedPluginRegistrant.m');
        expect(implementation.existsSync(), true);

        expect(processManager, hasNoRemainingExpectations);
      });

      test('generateArtifacts static', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .ios;
        final Directory podsDirectory = fs.directory('$_flutterAppPath/${targetPlatform.name}/Pods')
          ..createSync(recursive: true);
        _createPodFingerprintFiles(fs: fs, platformName: targetPlatform.name);
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        const iphoneosDirPath = '$debugCocoapodCache/iphoneos';
        const iphoneosCocoapodPluginPath =
            '$iphoneosDirPath/Debug-iphoneos/cocoapod_plugin/cocoapod_plugin.framework';
        const simulatorDirPath = '$debugCocoapodCache/iphonesimulator';
        const simulatorCocoapodPluginPath =
            '$simulatorDirPath/Debug-iphonesimulator/cocoapod_plugin/cocoapod_plugin.framework';
        const cocoapodPluginXCFrameworkPath =
            '$debugCocoaPodsDirectoryPath/cocoapod_plugin.xcframework';
        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphoneos',
              '-configuration',
              'Debug',
              'SYMROOT=$iphoneosDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
              'MACH_O_TYPE=staticlib',
            ],
            onRun: (command) {
              fs.directory(iphoneosCocoapodPluginPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphonesimulator',
              '-configuration',
              'Debug',
              'SYMROOT=$simulatorDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
              'MACH_O_TYPE=staticlib',
            ],
            onRun: (command) {
              fs.directory(simulatorCocoapodPluginPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              iphoneosCocoapodPluginPath,
              '-framework',
              simulatorCocoapodPluginPath,
              '-output',
              cocoapodPluginXCFrameworkPath,
            ],
            onRun: (command) {
              fs.directory(cocoapodPluginXCFrameworkPath).createSync(recursive: true);
            },
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphoneos',
              '-configuration',
              'Debug',
              'SYMROOT=$iphoneosDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
            ],
            onRun: (command) {
              fs.directory(iphoneosCocoapodPluginPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphonesimulator',
              '-configuration',
              'Debug',
              'SYMROOT=$simulatorDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
            ],
            onRun: (command) {
              fs.directory(simulatorCocoapodPluginPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              iphoneosCocoapodPluginPath,
              '-framework',
              simulatorCocoapodPluginPath,
              '-output',
              cocoapodPluginXCFrameworkPath,
            ],
            onRun: (command) {
              fs.directory(cocoapodPluginXCFrameworkPath).createSync(recursive: true);
            },
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final cocoapodDependencies = CocoaPodPluginDependenciesSkipPodProcessing(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await cocoapodDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: fs.directory(cacheDirectoryPath),
          xcframeworkOutput: xcframeworkOutput,
          buildStatic: true,
          codesignIdentity: null,
          codesignIdentityFile: fs.file(codesignIdentityFile),
        );

        // Run again to verify fingerprinter does not match when static changes
        await cocoapodDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: fs.directory(cacheDirectoryPath),
          xcframeworkOutput: xcframeworkOutput,
          buildStatic: false,
          codesignIdentity: null,
          codesignIdentityFile: fs.file(codesignIdentityFile),
        );
        expect(processManager, hasNoRemainingExpectations);
      });

      test('generateArtifacts and codesign', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .ios;
        final Directory podsDirectory = fs.directory('$_flutterAppPath/${targetPlatform.name}/Pods')
          ..createSync(recursive: true);
        _createPodFingerprintFiles(fs: fs, platformName: targetPlatform.name);
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        const iphoneosDirPath = '$debugCocoapodCache/iphoneos';
        const iphoneosCocoapodPluginPath =
            '$iphoneosDirPath/Debug-iphoneos/cocoapod_plugin/cocoapod_plugin.framework';
        const simulatorDirPath = '$debugCocoapodCache/iphonesimulator';
        const simulatorCocoapodPluginPath =
            '$simulatorDirPath/Debug-iphonesimulator/cocoapod_plugin/cocoapod_plugin.framework';
        const cocoapodPluginXCFrameworkPath =
            '$debugCocoaPodsDirectoryPath/cocoapod_plugin.xcframework';
        final File identityFile = fs.file(codesignIdentityFile);
        identityFile
          ..createSync(recursive: true)
          ..writeAsStringSync(codesignIdentity);
        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphoneos',
              '-configuration',
              'Debug',
              'SYMROOT=$iphoneosDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
            ],
            onRun: (command) {
              fs.directory(iphoneosCocoapodPluginPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'iphonesimulator',
              '-configuration',
              'Debug',
              'SYMROOT=$simulatorDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
            ],
            onRun: (command) {
              fs.directory(simulatorCocoapodPluginPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              iphoneosCocoapodPluginPath,
              '-framework',
              simulatorCocoapodPluginPath,
              '-output',
              cocoapodPluginXCFrameworkPath,
            ],
            onRun: (command) {
              fs.directory(cocoapodPluginXCFrameworkPath).createSync(recursive: true);
            },
          ),
          const FakeCommand(
            command: [
              'codesign',
              '--force',
              '--sign',
              codesignIdentity,
              '--timestamp=none',
              cocoapodPluginXCFrameworkPath,
            ],
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final cocoapodDependencies = CocoaPodPluginDependenciesSkipPodProcessing(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await cocoapodDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: fs.directory(cacheDirectoryPath),
          xcframeworkOutput: xcframeworkOutput,
          buildStatic: false,
          codesignIdentity: codesignIdentity,
          codesignIdentityFile: identityFile,
        );

        // Run again to verify fingerprinter caches
        await cocoapodDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: fs.directory(cacheDirectoryPath),
          xcframeworkOutput: xcframeworkOutput,
          buildStatic: false,
          codesignIdentity: codesignIdentity,
          codesignIdentityFile: identityFile,
        );
        expect(processManager, hasNoRemainingExpectations);
      });

      test('generateDependencies', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        fs
            .directory('$debugCocoaPodsDirectoryPath/cocoapod_plugin.xcframework')
            .createSync(recursive: true);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final processManager = FakeProcessManager.list([]);
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final cocoapodDependencies = CocoaPodPluginDependenciesSkipPodProcessing(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        final (
          List<SwiftPackageTargetDependency> targetDependencies,
          List<SwiftPackageTarget> packageTargets,
        ) = cocoapodDependencies.generateDependencies(
          xcframeworkOutput: fs.directory(debugFrameworksDirectoryPath),
        );
        expect(targetDependencies.length, 1);
        expect(packageTargets.length, 1);
        expect(targetDependencies[0].format(), contains('.target(name: "cocoapod_plugin")'));
        expect(packageTargets[0].format(), '''
.binaryTarget(
            name: "cocoapod_plugin",
            path: "Frameworks/CocoaPods/cocoapod_plugin.xcframework"
        )''');
        expect(processManager, hasNoRemainingExpectations);
      });

      test('processPods forwards injected cocoaPods', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.empty();
        _createPodFingerprintFiles(fs: fs, platformName: 'ios');
        final Directory appDir = fs.directory(_flutterAppPath)..createSync(recursive: true);
        appDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
flutter:
  module:
    iosBundleIdentifier: com.example.my_app
''');
        writePackageConfigFiles(directory: appDir, mainLibName: 'my_app');
        final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);
        final cocoaPods = _RecordingFakeCocoaPods();
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          cocoaPods: cocoaPods,
          project: project,
        );
        final cocoapodDependencies = CocoaPodPluginDependencies(
          targetPlatform: .ios,
          utils: testUtils,
        );

        await cocoapodDependencies.processPods(project.ios, BuildInfo.debug);
        expect(cocoaPods.processPodsCalled, isTrue);
      });
    });

    group('FlutterPluginSwiftDependencies', () {
      test('processPlugins installs missing dependencies', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .ios;

        final pluginA = FakePlugin(name: 'PluginA', darwinPlatform: targetPlatform);
        final pluginB = FakePlugin(
          name: 'PluginB',
          darwinPlatform: targetPlatform,
          supportsSwiftPM: false,
        );

        final Directory appDirectory = fs.directory('/path/to/my_flutter_app')
          ..createSync(recursive: true);
        fs.currentDirectory = appDirectory;

        fs.file(commandFilePath).createSync(recursive: true);
        fs
            .directory(pluginA.path)
            .childDirectory('ios')
            .childDirectory('PluginA')
            .childFile('Package.swift')
          ..createSync(recursive: true)
          ..writeAsStringSync(_pluginManifest(pluginName: 'PluginA'));

        final processManager = FakeProcessManager.list([
          const FakeCommand(
            command: ['swift', 'package', 'dump-package'],
            stdout: '''
{
  "platforms": [
    {
      "platformName": "ios",
      "version": "15.0"
    }
  ],
  "targets": [
    {
      "name": "PluginA",
      "type": "regular"
    }
  ],
  "dependencies": []
}
''',
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-dependency',
              '../FlutterFramework',
              '--type',
              'path',
            ],
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-target-dependency',
              'FlutterFramework',
              'PluginA',
              '--package',
              'FlutterFramework',
            ],
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        final pluginSwiftDependencies = FlutterPluginSwiftDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        final Directory cacheDir = fs.directory('output/.cache')..createSync(recursive: true);
        final Directory pluginsDir = appDirectory.childDirectory(
          'output/FlutterPluginRegistrant/Plugins',
        )..createSync(recursive: true);

        await pluginSwiftDependencies.processPlugins(
          cacheDirectory: cacheDir,
          plugins: [pluginA, pluginB],
          pluginsDirectory: pluginsDir,
        );

        expect(processManager, hasNoRemainingExpectations);
        expect(pluginSwiftDependencies.copiedPlugins.length, 1);
        expect(pluginSwiftDependencies.copiedPlugins[0].name, 'PluginA');
        expect(pluginSwiftDependencies.highestSupportedVersion.version, Version(15, 0, 0));

        final File cachedManifest = cacheDir
            .childDirectory('Manifests')
            .childDirectory('PluginA')
            .childFile('Package.swift');
        expect(cachedManifest.existsSync(), isTrue);
      });

      test('generateDependencies', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        const FlutterDarwinPlatform targetPlatform = .ios;

        final Directory appDirectory = fs.directory('/path/to/my_flutter_app')
          ..createSync(recursive: true);
        fs.currentDirectory = appDirectory;

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        final pluginSwiftDependencies = FlutterPluginSwiftDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        pluginSwiftDependencies.copiedPlugins.add((
          name: 'PluginA',
          swiftPackagePath: 'output/FlutterPluginRegistrant/Plugins/PluginA',
          packageMinimumSupportedPlatform: SwiftPackageSupportedPlatform(
            platform: SwiftPackagePlatform.ios,
            version: Version(13, 0, 0),
          ),
        ));

        final Directory packagesForConfiguration = fs.directory(
          'output/FlutterPluginRegistrant/Debug/Packages',
        );
        packagesForConfiguration.createSync(recursive: true);

        final (
          List<SwiftPackagePackageDependency> packageDependencies,
          List<SwiftPackageTargetDependency> targetDependencies,
        ) = pluginSwiftDependencies.generateDependencies(
          packagesForConfiguration: packagesForConfiguration,
        );

        expect(packageDependencies.length, 1);
        expect(packageDependencies[0].format(), contains('.package(name: "PluginA"'));

        expect(targetDependencies.length, 1);
        expect(
          targetDependencies[0].format(),
          contains('.product(name: "PluginA", package: "PluginA")'),
        );

        final Link symlink = packagesForConfiguration.childLink('PluginA');
        expect(symlink.existsSync(), isTrue);
        expect(symlink.targetSync(), '../../Plugins/PluginA');
      });

      test('processPlugins uses caching', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .ios;

        final pluginA = FakePlugin(name: 'PluginA', darwinPlatform: targetPlatform);

        final Directory appDirectory = fs.directory('/path/to/my_flutter_app')
          ..createSync(recursive: true);
        fs.currentDirectory = appDirectory;

        fs.file(commandFilePath).createSync(recursive: true);
        fs
            .directory(pluginA.path)
            .childDirectory('ios')
            .childDirectory('PluginA')
            .childFile('Package.swift')
          ..createSync(recursive: true)
          ..writeAsStringSync(_pluginManifest(pluginName: 'PluginA'));

        final processManager = FakeProcessManager.list([
          const FakeCommand(
            command: ['swift', 'package', 'dump-package'],
            stdout: '''
{
  "platforms": [
    {
      "platformName": "ios",
      "version": "15.0"
    }
  ],
  "targets": [
    {
      "name": "PluginA",
      "type": "regular"
    }
  ],
  "dependencies": []
}
''',
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-dependency',
              '../FlutterFramework',
              '--type',
              'path',
            ],
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-target-dependency',
              'FlutterFramework',
              'PluginA',
              '--package',
              'FlutterFramework',
            ],
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        final pluginSwiftDependencies = FlutterPluginSwiftDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        final Directory cacheDir = fs.directory('output/.cache')..createSync(recursive: true);
        final Directory pluginsDir = appDirectory.childDirectory(
          'output/FlutterPluginRegistrant/Plugins',
        )..createSync(recursive: true);

        // First run will process normally and cache the result
        await pluginSwiftDependencies.processPlugins(
          cacheDirectory: cacheDir,
          plugins: [pluginA],
          pluginsDirectory: pluginsDir,
        );
        expect(processManager, hasNoRemainingExpectations);

        // Clear copied plugins for the second run
        pluginSwiftDependencies.copiedPlugins.clear();

        // Second run should use cache (ProcessManager has no commands left to consume)
        await pluginSwiftDependencies.processPlugins(
          cacheDirectory: cacheDir,
          plugins: [pluginA],
          pluginsDirectory: pluginsDir,
        );

        expect(processManager, hasNoRemainingExpectations);
        expect(pluginSwiftDependencies.copiedPlugins.length, 1);
        expect(pluginSwiftDependencies.copiedPlugins[0].name, 'PluginA');
        expect(pluginSwiftDependencies.highestSupportedVersion.version, Version(15, 0, 0));
        expect(logger.statusText, contains('Skipping processing plugins. No change detected.'));
      });

      test('processPlugins determines highest supported version', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .ios;

        final pluginA = FakePlugin(name: 'PluginA', darwinPlatform: targetPlatform);
        final pluginC = FakePlugin(name: 'PluginC', darwinPlatform: targetPlatform);

        final Directory appDirectory = fs.directory('/path/to/my_flutter_app')
          ..createSync(recursive: true);
        fs.currentDirectory = appDirectory;

        fs.file(commandFilePath).createSync(recursive: true);
        fs
            .directory(pluginA.path)
            .childDirectory('ios')
            .childDirectory('PluginA')
            .childFile('Package.swift')
          ..createSync(recursive: true)
          ..writeAsStringSync(_pluginManifest(pluginName: 'PluginA'));

        fs
            .directory(pluginC.path)
            .childDirectory('ios')
            .childDirectory('PluginC')
            .childFile('Package.swift')
          ..createSync(recursive: true)
          ..writeAsStringSync(_pluginManifest(pluginName: 'PluginC'));

        final processManager = FakeProcessManager.list([
          const FakeCommand(
            command: ['swift', 'package', 'dump-package'],
            stdout: '{"platforms": [{"platformName": "ios", "version": "15.0"}], "targets": [{"name": "PluginA", "type": "regular"}], "dependencies": []}',
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-dependency',
              '../FlutterFramework',
              '--type',
              'path',
            ],
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-target-dependency',
              'FlutterFramework',
              'PluginA',
              '--package',
              'FlutterFramework',
            ],
          ),
          const FakeCommand(
            command: ['swift', 'package', 'dump-package'],
            stdout: '{"platforms": [{"platformName": "ios", "version": "14.0"}], "targets": [{"name": "PluginC", "type": "regular"}], "dependencies": []}',
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-dependency',
              '../FlutterFramework',
              '--type',
              'path',
            ],
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-target-dependency',
              'FlutterFramework',
              'PluginC',
              '--package',
              'FlutterFramework',
            ],
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        final pluginSwiftDependencies = FlutterPluginSwiftDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        final Directory cacheDir = fs.directory('output/.cache')..createSync(recursive: true);
        final Directory pluginsDir = appDirectory.childDirectory(
          'output/FlutterPluginRegistrant/Plugins',
        )..createSync(recursive: true);

        await pluginSwiftDependencies.processPlugins(
          cacheDirectory: cacheDir,
          plugins: [pluginA, pluginC],
          pluginsDirectory: pluginsDir,
        );

        expect(processManager, hasNoRemainingExpectations);
        expect(pluginSwiftDependencies.highestSupportedVersion.version, Version(15, 0, 0));
        expect(pluginSwiftDependencies.copiedPlugins.length, 2);
      });

      test('processPlugins selects the platform version that matches the target platform when multiple platforms are defined', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .ios;

        final pluginA = FakePlugin(name: 'PluginA', darwinPlatform: targetPlatform);

        final Directory appDirectory = fs.directory('/path/to/my_flutter_app')
          ..createSync(recursive: true);
        fs.currentDirectory = appDirectory;

        fs.file(commandFilePath).createSync(recursive: true);
        fs
            .directory(pluginA.path)
            .childDirectory('ios')
            .childDirectory('PluginA')
            .childFile('Package.swift')
          ..createSync(recursive: true)
          ..writeAsStringSync(_pluginManifest(pluginName: 'PluginA'));

        final processManager = FakeProcessManager.list([
          const FakeCommand(
            command: ['swift', 'package', 'dump-package'],
            stdout: '''
{
  "platforms": [
    {
      "platformName": "macos",
      "version": "14.0"
    },
    {
      "platformName": "ios",
      "version": "15.0"
    }
  ],
  "targets": [
    {
      "name": "PluginA",
      "type": "regular"
    }
  ],
  "dependencies": []
}
''',
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-dependency',
              '../FlutterFramework',
              '--type',
              'path',
            ],
          ),
          const FakeCommand(
            command: [
              'swift',
              'package',
              'add-target-dependency',
              'FlutterFramework',
              'PluginA',
              '--package',
              'FlutterFramework',
            ],
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        final pluginSwiftDependencies = FlutterPluginSwiftDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        final Directory cacheDir = fs.directory('output/.cache')..createSync(recursive: true);
        final Directory pluginsDir = appDirectory.childDirectory(
          'output/FlutterPluginRegistrant/Plugins',
        )..createSync(recursive: true);

        await pluginSwiftDependencies.processPlugins(
          cacheDirectory: cacheDir,
          plugins: [pluginA],
          pluginsDirectory: pluginsDir,
        );

        expect(processManager, hasNoRemainingExpectations);
        expect(pluginSwiftDependencies.copiedPlugins.length, 1);
        expect(pluginSwiftDependencies.copiedPlugins[0].name, 'PluginA');
        expect(pluginSwiftDependencies.highestSupportedVersion.version, Version(15, 0, 0));
      });

      test('processPlugins skips injecting Flutter dependency if already present', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .ios;

        final pluginA = FakePlugin(name: 'PluginA', darwinPlatform: targetPlatform);

        final Directory appDirectory = fs.directory('/path/to/my_flutter_app')
          ..createSync(recursive: true);
        fs.currentDirectory = appDirectory;

        fs.file(commandFilePath).createSync(recursive: true);
        fs
            .directory(pluginA.path)
            .childDirectory('ios')
            .childDirectory('PluginA')
            .childFile('Package.swift')
          ..createSync(recursive: true)
          ..writeAsStringSync(_pluginManifest(pluginName: 'PluginA'));

        final processManager = FakeProcessManager.list([
          const FakeCommand(
            command: ['swift', 'package', 'dump-package'],
            stdout: '''
{
  "platforms": [
    {
      "platformName": "ios",
      "version": "15.0"
    }
  ],
  "targets": [
    {
      "name": "PluginA",
      "type": "regular"
    }
  ],
  "dependencies": [
    {
      "fileSystem": [
        {
          "identity": "flutterframework"
        }
      ]
    }
  ]
}
''',
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        final pluginSwiftDependencies = FlutterPluginSwiftDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        final Directory cacheDir = fs.directory('output/.cache')..createSync(recursive: true);
        final Directory pluginsDir = appDirectory.childDirectory(
          'output/FlutterPluginRegistrant/Plugins',
        )..createSync(recursive: true);

        await pluginSwiftDependencies.processPlugins(
          cacheDirectory: cacheDir,
          plugins: [pluginA],
          pluginsDirectory: pluginsDir,
        );

        expect(processManager, hasNoRemainingExpectations);
      });
    });
  });

  group('macos', () {
    group('FlutterPluginRegistrantSwiftPackage', () {
      test('generateSwiftPackage', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        const FlutterDarwinPlatform targetPlatform = .macos;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final package = FlutterPluginRegistrantSwiftPackage(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final pluginSwiftDependencies = FlutterPluginSwiftDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final flutterFrameworkDependency = FlutterFrameworkDependency(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        late final cocoapodDependencies = CocoaPodPluginDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final Directory modeDirectory = fs.directory(debugModeDirectoryPath);
        final pluginA = FakePlugin(name: 'PluginA', darwinPlatform: targetPlatform);
        pluginSwiftDependencies.copiedPlugins.add((
          name: pluginA.name,
          swiftPackagePath: '$pluginsDirectoryPath/PluginA',
          packageMinimumSupportedPlatform: SwiftPackageSupportedPlatform(
            platform: SwiftPackagePlatform.macos,
            version: Version(13, 0, 0),
          ),
        ));

        await package.generateSwiftPackage(
          modeDirectory: modeDirectory,
          plugins: [pluginA],
          xcodeBuildConfiguration: 'Debug',
          pluginSwiftDependencies: pluginSwiftDependencies,
          flutterFrameworkDependency: flutterFrameworkDependency,
          appAndNativeAssetsDependencies: appAndNativeAssetsDependencies,
          cocoapodDependencies: cocoapodDependencies,
          packagesForConfiguration: fs.directory(debugPackagesDirectoryPath),
          xcframeworkOutput: fs.directory(debugFrameworksDirectoryPath),
        );

        expect(logger.traceText, isEmpty);
        expect(processManager, hasNoRemainingExpectations);
        final File generatedPackageManifest = modeDirectory.childFile('Package.swift');
        expect(generatedPackageManifest, exists);
        expect(generatedPackageManifest.readAsStringSync(), '''
// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.
//
// Generated file. Do not edit.
//

import PackageDescription

// Debug

let package = Package(
    name: "FlutterPluginRegistrant",
    platforms: [
        .macOS("12.0")
    ],
    products: [
        .library(name: "FlutterPluginRegistrant", type: .static, targets: ["FlutterPluginRegistrant"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "Packages/FlutterFramework"),
        .package(name: "PluginA", path: "Packages/PluginA")
    ],
    targets: [
        .target(
            name: "FlutterPluginRegistrant",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "PluginA", package: "PluginA"),
                .target(name: "App")
            ]
        ),
        .binaryTarget(
            name: "App",
            path: "Frameworks/App.xcframework"
        )
    ]
)
''');
        final File generatedSourceImplementation = modeDirectory
            .childDirectory('Sources')
            .childDirectory('FlutterPluginRegistrant')
            .childFile('GeneratedPluginRegistrant.swift');
        expect(generatedSourceImplementation, exists);
        expect(generatedSourceImplementation.readAsStringSync(), '''
//
//  Generated file. Do not edit.
//

import FlutterMacOS
import Foundation

import PluginA

public func RegisterGeneratedPlugins(registry: FlutterPluginRegistry) {
  PluginAPlugin.register(with: registry.registrar(forPlugin: "PluginAPlugin"))
}
''');
      });
    });

    group('AppFrameworkAndNativeAssetsDependencies', () {
      test('generateArtifacts', () async {
        final fs = MemoryFileSystem.test();

        final logger = BufferLogger.test();
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        final Directory cacheDirectory = fs.directory(cacheDirectoryPath);
        final Directory appDirectory = fs.directory(_flutterAppPath)..createSync(recursive: true);

        fs.currentDirectory = appDirectory;

        final Directory generatedAppFramework = cacheDirectory.childDirectory(
          'Debug/iphoneos/App.framework',
        )..createSync(recursive: true);
        generatedAppFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '{"native-assets":{"ios_arm64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset.framework/my_native_asset"]}}}',
          );
        final Directory nativeAssetFramework = cacheDirectory.childDirectory(
          'Debug/iphoneos/native_assets/my_native_asset.framework',
        )..createSync(recursive: true);
        final Directory generatedAppSimulatorFramework = cacheDirectory.childDirectory(
          'Debug/iphonesimulator/App.framework',
        )..createSync(recursive: true);
        generatedAppSimulatorFramework.childFile('flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '{"native-assets":{"ios_x64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset.framework/my_native_asset"]},"ios_arm64":{"package:my_native_asset/my_native_asset.dylib":["absolute","my_native_asset.framework/my_native_asset"]}}}',
          );
        final Directory nativeAssetSimulatorFramework = cacheDirectory.childDirectory(
          'Debug/iphonesimulator/native_assets/my_native_asset.framework',
        )..createSync(recursive: true);

        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedAppFramework.path,
              '-framework',
              generatedAppSimulatorFramework.path,
              '-output',
              '$debugFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          FakeCommand(
            command: [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              nativeAssetFramework.path,
              '-framework',
              nativeAssetSimulatorFramework.path,
              '-output',
              '$debugNativeAssetsDirectoryPath/my_native_asset.xcframework',
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .ios;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          buildSystem: FakeBuildSystem(
            expectations: [
              BuildExpectations(
                expectedTargetName: 'debug_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Debug/iphoneos',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'debug',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'true',
                  'TreeShakeIcons': 'false',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
              BuildExpectations(
                expectedTargetName: 'debug_ios_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Debug/iphonesimulator',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'ios',
                  'IosArchs': 'x86_64 arm64',
                  'SdkRoot': _iosSdkRoot,
                  'BuildMode': 'debug',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'true',
                  'TreeShakeIcons': 'false',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
            ],
          ),
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await appAndNativeAssetsDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: cacheDirectory,
          packageConfigPath: '$flutterAppDartToolPath/package_config.json',
          targetFile: 'lib/main.dart',
          xcframeworkOutput: xcframeworkOutput,
          codesignIdentity: null,
        );
        expect(processManager, hasNoRemainingExpectations);
        expect(logger.warningText, isEmpty);
      });

      test('generateDependencies', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        const FlutterDarwinPlatform targetPlatform = .macos;
        fs
            .directory('$debugNativeAssetsDirectoryPath/my_native_asset.xcframework')
            .createSync(recursive: true);
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final (
          List<SwiftPackageTargetDependency> targetDependencies,
          List<SwiftPackageTarget> packageTargets,
        ) = appAndNativeAssetsDependencies.generateDependencies(
          xcframeworkOutput: fs.directory(debugFrameworksDirectoryPath),
        );
        expect(targetDependencies.length, 2);
        expect(packageTargets.length, 2);
        expect(targetDependencies[0].format(), contains('.target(name: "my_native_asset")'));
        expect(packageTargets[0].format(), '''
.binaryTarget(
            name: "my_native_asset",
            path: "Frameworks/NativeAssets/my_native_asset.xcframework"
        )''');
        expect(targetDependencies[1].format(), contains('.target(name: "App")'));
        expect(packageTargets[1].format(), '''
.binaryTarget(
            name: "App",
            path: "Frameworks/App.xcframework"
        )''');
      });

      test('generateArtifacts creates VMService.xcframework in profile mode on macos', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const profileFrameworksDirectoryPath =
            '$nativeIntegrationSwiftPackagePath/Profile/Frameworks';
        final Directory xcframeworkOutput = fs.directory(profileFrameworksDirectoryPath);
        final Directory cacheDirectory = fs.directory(cacheDirectoryPath);
        final Directory appDirectory = fs.directory(_flutterAppPath)..createSync(recursive: true);
        fs.currentDirectory = appDirectory;

        final Directory generatedAppFramework = cacheDirectory.childDirectory(
          'Profile/macosx/App.framework',
        )..createSync(recursive: true);
        generatedAppFramework.childFile('Resources/flutter_assets/NativeAssetsManifest.json')
          ..createSync(recursive: true)
          ..writeAsStringSync('{"native-assets":{}}');
        final Directory generatedVmServiceFramework = cacheDirectory
            .childDirectory('Profile')
            .childDirectory('macosx')
            .childDirectory('VMService.framework');
        final Directory vmServiceVersionA = generatedVmServiceFramework
            .childDirectory('Versions')
            .childDirectory('A');
        vmServiceVersionA.childFile('VMService').createSync(recursive: true);
        vmServiceVersionA
            .childDirectory('Resources')
            .childFile('Info.plist')
            .createSync(recursive: true);
        generatedVmServiceFramework.childDirectory('Versions').childLink('Current').createSync('A');
        generatedVmServiceFramework.childLink('VMService').createSync('Versions/Current/VMService');
        generatedVmServiceFramework.childLink('Resources').createSync('Versions/Current/Resources');

        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedAppFramework.path,
              '-output',
              '$profileFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          const FakeCommand(
            command: <String>[
              'codesign',
              '--force',
              '--sign',
              codesignIdentity,
              '--timestamp=none',
              '$profileFrameworksDirectoryPath/App.xcframework',
            ],
          ),
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              generatedVmServiceFramework.path,
              '-output',
              '$profileFrameworksDirectoryPath/VMService.xcframework',
            ],
            onRun: (_) {
              xcframeworkOutput.childDirectory('VMService.xcframework').createSync(recursive: true);
            },
          ),
          const FakeCommand(
            command: <String>[
              'codesign',
              '--force',
              '--sign',
              codesignIdentity,
              '--timestamp=none',
              '$profileFrameworksDirectoryPath/VMService.xcframework',
            ],
          ),
        ]);
        const FlutterDarwinPlatform targetPlatform = .macos;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
          buildSystem: FakeBuildSystem(
            expectations: <BuildExpectations>[
              BuildExpectations(
                expectedTargetName: 'profile_macos_bundle_flutter_assets',
                expectedProjectDirPath: _flutterAppPath,
                expectedPackageConfigPath: '$flutterAppDartToolPath/package_config.json',
                expectedOutputDirPath: '$cacheDirectoryPath/Profile/macosx',
                expectedBuildDirPath: '$flutterAppBuildPath/',
                expectedCacheDirPath: _flutterCachePath,
                expectedFlutterRootDirPath: _flutterRoot,
                expectedEngineVersion: _engineVersion,
                expectedDefines: <String, String>{
                  'TargetFile': 'lib/main.dart',
                  'TargetPlatform': 'darwin',
                  'DarwinArchs': 'x86_64 arm64',
                  'SdkRoot': _macosSdkRoot,
                  'BuildMode': 'profile',
                  'DartObfuscation': 'false',
                  'TrackWidgetCreation': 'false',
                  'TreeShakeIcons': 'true',
                  'BuildSwiftPackage': 'true',
                },
                expectedGenerateDartPluginRegistry: true,
              ),
            ],
          ),
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await appAndNativeAssetsDependencies.generateArtifacts(
          buildInfo: BuildInfo.profile,
          cacheDirectory: cacheDirectory,
          packageConfigPath: '$flutterAppDartToolPath/package_config.json',
          targetFile: 'lib/main.dart',
          xcframeworkOutput: xcframeworkOutput,
          codesignIdentity: codesignIdentity,
        );

        expect(processManager, hasNoRemainingExpectations);
        expect(logger.warningText, isEmpty);
        expect(xcframeworkOutput.childDirectory('VMService.xcframework').existsSync(), isTrue);
      });

      test('determineTarget', () {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        const FlutterDarwinPlatform targetPlatform = .macos;
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final appAndNativeAssetsDependencies = AppFrameworkAndNativeAssetsDependencies(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );
        final Target macosDebugTarget = appAndNativeAssetsDependencies.determineTarget(
          targetPlatform,
          XcodeSdk.MacOSX,
          BuildInfo.debug,
        );
        final Target macosProfileTarget = appAndNativeAssetsDependencies.determineTarget(
          targetPlatform,
          XcodeSdk.MacOSX,
          BuildInfo.profile,
        );
        final Target macosReleaseTarget = appAndNativeAssetsDependencies.determineTarget(
          targetPlatform,
          XcodeSdk.MacOSX,
          BuildInfo.release,
        );

        expect(macosDebugTarget.name, 'debug_macos_bundle_flutter_assets');
        expect(macosProfileTarget.name, 'profile_macos_bundle_flutter_assets');
        expect(macosReleaseTarget.name, 'release_macos_bundle_flutter_assets');
      });
    });

    group('CocoaPodPluginDependencies', () {
      test('generateArtifacts', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        const FlutterDarwinPlatform targetPlatform = .macos;
        final Directory podsDirectory = fs.directory('$_flutterAppPath/${targetPlatform.name}/Pods')
          ..createSync(recursive: true);
        _createPodFingerprintFiles(fs: fs, platformName: targetPlatform.name);
        final Directory xcframeworkOutput = fs.directory(debugFrameworksDirectoryPath);
        const macosCacheDirPath = '$debugCocoapodCache/macosx';
        const cocoapodPluginPath =
            '$macosCacheDirPath/Debug/cocoapod_plugin/cocoapod_plugin.framework';
        const cocoapodPluginXCFrameworkPath =
            '$debugCocoaPodsDirectoryPath/cocoapod_plugin.xcframework';
        final File identityFile = fs.file(codesignIdentityFile);
        identityFile
          ..createSync(recursive: true)
          ..writeAsStringSync('');
        final processManager = FakeProcessManager.list([
          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-alltargets',
              '-sdk',
              'macosx',
              '-configuration',
              'Debug',
              'SYMROOT=$macosCacheDirPath',
              'ONLY_ACTIVE_ARCH=NO',
              'BUILD_LIBRARY_FOR_DISTRIBUTION=YES',
            ],
            onRun: (command) {
              fs.directory(cocoapodPluginPath).createSync(recursive: true);
            },
            workingDirectory: podsDirectory.path,
          ),

          FakeCommand(
            command: const [
              'xcrun',
              'xcodebuild',
              '-create-xcframework',
              '-framework',
              cocoapodPluginPath,
              '-output',
              cocoapodPluginXCFrameworkPath,
            ],
            onRun: (command) {
              fs.directory(cocoapodPluginXCFrameworkPath).createSync(recursive: true);
            },
          ),
        ]);

        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final cocoapodDependencies = CocoaPodPluginDependenciesSkipPodProcessing(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        await cocoapodDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: fs.directory(cacheDirectoryPath),
          xcframeworkOutput: xcframeworkOutput,
          buildStatic: false,
          codesignIdentity: null,
          codesignIdentityFile: identityFile,
        );

        // Run again to verify fingerprinter caches
        await cocoapodDependencies.generateArtifacts(
          buildInfo: BuildInfo.debug,
          cacheDirectory: fs.directory(cacheDirectoryPath),
          xcframeworkOutput: xcframeworkOutput,
          buildStatic: false,
          codesignIdentity: null,
          codesignIdentityFile: identityFile,
        );
        expect(processManager, hasNoRemainingExpectations);
      });

      test('generateDependencies', () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        fs
            .directory('$debugCocoaPodsDirectoryPath/cocoapod_plugin.xcframework')
            .createSync(recursive: true);
        const FlutterDarwinPlatform targetPlatform = .macos;
        final processManager = FakeProcessManager.list([]);
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );
        final cocoapodDependencies = CocoaPodPluginDependenciesSkipPodProcessing(
          targetPlatform: targetPlatform,
          utils: testUtils,
        );

        final (
          List<SwiftPackageTargetDependency> targetDependencies,
          List<SwiftPackageTarget> packageTargets,
        ) = cocoapodDependencies.generateDependencies(
          xcframeworkOutput: fs.directory(debugFrameworksDirectoryPath),
        );
        expect(targetDependencies.length, 1);
        expect(packageTargets.length, 1);
        expect(targetDependencies[0].format(), contains('.target(name: "cocoapod_plugin")'));
        expect(packageTargets[0].format(), '''
.binaryTarget(
            name: "cocoapod_plugin",
            path: "Frameworks/CocoaPods/cocoapod_plugin.xcframework"
        )''');
        expect(processManager, hasNoRemainingExpectations);
      });
    });
  });

  group('FlutterNativeIntegrationSwiftPackage', () {
    test(
      'generateSwiftPackage without tests',
      () async {
        final FileSystem fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        // Set up templates in fs
        for (final FileSystemEntity fileEntity
            in fileSystem
                .directory('${getFlutterRoot()}/packages/flutter_tools/templates/add_to_app/darwin')
                .listSync(recursive: true)) {
          if (fileEntity is File) {
            fs.file(fileEntity.path).createSync(recursive: true);
            fs.file(fileEntity.path).writeAsStringSync(fileEntity.readAsStringSync());
          }
        }

        // Set up package_config.json for template imageDirectory
        final File packagesFile = fs.file(
          '${getFlutterRoot()}/packages/flutter_tools/.dart_tool/package_config.json',
        )..createSync(recursive: true);
        packagesFile.writeAsStringSync(
          json.encode(<String, Object>{
            'configVersion': 2,
            'packages': <Object>[
              <String, Object>{
                'name': 'flutter_template_images',
                'rootUri':
                    'file:///path/to/.pub-cache/hosted/pub.dev/flutter_template_images-5.0.0',
                'packageUri': 'lib/',
                'languageVersion': '3.4',
              },
            ],
          }),
        );

        final Directory outputDirectory = fs.directory('output')..createSync();
        final Directory flutterIntegrationPackage = fs.directory(nativeIntegrationSwiftPackagePath)
          ..createSync();

        final integrationPackage = FlutterNativeIntegrationSwiftPackage(
          utils: testUtils,
          generateTests: false,
          targetPlatform: FlutterDarwinPlatform.ios,
        );
        await integrationPackage.generateSwiftPackages(
          outputDirectory: outputDirectory,
          flutterIntegrationPackage: flutterIntegrationPackage,
          highestSupportedVersion: FlutterDarwinPlatform.ios.supportedPackagePlatform,
          useRemoteFlutterFramework: false,
        );

        final Directory scriptsDirectory = outputDirectory.childDirectory('Scripts');
        expect(scriptsDirectory.childFile('FlutterAssembleInputs.xcfilelist'), exists);
        expect(
          scriptsDirectory.childFile('FlutterAssembleInputs.xcfilelist').readAsStringSync(),
          r'''
$(BUILT_PRODUCTS_DIR)/Flutter.framework/Flutter
$(BUILT_PRODUCTS_DIR)/Flutter.framework/Info.plist
$(BUILT_PRODUCTS_DIR)/App.framework/App
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/Flutter.framework/Flutter
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/Flutter.framework/Info.plist
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/Flutter.framework/_CodeSignature/CodeResources
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/App.framework/App
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/App.framework/_CodeSignature/CodeResources
''',
        );

        expect(flutterIntegrationPackage.childFile('Package.swift'), exists);
        expect(flutterIntegrationPackage.childFile('Package.swift').readAsStringSync(), '''
// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.
//
// Generated file. Do not edit.
//

import PackageDescription

let package = Package(
    name: "FlutterNativeIntegration",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "FlutterNativeIntegration", targets: ["FlutterNativeIntegration"])
    ],
    dependencies: [
        .package(name: "FlutterNativeTools", path: "FlutterNativeTools"),
        .package(name: "FlutterPluginRegistrant", path: "FlutterPluginRegistrant")
    ],
    targets: [
        .target(
            name: "FlutterNativeIntegration",
            dependencies: [
                .product(name: "FlutterPluginRegistrant", package: "FlutterPluginRegistrant")
            ]
        )
    ]
)
''');

        final Directory nativeToolsPackage = flutterIntegrationPackage.childDirectory(
          'FlutterNativeTools',
        );
        expect(nativeToolsPackage.childFile('Package.swift'), exists);
        expect(nativeToolsPackage.childFile('Package.swift').readAsStringSync(), '''
// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.
//
// Generated file. Do not edit.
//

import PackageDescription

let package = Package(
    name: "FlutterNativeTools",
    products: [
        .plugin(name: "FlutterBuildModeDebugPlugin", targets: ["Switch to Debug Mode"]),
        .plugin(name: "FlutterBuildModeProfilePlugin", targets: ["Switch to Profile Mode"]),
        .plugin(name: "FlutterBuildModeReleasePlugin", targets: ["Switch to Release Mode"]),
        .executable(name: "flutter-assemble-tool", targets: ["FlutterAssembleTool"]),
        .executable(name: "flutter-prebuild-tool", targets: ["FlutterPrebuildTool"])
    ],
    dependencies: [\n        \n    ],
    targets: [
        .target(
            name: "FlutterToolHelper"
        ),
        .executableTarget(
            name: "FlutterAssembleTool",
            dependencies: [
                .target(name: "FlutterToolHelper")
            ]
        ),
        .executableTarget(
            name: "FlutterPrebuildTool",
            dependencies: [
                .target(name: "FlutterToolHelper")
            ]
        ),
        .executableTarget(
            name: "FlutterPluginTool",
            dependencies: [
                .target(name: "FlutterToolHelper")
            ]
        ),
        .plugin(
            name: "Switch to Debug Mode",
            capability: .command(
                intent: .custom(verb: "switch-to-debug", description: "Updates package to use the Debug mode Flutter framework"),
                permissions: [
                    .writeToPackageDirectory(reason: "Updates package to use the Debug mode Flutter framework"),
                ]
            ),
            dependencies: [
                .target(name: "FlutterPluginTool")
            ],
            path: "Plugins/Debug"
        ),
        .plugin(
            name: "Switch to Profile Mode",
            capability: .command(
                intent: .custom(verb: "switch-to-profile", description: "Updates package to use the Profile mode Flutter framework"),
                permissions: [
                    .writeToPackageDirectory(reason: "Updates package to use the Profile mode Flutter framework"),
                ]
            ),
            dependencies: [
                .target(name: "FlutterPluginTool")
            ],
            path: "Plugins/Profile"
        ),
        .plugin(
            name: "Switch to Release Mode",
            capability: .command(
                intent: .custom(verb: "switch-to-release", description: "Updates package to use the Release mode Flutter framework"),
                permissions: [
                    .writeToPackageDirectory(reason: "Updates package to use the Release mode Flutter framework"),
                ]
            ),
            dependencies: [
                .target(name: "FlutterPluginTool")
            ],
            path: "Plugins/Release"
        )
    ]
)
''');

        expect(
          nativeToolsPackage
              .childDirectory('Plugins')
              .childDirectory('Debug')
              .childFile('FlutterBuildModePlugin.swift')
              .readAsStringSync(),
          contains('let buildMode = "Debug"'),
        );
        expect(
          nativeToolsPackage
              .childDirectory('Plugins')
              .childDirectory('Profile')
              .childFile('FlutterBuildModePlugin.swift')
              .readAsStringSync(),
          contains('let buildMode = "Profile"'),
        );
        expect(
          nativeToolsPackage
              .childDirectory('Plugins')
              .childDirectory('Release')
              .childFile('FlutterBuildModePlugin.swift')
              .readAsStringSync(),
          contains('let buildMode = "Release"'),
        );
        expect(
          nativeToolsPackage.childDirectory('Sources').childDirectory('FlutterAssembleTool'),
          exists,
        );
        expect(
          nativeToolsPackage.childDirectory('Sources').childDirectory('FlutterPluginTool'),
          exists,
        );
        expect(
          nativeToolsPackage.childDirectory('Sources').childDirectory('FlutterToolHelper'),
          exists,
        );
        expect(
          flutterIntegrationPackage
              .childDirectory('Sources')
              .childDirectory('FlutterNativeIntegration'),
          exists,
        );
        expect(nativeToolsPackage.childDirectory('Tests'), isNot(exists));
      },
      // [intended] SwiftPM is only available on macOS and Windows fails with templating setup
      skip: !platform.isMacOS,
    );

    test(
      'generateSwiftPackage with tests',
      () async {
        final FileSystem fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final processManager = FakeProcessManager.list([]);
        final BuildSwiftPackageUtils testUtils = _createTestUtils(
          fs: fs,
          logger: logger,
          processManager: processManager,
        );

        // Set up templates in fs
        for (final FileSystemEntity fileEntity
            in fileSystem
                .directory('${getFlutterRoot()}/packages/flutter_tools/templates/add_to_app/darwin')
                .listSync(recursive: true)) {
          if (fileEntity is File) {
            fs.file(fileEntity.path).createSync(recursive: true);
            fs.file(fileEntity.path).writeAsStringSync(fileEntity.readAsStringSync());
          }
        }

        // Set up package_config.json for template imageDirectory
        final File packagesFile = fs.file(
          '${getFlutterRoot()}/packages/flutter_tools/.dart_tool/package_config.json',
        )..createSync(recursive: true);
        packagesFile.writeAsStringSync(
          json.encode(<String, Object>{
            'configVersion': 2,
            'packages': <Object>[
              <String, Object>{
                'name': 'flutter_template_images',
                'rootUri':
                    'file:///path/to/.pub-cache/hosted/pub.dev/flutter_template_images-5.0.0',
                'packageUri': 'lib/',
                'languageVersion': '3.4',
              },
            ],
          }),
        );

        final Directory outputDirectory = fs.directory('output')..createSync();
        final Directory flutterIntegrationPackage = fs.directory(nativeIntegrationSwiftPackagePath)
          ..createSync();

        final integrationPackage = FlutterNativeIntegrationSwiftPackage(
          utils: testUtils,
          generateTests: true,
          targetPlatform: FlutterDarwinPlatform.macos,
        );
        await integrationPackage.generateSwiftPackages(
          outputDirectory: outputDirectory,
          flutterIntegrationPackage: flutterIntegrationPackage,
          highestSupportedVersion: FlutterDarwinPlatform.macos.supportedPackagePlatform,
          useRemoteFlutterFramework: false,
        );

        final Directory scriptsDirectory = outputDirectory.childDirectory('Scripts');
        expect(scriptsDirectory.childFile('FlutterAssembleInputs.xcfilelist'), exists);
        expect(
          scriptsDirectory.childFile('FlutterAssembleInputs.xcfilelist').readAsStringSync(),
          r'''
$(BUILT_PRODUCTS_DIR)/FlutterMacOS.framework/Versions/A/FlutterMacOS
$(BUILT_PRODUCTS_DIR)/FlutterMacOS.framework/Versions/A/Resources/Info.plist
$(BUILT_PRODUCTS_DIR)/App.framework/Versions/A/App
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/FlutterMacOS.framework/Versions/A/FlutterMacOS
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/FlutterMacOS.framework/Versions/A/Resources/Info.plist
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/FlutterMacOS.framework/_CodeSignature/CodeResources
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/App.framework/Versions/A/App
$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/App.framework/_CodeSignature/CodeResources
''',
        );

        expect(flutterIntegrationPackage.childFile('Package.swift'), exists);
        expect(flutterIntegrationPackage.childFile('Package.swift').readAsStringSync(), '''
// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.
//
// Generated file. Do not edit.
//

import PackageDescription

let package = Package(
    name: "FlutterNativeIntegration",
    platforms: [
        .macOS("12.0")
    ],
    products: [
        .library(name: "FlutterNativeIntegration", targets: ["FlutterNativeIntegration"])
    ],
    dependencies: [
        .package(name: "FlutterNativeTools", path: "FlutterNativeTools"),
        .package(name: "FlutterPluginRegistrant", path: "FlutterPluginRegistrant")
    ],
    targets: [
        .target(
            name: "FlutterNativeIntegration",
            dependencies: [
                .product(name: "FlutterPluginRegistrant", package: "FlutterPluginRegistrant")
            ]
        )
    ]
)
''');

        final Directory nativeToolsPackage = flutterIntegrationPackage.childDirectory(
          'FlutterNativeTools',
        );
        expect(nativeToolsPackage.childFile('Package.swift'), exists);
        expect(nativeToolsPackage.childFile('Package.swift').readAsStringSync(), '''
// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.
//
// Generated file. Do not edit.
//

import PackageDescription

let package = Package(
    name: "FlutterNativeTools",
    products: [
        .plugin(name: "FlutterBuildModeDebugPlugin", targets: ["Switch to Debug Mode"]),
        .plugin(name: "FlutterBuildModeProfilePlugin", targets: ["Switch to Profile Mode"]),
        .plugin(name: "FlutterBuildModeReleasePlugin", targets: ["Switch to Release Mode"]),
        .executable(name: "flutter-assemble-tool", targets: ["FlutterAssembleTool"]),
        .executable(name: "flutter-prebuild-tool", targets: ["FlutterPrebuildTool"])
    ],
    dependencies: [\n        \n    ],
    targets: [
        .target(
            name: "FlutterToolHelper"
        ),
        .executableTarget(
            name: "FlutterAssembleTool",
            dependencies: [
                .target(name: "FlutterToolHelper")
            ]
        ),
        .executableTarget(
            name: "FlutterPrebuildTool",
            dependencies: [
                .target(name: "FlutterToolHelper")
            ]
        ),
        .executableTarget(
            name: "FlutterPluginTool",
            dependencies: [
                .target(name: "FlutterToolHelper")
            ]
        ),
        .plugin(
            name: "Switch to Debug Mode",
            capability: .command(
                intent: .custom(verb: "switch-to-debug", description: "Updates package to use the Debug mode Flutter framework"),
                permissions: [
                    .writeToPackageDirectory(reason: "Updates package to use the Debug mode Flutter framework"),
                ]
            ),
            dependencies: [
                .target(name: "FlutterPluginTool")
            ],
            path: "Plugins/Debug"
        ),
        .plugin(
            name: "Switch to Profile Mode",
            capability: .command(
                intent: .custom(verb: "switch-to-profile", description: "Updates package to use the Profile mode Flutter framework"),
                permissions: [
                    .writeToPackageDirectory(reason: "Updates package to use the Profile mode Flutter framework"),
                ]
            ),
            dependencies: [
                .target(name: "FlutterPluginTool")
            ],
            path: "Plugins/Profile"
        ),
        .plugin(
            name: "Switch to Release Mode",
            capability: .command(
                intent: .custom(verb: "switch-to-release", description: "Updates package to use the Release mode Flutter framework"),
                permissions: [
                    .writeToPackageDirectory(reason: "Updates package to use the Release mode Flutter framework"),
                ]
            ),
            dependencies: [
                .target(name: "FlutterPluginTool")
            ],
            path: "Plugins/Release"
        ),
        .testTarget(
            name: "FlutterToolTests",
            dependencies: [
                .target(name: "FlutterPluginTool"),
                .target(name: "FlutterToolHelper"),
                .target(name: "FlutterAssembleTool")
            ]
        )
    ]
)
''');

        expect(
          nativeToolsPackage
              .childDirectory('Plugins')
              .childDirectory('Debug')
              .childFile('FlutterBuildModePlugin.swift')
              .readAsStringSync(),
          contains('let buildMode = "Debug"'),
        );
        expect(
          nativeToolsPackage
              .childDirectory('Plugins')
              .childDirectory('Profile')
              .childFile('FlutterBuildModePlugin.swift')
              .readAsStringSync(),
          contains('let buildMode = "Profile"'),
        );
        expect(
          nativeToolsPackage
              .childDirectory('Plugins')
              .childDirectory('Release')
              .childFile('FlutterBuildModePlugin.swift')
              .readAsStringSync(),
          contains('let buildMode = "Release"'),
        );
        expect(
          nativeToolsPackage.childDirectory('Sources').childDirectory('FlutterAssembleTool'),
          exists,
        );
        expect(
          nativeToolsPackage.childDirectory('Sources').childDirectory('FlutterPluginTool'),
          exists,
        );
        expect(
          nativeToolsPackage.childDirectory('Sources').childDirectory('FlutterToolHelper'),
          exists,
        );
        expect(
          flutterIntegrationPackage
              .childDirectory('Sources')
              .childDirectory('FlutterNativeIntegration'),
          exists,
        );
        expect(nativeToolsPackage.childDirectory('Tests'), exists);
      },
      // [intended] SwiftPM is only available on macOS and Windows fails with templating setup
      skip: !platform.isMacOS,
    );
  });
}

String _pluginManifest({required String pluginName, String platforms = ''}) {
  if (platforms.isNotEmpty) {
    platforms =
        '''
    platforms: [
        $platforms
    ],
''';
  }
  return '''
// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "$pluginName",$platforms
    products: [
        .library(name: "${pluginName.replaceAll('_', '-')}", targets: ["$pluginName"])
    ],
    targets: [
        .target(
            name: "$pluginName",
        )
    ]
)
''';
}

/// Creates Pod directory, Podfile, Podfile.lock, and Manifest.lock. Returns the Pods directory.
void _createPodFingerprintFiles({required FileSystem fs, required String platformName}) {
  fs.file('$_flutterAppPath/$platformName/Podfile').createSync(recursive: true);
  fs.file('$_flutterAppPath/$platformName/Podfile.lock').createSync(recursive: true);
  fs.file('$_flutterAppPath/$platformName/Pods/Manifest.lock').createSync(recursive: true);
  fs.file('$_flutterRoot/packages/flutter_tools/bin/podhelper.rb').createSync(recursive: true);
  fs
      .file('$_flutterRoot/packages/flutter_tools/lib/src/commands/build_swift_package.dart')
      .createSync(recursive: true);
  fs
      .file('$_flutterAppPath/$platformName/Runner.xcodeproj/project.pbxproj')
      .createSync(recursive: true);
}

BuildSwiftPackageUtils _createTestUtils({
  required FileSystem fs,
  required Logger logger,
  required ProcessManager processManager,
  bool isModule = false,
  BuildSystem? buildSystem,
  Cache? cache,
  CocoaPods? cocoaPods,
  FlutterProject? project,
}) {
  return BuildSwiftPackageUtils(
    analytics: FakeAnalytics(),
    buildSystem: buildSystem ?? FakeBuildSystem(),
    cocoaPods: cocoaPods ?? FakeCocoaPods(),
    featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
    flutterRoot: _flutterRoot,
    project:
        project ?? FakeFlutterProject(directory: fs.directory(_flutterAppPath), isModule: isModule),
    templateLocator: TemplateLocator(flutterRoot: getFlutterRoot()),
    templateRenderer: const MustacheTemplateRenderer(),
    toolContext: FakeToolContext(
      artifacts: FakeArtifacts(_engineArtifactPath),
      cache: cache ?? FakeCache(fs, _flutterRoot),
      config: Config.test(),
      flutterVersion: FakeFlutterVersion(engineRevision: _engineVersion),
      fs: fs,
      logger: logger,
      platform: FakePlatform(),
      processManager: processManager,
    ),
    xcode: FakeXcode(),
  );
}

class FakeAnalytics extends Fake implements Analytics {
  final sentEvents = <Event>[];

  @override
  void send(Event event) => sentEvents.add(event);
}

class FakeXcode extends Fake implements Xcode {
  @override
  bool get isInstalled => true;

  @override
  Version get currentVersion => Version(15, 0, 0);

  @override
  Future<String> sdkLocation(XcodeSdk sdk) async {
    return sdk == XcodeSdk.MacOSX ? _macosSdkRoot : _iosSdkRoot;
  }

  @override
  List<String> xcrunCommand() => ['xcrun'];
}

class FakeArtifacts extends Fake implements Artifacts {
  FakeArtifacts(this.engineArtifactPath);

  final String engineArtifactPath;
  @override
  String getArtifactPath(
    Artifact artifact, {
    TargetPlatform? platform,
    BuildMode? mode,
    EnvironmentType? environmentType,
  }) {
    if (artifact == Artifact.iosFrameworkArchiveChecksum ||
        artifact == Artifact.macOSFrameworkArchiveChecksum) {
      final FlutterDarwinPlatform darwinPlatform = FlutterDarwinPlatform.fromTargetPlatform(
        platform!,
      )!;
      return '$_flutterRoot/bin/cache/artifacts/engine/${darwinPlatform.artifactName(mode!)}/'
          '${artifact.getFileName(FakePlatform())}';
    }
    return engineArtifactPath;
  }

  @override
  LocalEngineInfo? get localEngineInfo => null;

  @override
  bool get usesLocalArtifacts => false;
}

class BuildExpectations {
  BuildExpectations({
    this.expectedTargetName,
    this.expectedProjectDirPath,
    this.expectedPackageConfigPath,
    this.expectedOutputDirPath,
    this.expectedBuildDirPath,
    this.expectedCacheDirPath,
    this.expectedFlutterRootDirPath,
    this.expectedEngineVersion,
    this.expectedDefines,
    this.expectedGenerateDartPluginRegistry,
  });
  String? expectedTargetName;
  String? expectedProjectDirPath;
  String? expectedPackageConfigPath;
  String? expectedOutputDirPath;
  String? expectedBuildDirPath;
  String? expectedCacheDirPath;
  String? expectedFlutterRootDirPath;
  String? expectedEngineVersion;
  Map<String, String>? expectedDefines;
  bool? expectedGenerateDartPluginRegistry;

  void expectationsMatch(Target target, Environment environment) {
    expect(target.name, expectedTargetName);
    expect(environment.projectDir.path, expectedProjectDirPath);
    expect(environment.packageConfigPath, expectedPackageConfigPath);
    expect(environment.outputDir.path, expectedOutputDirPath);
    expect(environment.buildDir.path, startsWith(expectedBuildDirPath ?? ''));
    expect(environment.cacheDir.path, expectedCacheDirPath);
    expect(environment.flutterRootDir.path, expectedFlutterRootDirPath);
    expect(environment.defines, expectedDefines);
    expect(environment.engineVersion, expectedEngineVersion);
    expect(environment.generateDartPluginRegistry, expectedGenerateDartPluginRegistry);
  }
}

class FakeBuildSystem extends Fake implements BuildSystem {
  FakeBuildSystem({this.expectations = const []});

  List<BuildExpectations> expectations;

  @override
  Future<BuildResult> build(
    Target target,
    Environment environment, {
    BuildSystemConfig buildSystemConfig = const BuildSystemConfig(),
  }) async {
    if (expectations.isNotEmpty) {
      expectations.first.expectationsMatch(target, environment);
      expectations.removeAt(0);
    }

    return BuildResult(success: true);
  }
}

class FakeCache extends Fake implements Cache {
  FakeCache(this._fileSystem, this.flutterRoot, {this.onUpdateAll});

  final FileSystem _fileSystem;
  final void Function()? onUpdateAll;
  final updateAllCalls = <({Set<DevelopmentArtifact> artifacts, bool offline, bool force})>[];

  @override
  final String flutterRoot;

  @override
  String get storageBaseUrl => 'https://storage.googleapis.com';

  @override
  String get engineRevision => _engineVersion;

  @override
  set flutterRoot(String? value) {}

  @override
  Directory getRoot() {
    return _fileSystem.directory(_fileSystem.path.join(flutterRoot, 'bin', 'cache'));
  }

  @override
  Directory getArtifactDirectory(String name) {
    return getRoot().childDirectory('artifacts').childDirectory(name);
  }

  @override
  Future<void> lock() async {}

  @override
  Future<void> updateAll(
    Set<DevelopmentArtifact> requiredArtifacts, {
    bool offline = false,
    bool force = false,
  }) async {
    updateAllCalls.add((artifacts: requiredArtifacts, offline: offline, force: force));
    onUpdateAll?.call();
  }

  @override
  void releaseLock() {}
}

class FakeFlutterProject extends Fake implements FlutterProject {
  FakeFlutterProject({required this.directory, this.isModule = false, bool? isEphemeralModule})
    : _isEphemeralModule = isEphemeralModule ?? isModule;

  @override
  final Directory directory;

  @override
  final bool isModule;

  final bool _isEphemeralModule;

  @override
  Directory get dartTool => directory.childDirectory('.dart_tool');

  @override
  late final ios = FakeIosProject(directory: directory, isEphemeralModule: _isEphemeralModule);

  @override
  late final macos = FakeMacosProject(directory: directory);
}

class FakeIosProject extends Fake implements IosProject {
  FakeIosProject({required this.directory, this.isEphemeralModule = false});

  final Directory directory;

  @override
  final bool isEphemeralModule;

  @override
  Directory get hostAppRoot {
    return directory.childDirectory('ios');
  }

  @override
  File get podfile => hostAppRoot.childFile('Podfile');

  @override
  File get podfileLock => hostAppRoot.childFile('Podfile.lock');

  @override
  File get podManifestLock => hostAppRoot.childDirectory('Pods').childFile('Manifest.lock');

  @override
  Directory get xcodeProject => hostAppRoot.childDirectory('Runner.xcodeproj');

  @override
  File get xcodeProjectInfoFile => xcodeProject.childFile('project.pbxproj');

  @override
  File get flutterPluginSwiftPackageManifest => hostAppRoot.childFile(
    'Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift',
  );

  @override
  File get lldbInitFile => hostAppRoot.childFile('Flutter/ephemeral/flutter_lldbinit');

  @override
  File get lldbHelperPythonFile =>
      hostAppRoot.childFile('Flutter/ephemeral/flutter_lldb_helper.py');

  @override
  Directory get pluginRegistrantHost {
    return isEphemeralModule
        ? hostAppRoot.childDirectory('Flutter').childDirectory('FlutterPluginRegistrant')
        : hostAppRoot.childDirectory('Runner');
  }

  @override
  File get pluginRegistrantHeader {
    final Directory registryDirectory = isEphemeralModule
        ? pluginRegistrantHost.childDirectory('Classes')
        : pluginRegistrantHost;
    return registryDirectory.childFile('GeneratedPluginRegistrant.h');
  }

  @override
  File get pluginRegistrantImplementation {
    final Directory registryDirectory = isEphemeralModule
        ? pluginRegistrantHost.childDirectory('Classes')
        : pluginRegistrantHost;
    return registryDirectory.childFile('GeneratedPluginRegistrant.m');
  }
}

class FakeMacosProject extends Fake implements MacOSProject {
  FakeMacosProject({required this.directory});

  final Directory directory;

  @override
  Directory get hostAppRoot {
    return directory.childDirectory('macos');
  }

  @override
  File get podfile => hostAppRoot.childFile('Podfile');

  @override
  File get podfileLock => hostAppRoot.childFile('Podfile.lock');

  @override
  File get podManifestLock => hostAppRoot.childDirectory('Pods').childFile('Manifest.lock');

  @override
  Directory get xcodeProject => hostAppRoot.childDirectory('Runner.xcodeproj');

  @override
  File get xcodeProjectInfoFile => xcodeProject.childFile('project.pbxproj');

  @override
  File get flutterPluginSwiftPackageManifest => hostAppRoot.childFile(
    'Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift',
  );
}

class FakePlugin extends Fake implements Plugin {
  FakePlugin({required this.name, required this.darwinPlatform, this.supportsSwiftPM = true});

  @override
  final String name;

  final FlutterDarwinPlatform darwinPlatform;
  final bool supportsSwiftPM;

  @override
  String get path => '/path/to/$name';

  @override
  late final Map<String, PluginPlatform> platforms = {
    darwinPlatform.name: darwinPlatform == FlutterDarwinPlatform.macos
        ? MacOSPlugin(name: name, pluginClass: '${name}Plugin')
        : IOSPlugin(name: name, classPrefix: '', pluginClass: '${name}Plugin'),
  };

  @override
  String? pluginSwiftPackagePath(FileSystem fileSystem, String platform, {String? overridePath}) {
    return fileSystem.path.join(overridePath ?? path, platform, name);
  }

  @override
  bool supportSwiftPackageManagerForPlatform(FileSystem fileSystem, String platform) {
    return supportsSwiftPM;
  }
}

class CocoaPodPluginDependenciesSkipPodProcessing extends CocoaPodPluginDependencies {
  CocoaPodPluginDependenciesSkipPodProcessing({
    required super.targetPlatform,
    required super.utils,
  });

  @override
  Future<void> processPods(XcodeBasedProject xcodeProject, BuildInfo buildInfo) async {}
}

class FakeDarwinAddToAppCodesigning extends Fake implements DarwinAddToAppCodesigning {}

class _RecordingFakeCocoaPods extends Fake implements CocoaPods {
  bool processPodsCalled = false;

  @override
  Future<bool> processPods({
    required XcodeBasedProject xcodeProject,
    required BuildMode buildMode,
    bool dependenciesChanged = true,
  }) async {
    processPodsCalled = true;
    return true;
  }
}
