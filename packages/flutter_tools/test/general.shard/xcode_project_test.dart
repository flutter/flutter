// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/flutter_manifest.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/plugins.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:test/fake.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';

void main() {
  group('IosProject', () {
    test('hostAppRoot', () {
      final fs = MemoryFileSystem.test();
      expect(
        IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs)).hostAppRoot.path,
        'app_name/ios',
      );
      expect(
        IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs, isModule: true)).hostAppRoot.path,
        'app_name/.ios',
      );
      expect(
        IosProject.fromFlutter(
          FakeFlutterProject(fileSystem: fs, isModule: true, iosEphemeralModule: false),
        ).hostAppRoot.path,
        'app_name/ios',
      );
    });

    test('pluginRegistrant paths', () {
      final fs = MemoryFileSystem.test();
      final appProject = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(appProject.pluginRegistrantHost.path, 'app_name/ios/Runner');
      expect(
        appProject.pluginRegistrantHeader.path,
        'app_name/ios/Runner/GeneratedPluginRegistrant.h',
      );
      expect(
        appProject.pluginRegistrantImplementation.path,
        'app_name/ios/Runner/GeneratedPluginRegistrant.m',
      );

      final ephemeralModule = IosProject.fromFlutter(
        FakeFlutterProject(fileSystem: fs, isModule: true),
      );
      expect(
        ephemeralModule.pluginRegistrantHost.path,
        'app_name/.ios/Flutter/FlutterPluginRegistrant',
      );
      expect(
        ephemeralModule.pluginRegistrantHeader.path,
        'app_name/.ios/Flutter/FlutterPluginRegistrant/Classes/GeneratedPluginRegistrant.h',
      );
      expect(
        ephemeralModule.pluginRegistrantImplementation.path,
        'app_name/.ios/Flutter/FlutterPluginRegistrant/Classes/GeneratedPluginRegistrant.m',
      );

      final nonEphemeralModule = IosProject.fromFlutter(
        FakeFlutterProject(fileSystem: fs, isModule: true, iosEphemeralModule: false),
      );
      expect(nonEphemeralModule.pluginRegistrantHost.path, 'app_name/ios/Runner');
      expect(
        nonEphemeralModule.pluginRegistrantHeader.path,
        'app_name/ios/Runner/GeneratedPluginRegistrant.h',
      );
      expect(
        nonEphemeralModule.pluginRegistrantImplementation.path,
        'app_name/ios/Runner/GeneratedPluginRegistrant.m',
      );
    });

    // Regression test for https://github.com/flutter/flutter/issues/192715.
    test('host app files are in the renamed source directory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      project.hostAppRoot.childDirectory('Hello.xcodeproj').createSync(recursive: true);
      project.hostAppRoot.childDirectory('Hello').createSync();
      // Earlier versions of the tool may have generated this directory.
      project.hostAppRoot.childDirectory('Runner').createSync();

      expect(project.defaultHostInfoPlist.path, 'app_name/ios/Hello/Info.plist');
      expect(project.appDelegateSwift.path, 'app_name/ios/Hello/AppDelegate.swift');
      expect(project.appDelegateObjcImplementation.path, 'app_name/ios/Hello/AppDelegate.m');
      expect(project.appDelegateObjcHeader.path, 'app_name/ios/Hello/AppDelegate.h');
      expect(project.infoPlist.path, 'app_name/ios/Hello/Info.plist');
      expect(project.pluginRegistrantHeader.path, 'app_name/ios/Hello/GeneratedPluginRegistrant.h');
      expect(
        project.pluginRegistrantImplementation.path,
        'app_name/ios/Hello/GeneratedPluginRegistrant.m',
      );
    });

    test('host app files are in Runner when only the Xcode project is renamed', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      project.hostAppRoot.childDirectory('Hello.xcodeproj').createSync(recursive: true);
      project.hostAppRoot.childDirectory('Runner').createSync();

      expect(project.defaultHostInfoPlist.path, 'app_name/ios/Runner/Info.plist');
      expect(project.appDelegateSwift.path, 'app_name/ios/Runner/AppDelegate.swift');
      expect(project.appDelegateObjcImplementation.path, 'app_name/ios/Runner/AppDelegate.m');
      expect(project.appDelegateObjcHeader.path, 'app_name/ios/Runner/AppDelegate.h');
      expect(project.infoPlist.path, 'app_name/ios/Runner/Info.plist');
      expect(
        project.pluginRegistrantHeader.path,
        'app_name/ios/Runner/GeneratedPluginRegistrant.h',
      );
      expect(
        project.pluginRegistrantImplementation.path,
        'app_name/ios/Runner/GeneratedPluginRegistrant.m',
      );
    });

    test('managedDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(project.managedDirectory.path, 'app_name/ios/Flutter');
    });

    test('module managedDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs, isModule: true));
      expect(project.managedDirectory.path, 'app_name/.ios/Flutter');
    });

    test('non-ephemeral module managedDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(
        FakeFlutterProject(fileSystem: fs, isModule: true, iosEphemeralModule: false),
      );
      expect(project.managedDirectory.path, 'app_name/ios/Flutter');
    });

    test('ephemeralDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(project.ephemeralDirectory.path, 'app_name/ios/Flutter/ephemeral');
    });

    test('module ephemeralDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs, isModule: true));
      expect(project.ephemeralDirectory.path, 'app_name/.ios/Flutter/ephemeral');
    });

    test('non-ephemeral module ephemeralDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(
        FakeFlutterProject(fileSystem: fs, isModule: true, iosEphemeralModule: false),
      );
      expect(project.ephemeralDirectory.path, 'app_name/ios/Flutter/ephemeral');
    });

    test('flutterSwiftPackagesDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(project.flutterSwiftPackagesDirectory.path, 'app_name/ios/Flutter/ephemeral/Packages');
    });

    test('relativeSwiftPackagesDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(
        project.relativeSwiftPackagesDirectory.path,
        'app_name/ios/Flutter/ephemeral/Packages/.packages',
      );
    });

    test('flutterFrameworkSwiftPackageDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(
        project.flutterFrameworkSwiftPackageDirectory.path,
        'app_name/ios/Flutter/ephemeral/Packages/.packages/FlutterFramework',
      );
    });

    test('flutterPluginSwiftPackageDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(
        project.flutterPluginSwiftPackageDirectory.path,
        'app_name/ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage',
      );
    });

    test('module flutterPluginSwiftPackageDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs, isModule: true));
      expect(
        project.flutterPluginSwiftPackageDirectory.path,
        'app_name/.ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage',
      );
    });

    test('non-ephemeral module flutterPluginSwiftPackageDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(
        FakeFlutterProject(fileSystem: fs, isModule: true, iosEphemeralModule: false),
      );
      expect(
        project.flutterPluginSwiftPackageDirectory.path,
        'app_name/ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage',
      );
    });

    test('xcodeConfigFor', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(project.xcodeConfigFor('Debug').path, 'app_name/ios/Flutter/Debug.xcconfig');
    });

    test('lldbInitFile', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(project.lldbInitFile.path, 'app_name/ios/Flutter/ephemeral/flutter_lldbinit');
    });

    test('lldbHelperPythonFile', () {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(
        project.lldbHelperPythonFile.path,
        'app_name/ios/Flutter/ephemeral/flutter_lldb_helper.py',
      );
    });

    group('projectInfo', () {
      test('is null if XcodeProjectInterpreter is null', () async {
        final fs = MemoryFileSystem.test();
        final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
        project.xcodeProject.createSync(recursive: true);
        expect(await project.projectInfo(), isNull);
      });

      test('is null if XcodeProjectInterpreter is not installed', () async {
        final fs = MemoryFileSystem.test();
        final project = IosProject.fromFlutter(
          FakeFlutterProject(fileSystem: fs),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(isInstalled: false),
        );
        project.xcodeProject.createSync(recursive: true);
        expect(await project.projectInfo(), isNull);
      });

      test('is null if xcodeproj does not exist', () async {
        final fs = MemoryFileSystem.test();
        final project = IosProject.fromFlutter(
          FakeFlutterProject(fileSystem: fs),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
        );
        expect(await project.projectInfo(), isNull);
      });

      test('returns XcodeProjectInfo', () async {
        final fs = MemoryFileSystem.test();
        final project = IosProject.fromFlutter(
          FakeFlutterProject(fileSystem: fs),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
        );
        project.xcodeProject.createSync(recursive: true);
        expect(await project.projectInfo(), isNotNull);
      });
    });

    test('schemeForBuildInfo succeeds', () async {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(
        FakeFlutterProject(fileSystem: fs),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      );
      project.xcodeProject.createSync(recursive: true);
      const BuildInfo buildInfo = BuildInfo.debug;
      expect(await project.schemeForBuildInfo(buildInfo), 'Runner');
    });

    test('schemeForBuildInfo returns null if unable to find project', () async {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(
        FakeFlutterProject(fileSystem: fs),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      );
      const BuildInfo buildInfo = BuildInfo.debug;
      expect(await project.schemeForBuildInfo(buildInfo), isNull);
    });

    test('schemeForBuildInfo succeeds with flavor', () async {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(
        FakeFlutterProject(fileSystem: fs),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(schemes: ['Runner', 'my_flavor']),
      );
      project.xcodeProject.createSync(recursive: true);
      const buildInfo = BuildInfo(
        BuildMode.debug,
        'my_flavor',
        treeShakeIcons: true,
        packageConfigPath: '',
      );
      expect(await project.schemeForBuildInfo(buildInfo), 'my_flavor');
    });

    test('schemeForBuildInfo throws error if flavor is not found', () async {
      final fs = MemoryFileSystem.test();
      final project = IosProject.fromFlutter(
        FakeFlutterProject(fileSystem: fs),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(schemes: ['Runner', 'my_flavor']),
      );
      project.xcodeProject.createSync(recursive: true);
      const buildInfo = BuildInfo(
        BuildMode.debug,
        'invalid_flavor',
        treeShakeIcons: true,
        packageConfigPath: '',
      );
      await expectLater(project.schemeForBuildInfo(buildInfo), throwsToolExit());
    });

    group('usesSwiftPackageManager', () {
      test('is true when iOS project exists', () async {
        final fs = MemoryFileSystem.test();
        final Directory projectDirectory = fs.directory('path');
        projectDirectory.childDirectory('ios').createSync(recursive: true);
        final FlutterManifest manifest = FakeFlutterManifest();
        final project = FlutterProject(
          projectDirectory,
          manifest,
          manifest,
          featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
          xcode: FakeXcode(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(version: Version(15, 0, 0)),
        );
        expect(project.ios.usesSwiftPackageManager, isTrue);
      });

      test("is false when iOS project doesn't exist", () async {
        final fs = MemoryFileSystem.test();
        final Directory projectDirectory = fs.directory('path');
        final FlutterManifest manifest = FakeFlutterManifest();
        final project = FlutterProject(
          projectDirectory,
          manifest,
          manifest,
          featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
          xcode: FakeXcode(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(version: Version(15, 0, 0)),
        );
        expect(project.ios.usesSwiftPackageManager, isFalse);
      });

      test('is false when Swift Package Manager feature is not enabled', () async {
        final fs = MemoryFileSystem.test();
        final Directory projectDirectory = fs.directory('path');
        projectDirectory.childDirectory('ios').createSync(recursive: true);
        final FlutterManifest manifest = FakeFlutterManifest();
        final project = FlutterProject(
          projectDirectory,
          manifest,
          manifest,
          featureFlags: TestFeatureFlags(),
          xcode: FakeXcode(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(version: Version(15, 0, 0)),
        );
        expect(project.ios.usesSwiftPackageManager, isFalse);
      });

      test('is false when project is an ephemeral module', () async {
        final fs = MemoryFileSystem.test();
        final Directory projectDirectory = fs.directory('path');
        projectDirectory.childDirectory('ios').createSync(recursive: true);
        final FlutterManifest manifest = FakeFlutterManifest(isModule: true);
        final project = FlutterProject(
          projectDirectory,
          manifest,
          manifest,
          featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
          xcode: FakeXcode(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(version: Version(15, 0, 0)),
        );
        expect(project.ios.usesSwiftPackageManager, isFalse);
      });

      test('is true when project is a non-ephemeral module', () async {
        final fs = MemoryFileSystem.test();
        final Directory projectDirectory = fs.directory('path');
        projectDirectory.childDirectory('ios').createSync(recursive: true);
        final FlutterManifest manifest = FakeFlutterManifest(
          isModule: true,
          iosEphemeralModule: false,
        );
        final project = FlutterProject(
          projectDirectory,
          manifest,
          manifest,
          featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
          xcode: FakeXcode(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(version: Version(15, 0, 0)),
        );
        expect(project.ios.usesSwiftPackageManager, isTrue);
      });
    });

    group('parseFlavorFromConfiguration', () {
      test('from FLAVOR when CONFIGURATION is null', () async {
        final fs = MemoryFileSystem.test();
        final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
        final env = Environment.test(
          fs.currentDirectory,
          fileSystem: fs,
          logger: BufferLogger.test(),
          artifacts: Artifacts.test(),
          featureFlags: TestFeatureFlags(),
          processManager: FakeProcessManager.any(),
          defines: <String, String>{kFlavor: 'strawberry'},
        );
        expect(await project.parseFlavorFromConfiguration(env), 'strawberry');
      });

      test('from FLAVOR when CONFIGURATION is does not contain delimiter', () async {
        final fs = MemoryFileSystem.test();
        final project = IosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
        final env = Environment.test(
          fs.currentDirectory,
          fileSystem: fs,
          logger: BufferLogger.test(),
          artifacts: Artifacts.test(),
          featureFlags: TestFeatureFlags(),
          processManager: FakeProcessManager.any(),
          defines: <String, String>{kFlavor: 'strawberry', kXcodeConfiguration: 'Debug'},
        );
        expect(await project.parseFlavorFromConfiguration(env), 'strawberry');
      });

      test('from CONFIGURATION when has flavor following a hyphen that matches a scheme', () async {
        final fs = MemoryFileSystem.test();
        final project = IosProject.fromFlutter(
          FakeFlutterProject(fileSystem: fs),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(
            schemes: <String>['Runner', 'vanilla'],
          ),
        );
        final env = Environment.test(
          fs.currentDirectory,
          fileSystem: fs,
          logger: BufferLogger.test(),
          artifacts: Artifacts.test(),
          featureFlags: TestFeatureFlags(),
          processManager: FakeProcessManager.any(),
          defines: <String, String>{kFlavor: 'strawberry', kXcodeConfiguration: 'Debug-vanilla'},
        );
        project.xcodeProject.createSync(recursive: true);
        expect(await project.parseFlavorFromConfiguration(env), 'vanilla');
      });

      test('from CONFIGURATION when has flavor following a space that matches a scheme', () async {
        final fs = MemoryFileSystem.test();
        final project = IosProject.fromFlutter(
          FakeFlutterProject(fileSystem: fs),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(
            schemes: <String>['Runner', 'vanilla'],
          ),
        );
        final env = Environment.test(
          fs.currentDirectory,
          fileSystem: fs,
          logger: BufferLogger.test(),
          artifacts: Artifacts.test(),
          featureFlags: TestFeatureFlags(),
          processManager: FakeProcessManager.any(),
          defines: <String, String>{kFlavor: 'strawberry', kXcodeConfiguration: 'Debug vanilla'},
        );
        project.xcodeProject.createSync(recursive: true);
        expect(await project.parseFlavorFromConfiguration(env), 'vanilla');
      });

      test('from FLAVOR when CONFIGURATION does not match a scheme', () async {
        final fs = MemoryFileSystem.test();
        final project = IosProject.fromFlutter(
          FakeFlutterProject(fileSystem: fs),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(
            schemes: <String>['Runner', 'vanilla'],
          ),
        );
        final env = Environment.test(
          fs.currentDirectory,
          fileSystem: fs,
          logger: BufferLogger.test(),
          artifacts: Artifacts.test(),
          featureFlags: TestFeatureFlags(),
          processManager: FakeProcessManager.any(),
          defines: <String, String>{kFlavor: 'strawberry', kXcodeConfiguration: 'Debug-random'},
        );
        project.xcodeProject.createSync(recursive: true);
        expect(await project.parseFlavorFromConfiguration(env), 'strawberry');
      });
    });

    group('ensureReadyForPlatformSpecificTooling', () {
      group('lldb files are generated', () {
        test('when they are missing', () async {
          final fs = MemoryFileSystem.test();
          final Directory projectDirectory = fs.directory('path');
          projectDirectory.childDirectory('ios').createSync(recursive: true);
          final FlutterManifest manifest = FakeFlutterManifest();
          final flutterProject = FlutterProject(projectDirectory, manifest, manifest);
          final project = IosProject.fromFlutter(flutterProject);
          expect(project.lldbInitFile, isNot(exists));
          expect(project.lldbHelperPythonFile, isNot(exists));

          await project.ensureReadyForPlatformSpecificTooling(
            plistParser: FakePlistParser(),
            templateLocator: const TemplateLocator(flutterRoot: ''),
            templateRenderer: const MustacheTemplateRenderer(),
            toolContext: FakeToolContext(
              cache: FakeCache(olderThanToolsStamp: true)
                ..filesOlderThanToolsStamp['Generated.xcconfig'] = false,
              config: Config.test(),
              fs: fs,
              platform: FakePlatform(),
              processManager: FakeProcessManager.empty(),
              terminal: FakeTerminal(),
            ),
          );

          expect(project.lldbInitFile, exists);
          expect(project.lldbHelperPythonFile, exists);
        });

        test('when they are older than tool', () async {
          final fs = MemoryFileSystem.test();
          final Directory projectDirectory = fs.directory('path');
          projectDirectory.childDirectory('ios').createSync(recursive: true);
          final FlutterManifest manifest = FakeFlutterManifest();
          final flutterProject = FlutterProject(projectDirectory, manifest, manifest);
          final project = IosProject.fromFlutter(flutterProject);
          project.lldbInitFile.createSync(recursive: true);
          project.lldbInitFile.writeAsStringSync('old');
          project.lldbHelperPythonFile.createSync(recursive: true);
          project.lldbHelperPythonFile.writeAsStringSync('old');

          await project.ensureReadyForPlatformSpecificTooling(
            plistParser: FakePlistParser(),
            templateLocator: const TemplateLocator(flutterRoot: ''),
            templateRenderer: const MustacheTemplateRenderer(),
            toolContext: FakeToolContext(
              cache: FakeCache(olderThanToolsStamp: true)
                ..filesOlderThanToolsStamp['Generated.xcconfig'] = false,
              config: Config.test(),
              fs: fs,
              platform: FakePlatform(),
              processManager: FakeProcessManager.empty(),
              terminal: FakeTerminal(),
            ),
          );

          expect(project.lldbInitFile.readAsStringSync(), contains('Generated file, do not edit.'));
          expect(
            project.lldbHelperPythonFile.readAsStringSync(),
            contains('Generated file, do not edit.'),
          );
        });
      });
    });
  });

  group('MacOSProject', () {
    // Regression test for https://github.com/flutter/flutter/issues/192715.
    test('host app files are in the renamed source directory', () {
      final fs = MemoryFileSystem.test();
      final project = MacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      project.hostAppRoot.childDirectory('Hello.xcodeproj').createSync(recursive: true);
      project.hostAppRoot.childDirectory('Hello').createSync();
      // Earlier versions of the tool may have generated this directory.
      project.hostAppRoot.childDirectory('Runner').createSync();

      expect(project.defaultHostInfoPlist.path, 'app_name/macos/Hello/Info.plist');
      expect(project.appDelegateSwift.path, 'app_name/macos/Hello/AppDelegate.swift');
    });

    test('host app files are in Runner when only the Xcode project is renamed', () {
      final fs = MemoryFileSystem.test();
      final project = MacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      project.hostAppRoot.childDirectory('Hello.xcodeproj').createSync(recursive: true);
      project.hostAppRoot.childDirectory('Runner').createSync();

      expect(project.defaultHostInfoPlist.path, 'app_name/macos/Runner/Info.plist');
      expect(project.appDelegateSwift.path, 'app_name/macos/Runner/AppDelegate.swift');
    });

    test('managedDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = MacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(project.managedDirectory.path, 'app_name/macos/Flutter');
    });

    test('module managedDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = MacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(project.managedDirectory.path, 'app_name/macos/Flutter');
    });

    test('ephemeralDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = MacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(project.ephemeralDirectory.path, 'app_name/macos/Flutter/ephemeral');
    });

    test('flutterSwiftPackagesDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = MacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(
        project.flutterSwiftPackagesDirectory.path,
        'app_name/macos/Flutter/ephemeral/Packages',
      );
    });

    test('relativeSwiftPackagesDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = MacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(
        project.relativeSwiftPackagesDirectory.path,
        'app_name/macos/Flutter/ephemeral/Packages/.packages',
      );
    });

    test('flutterPluginSwiftPackageDirectory', () {
      final fs = MemoryFileSystem.test();
      final project = MacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(
        project.flutterPluginSwiftPackageDirectory.path,
        'app_name/macos/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage',
      );
    });

    test('xcodeConfigFor', () {
      final fs = MemoryFileSystem.test();
      final project = MacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
      expect(project.xcodeConfigFor('Debug').path, 'app_name/macos/Flutter/Flutter-Debug.xcconfig');
    });

    group('usesSwiftPackageManager', () {
      test('is true when macOS project exists', () async {
        final fs = MemoryFileSystem.test();
        final Directory projectDirectory = fs.directory('path');
        projectDirectory.childDirectory('macos').createSync(recursive: true);
        final FlutterManifest manifest = FakeFlutterManifest();
        final project = FlutterProject(
          projectDirectory,
          manifest,
          manifest,
          featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
          xcode: FakeXcode(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(version: Version(15, 0, 0)),
        );
        expect(project.macos.usesSwiftPackageManager, isTrue);
      });

      test("is false when macOS project doesn't exist", () async {
        final fs = MemoryFileSystem.test();
        final Directory projectDirectory = fs.directory('path');
        final FlutterManifest manifest = FakeFlutterManifest();
        final project = FlutterProject(
          projectDirectory,
          manifest,
          manifest,
          featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
          xcode: FakeXcode(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(version: Version(15, 0, 0)),
        );
        expect(project.ios.usesSwiftPackageManager, isFalse);
        expect(project.macos.usesSwiftPackageManager, isFalse);
      });

      test('is false when Swift Package Manager feature is not enabled', () async {
        final fs = MemoryFileSystem.test();
        final Directory projectDirectory = fs.directory('path');
        projectDirectory.childDirectory('macos').createSync(recursive: true);
        final FlutterManifest manifest = FakeFlutterManifest();
        final project = FlutterProject(
          projectDirectory,
          manifest,
          manifest,
          featureFlags: TestFeatureFlags(),
          xcode: FakeXcode(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(version: Version(15, 0, 0)),
        );
        expect(project.macos.usesSwiftPackageManager, isFalse);
      });
    });

    group('prefetchSwiftPackages', () {
      test('returns early if usesSwiftPackageManager is false', () async {
        final fs = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        final fakeProcessManager = FakeProcessManager.empty();
        final processUtils = ProcessUtils(logger: testLogger, processManager: fakeProcessManager);

        final iosProject = FakeIosProjectWithCustomFlags.fromFlutter(
          FakeFlutterProject(fileSystem: fs),
          usesSwiftPackageManager: false,
        );
        await iosProject.prefetchSwiftPackages(
          xcodebuildProjectCommandArguments: <String>[],
          processUtils: processUtils,
          logger: testLogger,
        );
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });

      test('returns early if flutterPluginSwiftPackageInProjectSettings is false', () async {
        final fs = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        final fakeProcessManager = FakeProcessManager.empty();
        final processUtils = ProcessUtils(logger: testLogger, processManager: fakeProcessManager);

        final iosProject = FakeIosProjectWithCustomFlags.fromFlutter(
          FakeFlutterProject(fileSystem: fs),
          flutterPluginSwiftPackageInProjectSettings: false,
        );
        await iosProject.prefetchSwiftPackages(
          xcodebuildProjectCommandArguments: <String>[],
          processUtils: processUtils,
          logger: testLogger,
        );
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });

      test('starts the process and resolves packages successfully', () async {
        final fs = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        const projectPath = 'path/to/project';
        final Directory buildDirectory = fs.directory('$projectPath/build/ios');
        final fakeProcessManager = FakeProcessManager.empty();
        fakeProcessManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-clonedSourcePackagesDirPath',
              '/${buildDirectory.path}/SourcePackages',
              '-resolvePackageDependencies',
            ],
            stdout: '''
Resolve Package Graph

Fetching from https://github.com/apple/swift-algorithms.git (cached)

Fetching from https://github.com/apple/swift-numerics.git (cached)

Creating working copy of package ‘swift-numerics’

Creating working copy of package ‘swift-algorithms’

Checking out 1.2.2 of package ‘swift-algorithms’

Checking out 1.1.1 of package ‘swift-numerics’


Resolved source packages:
  swift-numerics: https://github.com/apple/swift-numerics.git @ 1.1.1
  swift-algorithms: https://github.com/apple/swift-algorithms.git @ 1.2.2
''',
          ),
        ]);
        final processUtils = ProcessUtils(logger: testLogger, processManager: fakeProcessManager);

        final iosProject = FakeIosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
        await iosProject.prefetchSwiftPackages(
          xcodebuildProjectCommandArguments: <String>[
            'xcrun',
            'xcodebuild',
            '-clonedSourcePackagesDirPath',
            '/${buildDirectory.path}/SourcePackages',
          ],
          processUtils: processUtils,
          logger: testLogger,
        );
        expect(fakeProcessManager, hasNoRemainingExpectations);
        expect(
          testLogger.statusText,
          contains('''
Xcode is fetching Swift Package Manager dependencies. This may take several minutes...
  Fetching from https://github.com/apple/swift-algorithms.git (cached)...
  Fetching from https://github.com/apple/swift-numerics.git (cached)...'''),
        );
      });

      test('skips running if already completed or in progress', () async {
        final fs = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        const projectPath = 'path/to/project';
        final Directory buildDirectory = fs.directory('$projectPath/build/ios');
        final fakeProcessManager = FakeProcessManager.empty();
        fakeProcessManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-clonedSourcePackagesDirPath',
              '/${buildDirectory.path}/SourcePackages',
              '-resolvePackageDependencies',
            ],
          ),
        ]);
        final processUtils = ProcessUtils(logger: testLogger, processManager: fakeProcessManager);

        final iosProject = FakeIosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
        await iosProject.prefetchSwiftPackages(
          xcodebuildProjectCommandArguments: <String>[
            'xcrun',
            'xcodebuild',
            '-clonedSourcePackagesDirPath',
            '/${buildDirectory.path}/SourcePackages',
          ],
          processUtils: processUtils,
          logger: testLogger,
        );
        expect(fakeProcessManager, hasNoRemainingExpectations);

        // Second call should skip starting a new process
        await iosProject.prefetchSwiftPackages(
          xcodebuildProjectCommandArguments: <String>[
            'xcrun',
            'xcodebuild',
            '-clonedSourcePackagesDirPath',
            '/${buildDirectory.path}/SourcePackages',
          ],
          processUtils: processUtils,
          logger: testLogger,
        );
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });

      test('throws exception when resolving fails', () async {
        final fs = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        const projectPath = 'path/to/project';
        final Directory buildDirectory = fs.directory('$projectPath/build/ios');
        final fakeProcessManager = FakeProcessManager.empty();
        fakeProcessManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-clonedSourcePackagesDirPath',
              '/${buildDirectory.path}/SourcePackages',
              '-resolvePackageDependencies',
            ],
            exitCode: 1,
            stderr: 'error: some error',
          ),
        ]);
        final processUtils = ProcessUtils(logger: testLogger, processManager: fakeProcessManager);

        final iosProject = FakeIosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
        await expectLater(
          iosProject.prefetchSwiftPackages(
            xcodebuildProjectCommandArguments: <String>[
              'xcrun',
              'xcodebuild',
              '-clonedSourcePackagesDirPath',
              '/${buildDirectory.path}/SourcePackages',
            ],
            processUtils: processUtils,
            logger: testLogger,
          ),
          throwsToolExit(message: 'Xcode failed to resolve Swift Package Manager dependencies'),
        );
      });

      test('throws guided message when a plugin target is outside the package root', () async {
        final fs = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        const projectPath = 'path/to/project';
        final Directory buildDirectory = fs.directory('$projectPath/build/ios');
        const stderr =
            'xcodebuild: error: Could not resolve package dependencies:\n'
            "  target 'plugin_a' in package 'plugin_a' is outside the package root";
        final fakeProcessManager = FakeProcessManager.empty();
        fakeProcessManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-clonedSourcePackagesDirPath',
              '/${buildDirectory.path}/SourcePackages',
              '-resolvePackageDependencies',
            ],
            exitCode: 1,
            stderr: stderr,
          ),
        ]);
        final processUtils = ProcessUtils(logger: testLogger, processManager: fakeProcessManager);

        final iosProject = FakeIosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
        iosProject.plugins.add(FakePlugin('plugin_a'));
        await expectLater(
          iosProject.prefetchSwiftPackages(
            xcodebuildProjectCommandArguments: <String>[
              'xcrun',
              'xcodebuild',
              '-clonedSourcePackagesDirPath',
              '/${buildDirectory.path}/SourcePackages',
            ],
            processUtils: processUtils,
            logger: testLogger,
          ),
          throwsToolExit(
            message:
                'Flutter plugin "plugin_a" has an incorrectly configured Package.swift file:\n'
                '  target "plugin_a" uses a path outside of the package root.\n\n',
          ),
        );
        // The raw Xcode error is still surfaced for context.
        expect(testLogger.errorText, contains(stderr));
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });

      test('prefetchSwiftPackages can run for both platforms', () async {
        final fs = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        const projectPath = 'path/to/project';
        final Directory iosBuildDirectory = fs.directory('$projectPath/build/ios');
        final Directory macosBuildDirectory = fs.directory('$projectPath/build/macos');

        final fakeProcessManager = FakeProcessManager.empty();
        fakeProcessManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-clonedSourcePackagesDirPath',
              '/${iosBuildDirectory.path}/SourcePackages',
              '-resolvePackageDependencies',
            ],
          ),
          FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-clonedSourcePackagesDirPath',
              '/${macosBuildDirectory.path}/SourcePackages',
              '-resolvePackageDependencies',
            ],
          ),
        ]);
        final processUtils = ProcessUtils(logger: testLogger, processManager: fakeProcessManager);

        final iosProject = FakeIosProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
        await iosProject.prefetchSwiftPackages(
          xcodebuildProjectCommandArguments: [
            'xcrun',
            'xcodebuild',
            '-clonedSourcePackagesDirPath',
            '/${iosBuildDirectory.path}/SourcePackages',
          ],
          processUtils: processUtils,
          logger: testLogger,
        );

        final macosProject = FakeMacOSProject.fromFlutter(FakeFlutterProject(fileSystem: fs));
        await macosProject.prefetchSwiftPackages(
          xcodebuildProjectCommandArguments: [
            'xcrun',
            'xcodebuild',
            '-clonedSourcePackagesDirPath',
            '/${macosBuildDirectory.path}/SourcePackages',
          ],
          processUtils: processUtils,
          logger: testLogger,
        );
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });
    });
  });
}

class FakeFlutterProject extends Fake implements FlutterProject {
  FakeFlutterProject({required this.fileSystem, this.isModule = false, this.iosEphemeralModule});

  MemoryFileSystem fileSystem;

  @override
  late final Directory directory = fileSystem.directory('app_name');

  @override
  Directory get buildDirectory => directory.childDirectory('build');

  @override
  bool isModule = false;

  final bool? iosEphemeralModule;

  @override
  FlutterManifest get manifest =>
      FakeFlutterManifest(isModule: isModule, iosEphemeralModule: iosEphemeralModule);
}

class FakeXcodeProjectInterpreter extends Fake implements XcodeProjectInterpreter {
  FakeXcodeProjectInterpreter({
    this.isInstalled = true,
    this.version,
    this.schemes = const <String>['Runner'],
  });

  @override
  final bool isInstalled;

  @override
  final Version? version;

  List<String> schemes;

  @override
  Future<XcodeProjectInfo?> getInfo(
    XcodeBasedProject xcodeProject, {
    String? projectFilename,
    required Directory buildDirectory,
  }) async {
    return XcodeProjectInfo(<String>[], <String>[], schemes, BufferLogger.test());
  }
}

class FakeFlutterManifest extends Fake implements FlutterManifest {
  FakeFlutterManifest({this.isModule = false, this.iosEphemeralModule});

  @override
  Logger get logger => BufferLogger.test();

  @override
  bool isModule;

  @override
  bool? iosEphemeralModule;

  @override
  String? buildName;

  @override
  String? buildNumber;

  @override
  String? get iosBundleIdentifier => null;

  @override
  String get appName => '';

  @override
  List<String> get workspace => <String>[];

  @override
  PluginPlatformConfig? get ios => null;

  @override
  PluginPlatformConfig? get macos => null;
}

class FakeCache extends Fake implements Cache {
  FakeCache({this.olderThanToolsStamp = false});

  @override
  String get flutterRoot => '';

  bool olderThanToolsStamp;
  Map<String, bool> filesOlderThanToolsStamp = <String, bool>{};

  @override
  bool isOlderThanToolsStamp(FileSystemEntity entity) {
    if (filesOlderThanToolsStamp.containsKey(entity.basename)) {
      return filesOlderThanToolsStamp[entity.basename]!;
    }
    return olderThanToolsStamp;
  }
}

class FakeIosProject extends IosProject {
  FakeIosProject.fromFlutter(super.parent) : super.fromFlutter();

  final plugins = <Plugin>[];

  @override
  bool usesSwiftPackageManager = true;

  @override
  bool flutterPluginSwiftPackageInProjectSettings = true;

  @override
  Future<List<Plugin>> getPlugins() async => plugins;
}

class FakeMacOSProject extends MacOSProject {
  FakeMacOSProject.fromFlutter(super.parent) : super.fromFlutter();

  final plugins = <Plugin>[];

  @override
  bool usesSwiftPackageManager = true;

  @override
  bool flutterPluginSwiftPackageInProjectSettings = true;

  @override
  Future<List<Plugin>> getPlugins() async => plugins;
}

class FakePlugin extends Fake implements Plugin {
  FakePlugin(this.name);

  @override
  final String name;
}

class FakeIosProjectWithCustomFlags extends IosProject {
  FakeIosProjectWithCustomFlags.fromFlutter(
    super.parent, {
    this.usesSwiftPackageManager = true,
    this.flutterPluginSwiftPackageInProjectSettings = true,
  }) : super.fromFlutter();

  @override
  final bool usesSwiftPackageManager;

  @override
  final bool flutterPluginSwiftPackageInProjectSettings;
}
