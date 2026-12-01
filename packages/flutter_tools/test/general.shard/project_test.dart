// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'package:yaml_edit/yaml_edit.dart';
library;

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart' as gradle_utils;
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_manifest.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:meta/meta.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';
import '../src/package_config.dart';

void main() {
  // TODO(zanderso): remove once FlutterProject is fully refactored.
  // this is safe since no tests have expectations on the test logger.
  final logger = BufferLogger.test();

  group('Project', () {
    group('construction', () {
      test('invalid utf8 throws a tool exit', () {
        final FileSystem fileSystem = MemoryFileSystem.test();
        final projectFactory = FlutterProjectFactory(
          fileSystem: fileSystem,
          logger: BufferLogger.test(),
          config: FakeConfig(),
        );
        fileSystem.file('pubspec.yaml').writeAsBytesSync(<int>[0xFFFE]);

        /// Technically this should throw a FileSystemException but this is
        /// currently a bug in package:file.
        expect(() => projectFactory.fromDirectory(fileSystem.currentDirectory), throwsToolExit());
      });

      test('fails on invalid pubspec.yaml', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(invalidPubspec);

        expect(() => FlutterProject.fromDirectory(directory, logger: logger), throwsToolExit());
      });

      test('fails on pubspec.yaml parse failure', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(parseErrorPubspec);

        expect(() => FlutterProject.fromDirectory(directory, logger: logger), throwsToolExit());
      });

      test('fails on invalid example/pubspec.yaml', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childDirectory('example').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(invalidPubspec);

        expect(() => FlutterProject.fromDirectory(directory, logger: logger), throwsToolExit());
      });

      test('treats missing pubspec.yaml as empty', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject')..createSync(recursive: true);
        expect(FlutterProject.fromDirectory(directory, logger: logger).manifest.isEmpty, true);
      });

      test('reads valid pubspec.yaml', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(validPubspec);
        expect(FlutterProject.fromDirectory(directory, logger: logger).manifest.appName, 'hello');
      });

      test('reads dependencies from pubspec.yaml', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(validPubspecWithDependencies);
        expect(
          FlutterProject.fromDirectory(directory, logger: logger).manifest.dependencies,
          <String>{'plugin_a', 'plugin_b'},
        );
      });

      test('sets up location', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        expect(
          FlutterProject.fromDirectory(directory, logger: logger).directory.absolute.path,
          directory.absolute.path,
        );
        expect(
          FlutterProject.fromDirectoryTest(directory, logger).directory.absolute.path,
          directory.absolute.path,
        );
        expect(
          FlutterProject.current(fs, logger: logger).directory.absolute.path,
          fs.currentDirectory.absolute.path,
        );
      });

      test('buildDirectory uses configured build-dir', () {
        final config = Config.test();
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        config.setValue('build-dir', 'custom_build');
        final FlutterProject project = FlutterProject.fromDirectory(
          directory,
          config: config,
          logger: logger,
        );
        expect(project.buildDirectory.path, fs.path.join(directory.path, 'custom_build'));
        expect(
          project.ephemeralDirectories.map((Directory d) => d.path),
          contains(project.buildDirectory.path),
        );
      });
    });

    group('ensure ready for platform-specific tooling', () {
      _testInMemory('does nothing, if project is not created', (ToolContext toolContext, _) async {
        final FileSystem fs = toolContext.fs;
        final project = FlutterProject(
          fs.directory('not_created'),
          FlutterManifest.empty(logger: logger),
          FlutterManifest.empty(logger: logger),
        );
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectNotExists(project.directory);
      });
      _testInMemory('does nothing in plugin or package root project', (
        ToolContext toolContext,
        _,
      ) async {
        final FlutterProject project = await aPluginProject(toolContext: toolContext);
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectNotExists(
          project.ios.hostAppRoot.childDirectory('Runner').childFile('GeneratedPluginRegistrant.h'),
        );
        expectNotExists(
          androidPluginRegistrant(project.android.hostAppGradleRoot.childDirectory('app')),
        );
        expectNotExists(
          project.ios.hostAppRoot.childDirectory('Flutter').childFile('Generated.xcconfig'),
        );
        expectNotExists(project.android.hostAppGradleRoot.childFile('local.properties'));
      });
      _testInMemory('does nothing in a project with no platform directories', (
        ToolContext toolContext,
        _,
      ) async {
        // A project (e.g. a pure-Dart package or the flutter framework's own
        // packages) with no android/ios/linux/macos/windows/web directories
        // has nothing for refreshPluginsList or injectPlugins to do — every
        // consumer of `.flutter-plugins-dependencies` and the plugin symlinks
        // gates on the matching platform directory existing. The plugin
        // dependency below ensures the file would be written without the
        // early-return.
        await aPluginProject(legacy: false, toolContext: toolContext);
        final ToolContext(:FileSystem fs, :Logger logger) = toolContext;
        final Directory directory = fs.directory('some_project');
        writePackageConfigFiles(
          directory: directory,
          mainLibName: 'app_name',
          packages: <String, String>{'my_plugin': '/plugin_project'},
        );
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: app_name
flutter:

dependencies:
  my_plugin:
    sdk: flutter
''');
        final FlutterProject project = FlutterProject.fromDirectory(directory, logger: logger);

        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );

        expectNotExists(project.flutterPluginsDependenciesFile);
      });
      _testInMemory('works if there is an "example" folder', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        // The presence of an "example" folder used to be used as an indicator
        // that a project was a plugin, but shouldn't be as this creates false
        // positives.
        project.directory.childDirectory('example').createSync();
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(
          project.ios.hostAppRoot.childDirectory('Runner').childFile('GeneratedPluginRegistrant.h'),
        );
        expectExists(
          androidPluginRegistrant(project.android.hostAppGradleRoot.childDirectory('app')),
        );
        expectExists(
          project.ios.hostAppRoot.childDirectory('Flutter').childFile('Generated.xcconfig'),
        );
        expectExists(project.android.hostAppGradleRoot.childFile('local.properties'));
      });
      _testInMemory('injects plugins for iOS', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(
          project.ios.hostAppRoot.childDirectory('Runner').childFile('GeneratedPluginRegistrant.h'),
        );
      });
      _testInMemory('generates Xcode configuration for iOS', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(
          project.ios.hostAppRoot.childDirectory('Flutter').childFile('Generated.xcconfig'),
        );
      });
      _testInMemory('injects plugins for Android', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(
          androidPluginRegistrant(project.android.hostAppGradleRoot.childDirectory('app')),
        );
      });
      _testInMemory('updates local properties for Android', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(project.android.hostAppGradleRoot.childFile('local.properties'));
      });
      _testInMemory('checkForDeprecation fails on invalid android app manifest file', (
        ToolContext toolContext,
        _,
      ) async {
        // This is not a valid Xml document
        const invalidManifest = '<manifest></application>';
        final FlutterProject project = await someProject(
          androidManifestOverride: invalidManifest,
          toolContext: toolContext,
        );

        expect(
          () => project.checkForDeprecation(deprecationBehavior: DeprecationBehavior.ignore),
          throwsToolExit(
            message:
                'Please ensure that the android manifest is a valid XML document and try again.',
          ),
        );
      });
      _testInMemory(
        'Project not on v2 embedding does not warn if deprecation status is irrelevant',
        (ToolContext toolContext, BufferLogger logger) async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          // The default someProject with an empty <manifest> already indicates
          // v1 embedding, as opposed to having <meta-data
          // android:name="flutterEmbedding" android:value="2" />.

          // Default is "DeprecationBehavior.none"
          project.checkForDeprecation();
          expect(logger.statusText, isEmpty);
        },
      );
      _testInMemory('Android project no pubspec continues', (
        ToolContext toolContext,
        BufferLogger logger,
      ) async {
        final FlutterProject project = await someProject(
          includePubspec: false,
          toolContext: toolContext,
        );
        // The default someProject with an empty <manifest> already indicates
        // v1 embedding, as opposed to having <meta-data
        // android:name="flutterEmbedding" android:value="2" />.

        project.checkForDeprecation(deprecationBehavior: DeprecationBehavior.ignore);
        expect(
          logger.statusText,
          isNot(
            contains(
              'https://github.com/flutter/flutter/blob/main/docs/platforms/android/Upgrading-pre-1.12-Android-projects.md',
            ),
          ),
        );
      });
      _testInMemory('Android plugin project does not throw v1 embedding deprecation warning', (
        ToolContext toolContext,
        BufferLogger logger,
      ) async {
        final FlutterProject project = await aPluginProject(toolContext: toolContext);

        project.checkForDeprecation(deprecationBehavior: DeprecationBehavior.exit);
        expect(
          logger.statusText,
          isNot(
            contains(
              'https://github.com/flutter/flutter/blob/main/docs/platforms/android/Upgrading-pre-1.12-Android-projects.md',
            ),
          ),
        );
        expect(
          logger.statusText,
          isNot(
            contains('No `<meta-data android:name="flutterEmbedding" android:value="2"/>` in '),
          ),
        );
      });
      _testInMemory('Android plugin without example app does not show a warning', (
        ToolContext toolContext,
        BufferLogger logger,
      ) async {
        final FlutterProject project = await aPluginProject(toolContext: toolContext);
        project.example.directory.deleteSync();

        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expect(
          logger.statusText,
          isNot(
            contains(
              'https://github.com/flutter/flutter/blob/main/docs/platforms/android/Upgrading-pre-1.12-Android-projects.md',
            ),
          ),
        );
      });
      _testInMemory('updates local properties for Android', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(project.android.hostAppGradleRoot.childFile('local.properties'));
      });

      test('determines dev dependencies', () async {
        final toolContext = FakeToolContext(logger: logger);
        // Create a plugin.
        await aPluginProject(legacy: false, toolContext: toolContext);
        // Create a project that depends on that plugin.
        final FlutterProject project = await projectWithPluginDependency(toolContext: toolContext);
        // Don't bother with Android, we just want the manifest.
        project.directory.childDirectory('android').deleteSync(recursive: true);

        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expect(
          project.flutterPluginsDependenciesFile.readAsStringSync(),
          contains('"dev_dependency":true'),
        );
      });

      test('releaseMode: false retains dev plugins', () async {
        final toolContext = FakeToolContext(logger: logger);
        // Create a plugin.
        await aPluginProject(includeAndroidMain: true, legacy: false, toolContext: toolContext);
        // Create a project that depends on that plugin.
        final FlutterProject project = await projectWithPluginDependency(toolContext: toolContext);

        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expect(
          project.android.generatedPluginRegistrantFile.readAsStringSync(),
          contains('MyPlugin'),
        );
      });

      test('releaseMode: true omits dev plugins', () async {
        final toolContext = FakeToolContext(logger: logger);
        // Create a plugin.
        await aPluginProject(includeAndroidMain: true, legacy: false, toolContext: toolContext);
        // Create a project that depends on that plugin.
        final FlutterProject project = await projectWithPluginDependency(toolContext: toolContext);

        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: true,
          toolContext: toolContext,
        );
        expect(
          project.android.generatedPluginRegistrantFile.readAsStringSync(),
          isNot(contains('MyPlugin')),
        );
      });

      test('injects plugins for macOS', () async {
        final fs = MemoryFileSystem.test();
        final macOSFeatureFlags = TestFeatureFlags(isMacOSEnabled: true);
        final toolContext = FakeToolContext(
          fs: fs,
          logger: logger,
          projectFactory: FlutterProjectFactory(
            config: FakeConfig(),
            featureFlags: macOSFeatureFlags,
            fileSystem: fs,
            logger: logger,
          ),
        );
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.macos.managedDirectory.createSync(recursive: true);
        await regeneratePlatformSpecificTooling(
          project,
          featureFlagsOverride: macOSFeatureFlags,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(project.macos.pluginRegistrantImplementation);
      });
      test('generates Xcode configuration for macOS', () async {
        final fs = MemoryFileSystem.test();
        final macOSFeatureFlags = TestFeatureFlags(isMacOSEnabled: true);
        final toolContext = FakeToolContext(
          fs: fs,
          logger: logger,
          projectFactory: FlutterProjectFactory(
            config: FakeConfig(),
            featureFlags: macOSFeatureFlags,
            fileSystem: fs,
            logger: logger,
          ),
        );
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.macos.managedDirectory.createSync(recursive: true);
        await regeneratePlatformSpecificTooling(
          project,
          featureFlagsOverride: macOSFeatureFlags,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(project.macos.generatedXcodePropertiesFile);
      });
      test('injects plugins for Linux', () async {
        final fs = MemoryFileSystem.test();
        final linuxFeatureFlags = TestFeatureFlags(isLinuxEnabled: true);
        final toolContext = FakeToolContext(
          fs: fs,
          logger: logger,
          projectFactory: FlutterProjectFactory(
            config: FakeConfig(),
            featureFlags: linuxFeatureFlags,
            fileSystem: fs,
            logger: logger,
          ),
        );
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.linux.cmakeFile.createSync(recursive: true);
        await regeneratePlatformSpecificTooling(
          project,
          featureFlagsOverride: linuxFeatureFlags,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(project.linux.managedDirectory.childFile('generated_plugin_registrant.h'));
        expectExists(project.linux.managedDirectory.childFile('generated_plugin_registrant.cc'));
      });
      test('injects plugins for Windows', () async {
        final fs = MemoryFileSystem.test();
        final windowsFeatureFlags = TestFeatureFlags(isWindowsEnabled: true);
        final toolContext = FakeToolContext(
          fs: fs,
          logger: logger,
          projectFactory: FlutterProjectFactory(
            config: FakeConfig(),
            featureFlags: windowsFeatureFlags,
            fileSystem: fs,
            logger: logger,
          ),
        );
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.windows.cmakeFile.createSync(recursive: true);
        await regeneratePlatformSpecificTooling(
          project,
          featureFlagsOverride: windowsFeatureFlags,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(project.windows.managedDirectory.childFile('generated_plugin_registrant.h'));
        expectExists(project.windows.managedDirectory.childFile('generated_plugin_registrant.cc'));
      });
      _testInMemory('creates Android library in module', (ToolContext toolContext, _) async {
        final FlutterProject project = await aModuleProject(toolContext: toolContext);
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        expectExists(project.android.hostAppGradleRoot.childFile('settings.gradle'));
        expectExists(project.android.hostAppGradleRoot.childFile('local.properties'));
        expectExists(
          androidPluginRegistrant(project.android.hostAppGradleRoot.childDirectory('Flutter')),
        );
      });
      _testInMemory('creates iOS pod in module', (ToolContext toolContext, _) async {
        final FlutterProject project = await aModuleProject(toolContext: toolContext);
        await regeneratePlatformSpecificTooling(
          project,
          releaseMode: false,
          toolContext: toolContext,
        );
        final Directory flutter = project.ios.hostAppRoot.childDirectory('Flutter');
        expectExists(flutter.childFile('podhelper.rb'));
        expectExists(flutter.childFile('flutter_export_environment.sh'));
        expectExists(flutter.childFile('Generated.xcconfig'));
        final Directory pluginRegistrantClasses = flutter
            .childDirectory('FlutterPluginRegistrant')
            .childDirectory('Classes');
        expectExists(pluginRegistrantClasses.childFile('GeneratedPluginRegistrant.h'));
        expectExists(pluginRegistrantClasses.childFile('GeneratedPluginRegistrant.m'));
      });

      test('Version.json info is correct', () {
        final fileSystem = MemoryFileSystem.test();
        final FlutterManifest manifest = FlutterManifest.createFromString('''
    name: test
    version: 1.0.0+3
    ''', logger: BufferLogger.test())!;
        final project = FlutterProject(fileSystem.systemTempDirectory, manifest, manifest);
        final versionInfo = jsonDecode(project.getVersionInfo()) as Map<String, dynamic>;
        expect(versionInfo['app_name'], 'test');
        expect(versionInfo['version'], '1.0.0');
        expect(versionInfo['build_number'], '3');
        expect(versionInfo['package_name'], 'test');
      });
      _testInMemory('gets xcworkspace directory', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.ios.xcodeProject.createSync();
        project.ios.hostAppRoot.childFile('._Runner.xcworkspace').createSync(recursive: true);
        project.ios.hostAppRoot.childFile('Runner.xcworkspace').createSync(recursive: true);

        expect(project.ios.xcodeWorkspace?.basename, 'Runner.xcworkspace');
      });
      _testInMemory('no xcworkspace directory found', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.ios.xcodeProject.createSync();
        expect(project.ios.xcodeWorkspace?.basename, null);
      });
    });

    group('module status', () {
      _testInMemory('is known for module', (ToolContext toolContext, _) async {
        final FlutterProject project = await aModuleProject(toolContext: toolContext);
        expect(project.isModule, isTrue);
        expect(project.android.isModule, isTrue);
        expect(project.ios.isModule, isTrue);
        expect(project.android.hostAppGradleRoot.basename, '.android');
        expect(project.ios.hostAppRoot.basename, '.ios');
      });
      _testInMemory('is known for non-module', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        expect(project.isModule, isFalse);
        expect(project.android.isModule, isFalse);
        expect(project.ios.isModule, isFalse);
        expect(project.android.hostAppGradleRoot.basename, 'android');
        expect(project.ios.hostAppRoot.basename, 'ios');
      });
    });

    group('example', () {
      _testInMemory('exists for plugin in legacy format', (ToolContext toolContext, _) async {
        final FlutterProject project = await aPluginProject(toolContext: toolContext);
        expect(project.isPlugin, isTrue);
        expect(project.hasExampleApp, isTrue);
      });
      _testInMemory('exists for plugin in multi-platform format', (
        ToolContext toolContext,
        _,
      ) async {
        final FlutterProject project = await aPluginProject(
          legacy: false,
          toolContext: toolContext,
        );
        expect(project.hasExampleApp, isTrue);
      });
      _testInMemory('does not exist for non-plugin', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        expect(project.isPlugin, isFalse);
        expect(project.hasExampleApp, isFalse);
      });
    });

    group('java gradle agp compatibility', () {
      Future<FlutterProject?> configureGradleAgpForTest({
        required String gradleV,
        required String agpV,
        required ToolContext toolContext,
      }) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        addRootGradleFile(
          project.directory,
          gradleFileContent: () {
            return '''
dependencies {
    classpath 'com.android.tools.build:gradle:$agpV'
}
''';
          },
        );
        addGradleWrapperFile(project.directory, gradleV);
        return project;
      }

      // Tests in this group that use overrides and _testInMemory should
      // be placed in their own group to avoid test pollution. This is
      // especially important for filesystem.
      group('_', () {
        final processManager = FakeProcessManager.list(<FakeCommand>[
          createKgpVersionCommand('1.9.20'),
        ]);
        final Java java = FakeJava(version: Version(17, 0, 2));
        _testInMemory('flamingo values are compatible', (ToolContext toolContext, _) async {
          final FlutterProject? project = await configureGradleAgpForTest(
            gradleV: '8.0',
            agpV: '7.4.2',
            toolContext: toolContext,
          );
          final CompatibilityResult value = await project!.android.hasValidJavaGradleAgpVersions(
            java: java,
            logger: logger,
            processManager: processManager,
          );
          expect(value.success, isTrue);
        }, processManager: processManager);
      });
      group('_', () {
        final Java java = FakeJava(version: const Version.withText(1, 8, 0, '1.8.0_242'));
        final processManager = FakeProcessManager.list(<FakeCommand>[
          createKgpVersionCommand('1.7.20'),
        ]);
        _testInMemory('java 8 era values are compatible', (ToolContext toolContext, _) async {
          final FlutterProject? project = await configureGradleAgpForTest(
            gradleV: '6.7.1',
            agpV: '4.2.0',
            toolContext: toolContext,
          );
          final CompatibilityResult value = await project!.android.hasValidJavaGradleAgpVersions(
            java: java,
            logger: logger,
            processManager: processManager,
          );
          expect(value.success, isTrue);
        }, processManager: processManager);
      });

      group('_', () {
        final processManager = FakeProcessManager.list(<FakeCommand>[
          createKgpVersionCommand('1.9.1'),
        ]);
        final Java java = FakeJava(version: Version(11, 0, 14));
        _testInMemory('electric eel era values are compatible', (ToolContext toolContext, _) async {
          final FlutterProject? project = await configureGradleAgpForTest(
            gradleV: '7.3.3',
            agpV: '7.2.0',
            toolContext: toolContext,
          );
          final CompatibilityResult value = await project!.android.hasValidJavaGradleAgpVersions(
            java: java,
            logger: logger,
            processManager: processManager,
          );
          expect(value.success, isTrue);
        }, processManager: processManager);
      });
      group('_', () {
        const javaV = '17.0.2';
        const gradleV = '6.7.3';
        const agpV = '7.2.0';
        const kgpV = '2.1.0';

        final processManager = FakeProcessManager.list(<FakeCommand>[
          createKgpVersionCommand(kgpV),
        ]);
        final Java java = FakeJava(version: Version.parse(javaV));
        _testInMemory('incompatible everything', (ToolContext toolContext, _) async {
          final FlutterProject? project = await configureGradleAgpForTest(
            gradleV: gradleV,
            agpV: agpV,
            toolContext: toolContext,
          );
          final CompatibilityResult value = await project!.android.hasValidJavaGradleAgpVersions(
            java: java,
            logger: logger,
            processManager: processManager,
          );
          expect(value.success, isFalse);
          // Should not have the valid string
          expect(
            value.description,
            isNot(contains(RegExp(AndroidProject.validJavaGradleAgpKgpString))),
          );
          // On gradle/agp error print help url and gradle and agp versions.
          expect(value.description, contains(RegExp(AndroidProject.gradleAgpCompatUrl)));
          expect(value.description, contains(RegExp(gradleV)));
          expect(value.description, contains(RegExp(agpV)));
          // On gradle/agp error print help url and java and gradle versions.
          expect(value.description, contains(RegExp(AndroidProject.javaGradleCompatUrl)));
          expect(value.description, contains(RegExp(javaV)));
          expect(value.description, contains(RegExp(gradleV)));
          // On kgp/gradle eror print help url and kgp versions
          expect(value.description, contains(RegExp(kgpV)));
          expect(value.description, contains(RegExp('KGP/Gradle')));
          expect(value.description, contains(RegExp(AndroidProject.kgpCompatUrl)));
          // On agp/kgp error print help url and agp and kgp versions
          expect(value.description, contains(RegExp(agpV)));
          expect(value.description, contains(RegExp(kgpV)));
          expect(value.description, contains(RegExp('AGP/KGP')));
          expect(value.description, contains(RegExp(AndroidProject.kgpCompatUrl)));
        }, processManager: processManager);
      });
      group('_', () {
        const javaV = '17.0.2';
        const gradleV = '6.7.3';
        const agpV = '4.2.0';
        const kgpV = '1.7.22';

        final processManager = FakeProcessManager.list(<FakeCommand>[
          createKgpVersionCommand(kgpV),
        ]);
        final Java java = FakeJava(version: Version(17, 0, 2));
        _testInMemory('incompatible java/gradle only', (ToolContext toolContext, _) async {
          final FlutterProject? project = await configureGradleAgpForTest(
            gradleV: gradleV,
            agpV: agpV,
            toolContext: toolContext,
          );
          final CompatibilityResult value = await project!.android.hasValidJavaGradleAgpVersions(
            java: java,
            logger: logger,
            processManager: processManager,
          );
          expect(value.success, isFalse);
          // Should not have the valid string.
          expect(
            value.description,
            isNot(contains(RegExp(AndroidProject.validJavaGradleAgpKgpString))),
          );
          // On gradle/agp error print help url and java and gradle versions.
          expect(value.description, contains(RegExp(AndroidProject.javaGradleCompatUrl)));
          expect(value.description, contains(RegExp(javaV)));
          expect(value.description, contains(RegExp(gradleV)));
        }, processManager: processManager);
      });
      group('_', () {
        final Java java = FakeJava(version: Version(11, 0, 2));
        final processManager = FakeProcessManager.any();
        _testInMemory('incompatible gradle/agp only', (ToolContext toolContext, _) async {
          const gradleV = '7.0.3';
          const agpV = '7.1.0';
          final FlutterProject? project = await configureGradleAgpForTest(
            gradleV: gradleV,
            agpV: agpV,
            toolContext: toolContext,
          );
          final CompatibilityResult value = await project!.android.hasValidJavaGradleAgpVersions(
            java: java,
            logger: logger,
            processManager: processManager,
          );
          expect(value.success, isFalse);
          // Should not have the valid string.
          expect(
            value.description,
            isNot(contains(RegExp(AndroidProject.validJavaGradleAgpKgpString))),
          );
          // On gradle/agp error print help url and gradle and agp versions.
          expect(value.description, contains(RegExp(AndroidProject.gradleAgpCompatUrl)));
          expect(value.description, contains(RegExp(gradleV)));
          expect(value.description, contains(RegExp(agpV)));
        }, processManager: processManager);
      });
      group('_', () {
        const gradleV = '8.11';
        const agpV = '8.7.2';
        const kgpV = '2.1.10';

        final processManager = FakeProcessManager.list(<FakeCommand>[
          createKgpVersionCommand(kgpV),
        ]);
        final Java java = FakeJava(version: Version(17, 0, 2));
        _testInMemory('incompatible kgp/gradle only', (ToolContext toolContext, _) async {
          final FlutterProject? project = await configureGradleAgpForTest(
            gradleV: gradleV,
            agpV: agpV,
            toolContext: toolContext,
          );
          final CompatibilityResult value = await project!.android.hasValidJavaGradleAgpVersions(
            java: java,
            logger: logger,
            processManager: processManager,
          );
          expect(value.success, isFalse);
          // Should not have the valid string.
          expect(
            value.description,
            isNot(contains(RegExp(AndroidProject.validJavaGradleAgpKgpString))),
          );
          // On gradle/agp error print help url and java and gradle versions.
          expect(value.description, contains(RegExp(AndroidProject.kgpCompatUrl)));
          expect(value.description, contains(RegExp(kgpV)));
          expect(value.description, contains(RegExp(gradleV)));
        }, processManager: processManager);
      });
      group('_', () {
        const gradleV = '8.9';
        const agpV = '8.7.2';
        const kgpV = '2.0.20';

        final processManager = FakeProcessManager.list(<FakeCommand>[
          createKgpVersionCommand(kgpV),
        ]);
        final Java java = FakeJava(version: Version(17, 0, 2));
        _testInMemory('incompatible agp/kgp only', (ToolContext toolContext, _) async {
          final FlutterProject? project = await configureGradleAgpForTest(
            gradleV: gradleV,
            agpV: agpV,
            toolContext: toolContext,
          );
          final CompatibilityResult value = await project!.android.hasValidJavaGradleAgpVersions(
            java: java,
            logger: logger,
            processManager: processManager,
          );
          expect(value.success, isFalse);
          // Should not have the valid string.
          expect(
            value.description,
            isNot(contains(RegExp(AndroidProject.validJavaGradleAgpKgpString))),
          );
          // On gradle/agp error print help url and java and gradle versions.
          expect(value.description, contains(RegExp(kgpV)));
          expect(value.description, contains(RegExp(agpV)));
          expect(value.description, contains(RegExp('AGP/KGP')));
          expect(value.description, contains(RegExp(AndroidProject.kgpCompatUrl)));
        }, processManager: processManager);
      });
      group('_', () {
        final Java java = FakeJava(version: Version(11, 0, 2));
        final processManager = FakeProcessManager.any();
        _testInMemory('null agp only', (ToolContext toolContext, _) async {
          const gradleV = '7.0.3';
          final FlutterProject? project = await configureGradleAgpForTest(
            gradleV: gradleV,
            agpV: '',
            toolContext: toolContext,
          );
          final CompatibilityResult value = await project!.android.hasValidJavaGradleAgpVersions(
            java: java,
            logger: logger,
            processManager: processManager,
          );
          expect(value.success, isFalse);
          // Should not have the valid string.
          expect(
            value.description,
            isNot(contains(RegExp(AndroidProject.validJavaGradleAgpKgpString))),
          );
          // On gradle/agp error print help url null value for agp.
          expect(value.description, contains(RegExp(AndroidProject.gradleAgpCompatUrl)));
          expect(value.description, contains(RegExp(gradleV)));
          expect(value.description, contains(RegExp('null')));
        }, processManager: processManager);
      });
    });

    group('language', () {
      late XcodeProjectInterpreter xcodeProjectInterpreter;
      late MemoryFileSystem fs;
      late FlutterProjectFactory flutterProjectFactory;
      late ToolContext toolContext;
      setUp(() {
        fs = MemoryFileSystem.test();
        xcodeProjectInterpreter = XcodeProjectInterpreter.test(
          toolContext: FakeToolContext.macosHost(processManager: FakeProcessManager.any()),
        );
        flutterProjectFactory = FlutterProjectFactory(
          config: FakeConfig(),
          fileSystem: fs,
          logger: logger,
          xcodeProjectInterpreter: xcodeProjectInterpreter,
        );
        toolContext = FakeToolContext(
          fs: fs,
          logger: logger,
          projectFactory: flutterProjectFactory,
        );
      });

      test('default host app language', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        expect(project.android.isKotlin, isFalse);
        expect(project.android.appliesKotlinAndroidPlugin, isFalse);
      });

      test('kotlin host app language', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          gradleFileContent: () {
            return '''
apply plugin: 'com.android.application'
apply plugin: 'kotlin-android'
''';
          },
        );
        expect(project.android.isKotlin, isTrue);
        expect(project.android.appliesKotlinAndroidPlugin, isTrue);
      });

      test('kotlin host app language with Gradle Kotlin DSL', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () {
            return '''
plugins {
    id "com.android.application"
    id "kotlin-android"
    id "dev.flutter.flutter-gradle-plugin"
}
''';
          },
        );
        expect(project.android.isKotlin, isTrue);
        expect(project.android.appliesKotlinAndroidPlugin, isTrue);
      });

      test('kotlin host app language with Gradle Kotlin DSL and typesafe plugin id', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () {
            return '''
plugins {
    id "com.android.application"
    id "kotlin-android"
    dev.flutter.`flutter-gradle-plugin`
}
''';
          },
        );
        expect(project.android.isKotlin, isTrue);
        expect(project.android.appliesKotlinAndroidPlugin, isTrue);
      });

      test('kotlin host app language with id("org.jetbrains.kotlin.android") version', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () {
            return '''
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android") version "2.4.20"
}
''';
          },
        );
        expect(project.android.appliesKotlinAndroidPlugin, isTrue);
      });

      test('kotlin host app language with kotlin("android") version', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () {
            return '''
plugins {
    id("com.android.application")
    kotlin("android") version "2.4.20"
}
''';
          },
        );
        expect(project.android.appliesKotlinAndroidPlugin, isTrue);
      });

      test('kotlin host app language with alias(libs.plugins.jetbrains.kotlin.android)', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () {
            return '''
plugins {
    id("com.android.application")
    alias(libs.plugins.jetbrains.kotlin.android)
}
''';
          },
        );
        expect(project.android.appliesKotlinAndroidPlugin, isTrue);
      });

      test('appliesKotlinAndroidPlugin escapes literal dots and accepts parenthesized version', () {
        final FileSystem fileSystem = MemoryFileSystem.test();
        final Directory projectDir = fileSystem.directory('/app')..createSync(recursive: true);
        projectDir.childFile('pubspec.yaml').writeAsStringSync(validPubspec);
        final FlutterProject project = FlutterProject.fromDirectoryTest(projectDir);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () => '''
plugins {
    id("com.android.application")
    id("orgXjetbrainsYkotlinZandroid")
}
''',
        );
        expect(project.android.appliesKotlinAndroidPlugin, isFalse);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () => '''
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android") version("2.4.20")
}
''',
        );
        expect(project.android.appliesKotlinAndroidPlugin, isTrue);
      });

      group('newDslBlockingBuildFiles', () {
        const migratedPlugin = '''
plugins { id("com.android.library") }
android { namespace = "a" }
''';

        FlutterProject createTestProject(
          FileSystem fileSystem, {
          String path = '/app',
          String? pubspecContent,
        }) {
          final Directory projectDir = fileSystem.directory(path)..createSync(recursive: true);
          projectDir.childFile('pubspec.yaml').writeAsStringSync(pubspecContent ?? validPubspec);
          addAndroidGradleFile(
            projectDir,
            gradleFileContent: () => 'plugins { id "com.android.application" }\n',
          );
          return FlutterProject.fromDirectoryTest(projectDir);
        }

        void writePlugins(
          FlutterProject project,
          Map<String, String> pluginBuildFiles, {
          bool kotlinDsl = false,
          Set<String> nonNativePlugins = const <String>{},
        }) {
          final FileSystem fileSystem = project.directory.fileSystem;
          final plugins = <Map<String, Object?>>[];
          final buildFileName = kotlinDsl ? 'build.gradle.kts' : 'build.gradle';
          for (final MapEntry<String, String> entry in pluginBuildFiles.entries) {
            final Directory pluginDir = fileSystem.directory('/pub/${entry.key}');
            pluginDir.childDirectory('android').childFile(buildFileName)
              ..createSync(recursive: true)
              ..writeAsStringSync(entry.value);
            plugins.add(<String, Object?>{
              'name': entry.key,
              'path': pluginDir.path,
              if (nonNativePlugins.contains(entry.key)) 'native_build': false,
            });
          }
          project.flutterPluginsDependenciesFile.writeAsStringSync(
            json.encode(<String, Object?>{
              'plugins': <String, Object?>{'android': plugins},
            }),
          );
        }

        test('returns empty for a zero-plugin app with package_config.json and no plugin list', () {
          final FileSystem fileSystem = MemoryFileSystem.test();
          final FlutterProject project = createTestProject(fileSystem);
          final Directory pureDartPkg = fileSystem.directory('/pub/pure_dart')
            ..createSync(recursive: true);
          writePackageConfigFiles(
            directory: project.directory,
            mainLibName: 'hello',
            packages: <String, String>{'pure_dart': pureDartPkg.uri.toString()},
          );

          expect(project.flutterPluginsDependenciesFile.existsSync(), isFalse);
          expect(project.android.newDslBlockingBuildFiles, isEmpty);
        });

        test(
          'returns null when both .flutter-plugins-dependencies and package_config.json are absent',
          () {
            final FileSystem fileSystem = MemoryFileSystem.test();
            final FlutterProject project = createTestProject(fileSystem);

            expect(project.flutterPluginsDependenciesFile.existsSync(), isFalse);
            expect(project.android.newDslBlockingBuildFiles, isNull);
          },
        );

        test('returns null when .flutter-plugins-dependencies is absent and package_config.json '
            'references an Android plugin package', () {
          for (final buildFileName in <String>['build.gradle', 'build.gradle.kts']) {
            final FileSystem fileSystem = MemoryFileSystem.test();
            final FlutterProject project = createTestProject(fileSystem);
            final Directory androidPkg = fileSystem.directory('/pub/plugin_a');
            androidPkg.childDirectory('android').childFile(buildFileName)
              ..createSync(recursive: true)
              ..writeAsStringSync(migratedPlugin);
            writePackageConfigFiles(
              directory: project.directory,
              mainLibName: 'hello',
              packages: <String, String>{'plugin_a': androidPkg.uri.toString()},
            );

            expect(
              project.android.newDslBlockingBuildFiles,
              isNull,
              reason: 'Expected null for $buildFileName without .flutter-plugins-dependencies',
            );
          }
        });

        test('checks only the dependencies of a zero-plugin app in a pub workspace, whose '
            'package_config.json lists every workspace package', () {
          final FileSystem fileSystem = MemoryFileSystem.test();
          final FlutterProject project = createTestProject(fileSystem);
          final Directory otherWorkspacePlugin = fileSystem.directory('/pub/workspace_plugin');
          otherWorkspacePlugin.childDirectory('android').childFile('build.gradle')
            ..createSync(recursive: true)
            ..writeAsStringSync(migratedPlugin);
          writePackageConfigFiles(
            directory: project.directory,
            mainLibName: 'hello',
            packages: <String, String>{'workspace_plugin': otherWorkspacePlugin.uri.toString()},
            // The app does not depend on the other workspace package.
            dependencies: const <String>[],
          );

          expect(project.flutterPluginsDependenciesFile.existsSync(), isFalse);
          expect(project.android.newDslBlockingBuildFiles, isEmpty);
        });

        test('returns null when package_graph.json is missing for a zero-plugin app', () {
          final FileSystem fileSystem = MemoryFileSystem.test();
          final FlutterProject project = createTestProject(fileSystem);
          writePackageConfigFiles(directory: project.directory, mainLibName: 'hello');
          project.directory
              .childDirectory('.dart_tool')
              .childFile('package_graph.json')
              .deleteSync();

          expect(project.android.newDslBlockingBuildFiles, isNull);
        });

        test('returns null for malformed .flutter-plugins-dependencies shapes', () {
          for (final badContents in <String>[
            '{',
            '{}',
            '[]',
            '{"plugins":[]}',
            '{"plugins":{"android":"bad"}}',
            '{"plugins":{"android":["bad"]}}',
            '{"plugins":{"android":[{"name":"missing_path"}]}}',
          ]) {
            final FileSystem fileSystem = MemoryFileSystem.test();
            final FlutterProject project = createTestProject(fileSystem);
            project.flutterPluginsDependenciesFile.writeAsStringSync(badContents);

            expect(
              project.android.newDslBlockingBuildFiles,
              isNull,
              reason: 'Expected null for $badContents',
            );
          }
        });

        test('skips native_build: false entries while reporting blocking native plugins', () {
          final FileSystem fileSystem = MemoryFileSystem.test();
          final FlutterProject project = createTestProject(fileSystem);
          writePlugins(
            project,
            <String, String>{
              'good': migratedPlugin,
              'dart_only_wrapper': 'android.libraryVariants.all { }\n',
              'blocking_native': 'android.libraryVariants.all { }\n',
            },
            kotlinDsl: true,
            nonNativePlugins: const <String>{'dart_only_wrapper'},
          );

          expect(project.android.newDslBlockingBuildFiles, <String>[
            fileSystem.path.join('/pub/blocking_native', 'android', 'build.gradle.kts'),
          ]);
        });

        test('reports blocking root android/build.gradle(.kts) files', () {
          for (final buildFileName in <String>['build.gradle', 'build.gradle.kts']) {
            final FileSystem fileSystem = MemoryFileSystem.test();
            final FlutterProject project = createTestProject(fileSystem);
            writePlugins(project, const <String, String>{});
            final File rootBuildFile =
                project.directory.childDirectory('android').childFile(buildFileName)
                  ..writeAsStringSync("apply plugin: 'kotlin-android'\n");

            expect(project.android.newDslBlockingBuildFiles, <String>[rootBuildFile.path]);
          }
        });

        test('reports blocking app android/app/build.gradle(.kts) files', () {
          final FileSystem fileSystem = MemoryFileSystem.test();
          final FlutterProject project = createTestProject(fileSystem);
          addAndroidGradleFile(
            project.directory,
            gradleFileContent: () => 'android.applicationVariants.all { }\n',
          );
          writePlugins(project, const <String, String>{});

          expect(project.android.newDslBlockingBuildFiles, <String>[
            project.android.appGradleFile.path,
          ]);
        });

        test('reports blocking deferred component module build files', () {
          final FileSystem fileSystem = MemoryFileSystem.test();
          final FlutterProject project = createTestProject(
            fileSystem,
            pubspecContent: '''
name: hello
flutter:
  deferred-components:
    - name: component1
    - name: component2
''',
          );
          writePlugins(project, const <String, String>{});
          project.directory
              .childDirectory('android')
              .childDirectory('component1')
              .childFile('build.gradle')
            ..createSync(recursive: true)
            ..writeAsStringSync('plugins { id "com.android.dynamic-feature" }\n');
          final File blockingComponentFile =
              project.directory
                  .childDirectory('android')
                  .childDirectory('component2')
                  .childFile('build.gradle.kts')
                ..createSync(recursive: true)
                ..writeAsStringSync('android.applicationVariants.all { }\n');

          expect(project.android.newDslBlockingBuildFiles, <String>[blockingComponentFile.path]);
        });

        test('reports blocking .android/Flutter/build.gradle for modules', () {
          final FileSystem fileSystem = MemoryFileSystem.test();
          final Directory moduleDir = fileSystem.directory('/my_module')
            ..createSync(recursive: true);
          moduleDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_module
flutter:
  module:
    androidPackage: com.example.my_module
''');
          // Editable host app exists in `android/`, while the generated Flutter
          // library module lives in `.android/Flutter/build.gradle`.
          addAndroidGradleFile(
            moduleDir,
            gradleFileContent: () => 'plugins { id "com.android.application" }\n',
          );
          final File flutterModuleGradle =
              moduleDir
                  .childDirectory('.android')
                  .childDirectory('Flutter')
                  .childFile('build.gradle')
                ..createSync(recursive: true)
                ..writeAsStringSync('android.libraryVariants.all { }\n');
          final FlutterProject project = FlutterProject.fromDirectoryTest(moduleDir);
          writePlugins(project, const <String, String>{});

          expect(project.isModule, isTrue);
          expect(project.android.newDslBlockingBuildFiles, <String>[flutterModuleGradle.path]);
        });
      });

      for (final (String description, String gradleFileContent, bool kotlinDsl)
          in <(String, String, bool)>[
            (
              "apply plugin: 'org.jetbrains.kotlin.android'",
              "apply plugin: 'com.android.application'\napply plugin: 'org.jetbrains.kotlin.android'\n",
              false,
            ),
            (
              'apply(plugin = "kotlin-android")',
              'apply(plugin = "com.android.application")\napply(plugin = "kotlin-android")\n',
              true,
            ),
            (
              'id("kotlin-android") with a trailing comment',
              'plugins {\n    id("com.android.application")\n    id("kotlin-android") // keep\n}\n',
              true,
            ),
          ]) {
        test('appliesKotlinAndroidPlugin detects $description', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          addAndroidGradleFile(
            project.directory,
            kotlinDsl: kotlinDsl,
            gradleFileContent: () => gradleFileContent,
          );
          expect(project.android.appliesKotlinAndroidPlugin, isTrue);
        });
      }

      test('kotlin-android declared with apply false is not applied', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () {
            return '''
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}
''';
          },
        );
        expect(project.android.appliesKotlinAndroidPlugin, isFalse);
      });

      test('kotlin host app language with kotlin("android")', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () {
            return '''
plugins {
    id("com.android.application")
    kotlin("android")
}
''';
          },
        );
        expect(project.android.isKotlin, isTrue);
        expect(project.android.appliesKotlinAndroidPlugin, isTrue);
      });

      test('kotlin host app language with alias(libs.plugins.kotlin.android)', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () {
            return '''
plugins {
    id("com.android.application")
    alias(libs.plugins.kotlin.android)
}
''';
          },
        );
        expect(project.android.isKotlin, isTrue);
        expect(project.android.appliesKotlinAndroidPlugin, isTrue);
      });

      test('Gradle Groovy files are preferred to Gradle Kotlin files', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);

        addAndroidGradleFile(
          project.directory,
          gradleFileContent: () {
            return '''
plugins {
    id "com.android.application"
    id "dev.flutter.flutter-gradle-plugin"
}
''';
          },
        );
        addAndroidGradleFile(
          project.directory,
          kotlinDsl: true,
          gradleFileContent: () {
            return '''
plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
}
''';
          },
        );

        expect(project.android.isKotlin, isFalse);
        expect(project.android.appliesKotlinAndroidPlugin, isFalse);
      });

      group('_kotlinCompilerOptionsPattern', () {
        void testRegex(String description, String content, {bool expected = true}) {
          test(description, () async {
            final FlutterProject project = await someProject(toolContext: toolContext);
            addAndroidGradleFile(project.directory, gradleFileContent: () => content);
            expect(project.android.isKotlin, expected);
            expect(project.android.appliesKotlinAndroidPlugin, isFalse);
          });
        }

        testRegex('matches standard formatting', '''
kotlin {
  compilerOptions {
    jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
  }
}
''');

        testRegex('matches irregular whitespace', '''
kotlin
{
  compilerOptions
  {
    jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
  }
}
''');

        testRegex('matches even when there are additional blocks in kotlin{}', '''
kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }

    sourceSets {
        main {
            kotlin.srcDir("src/main/custom_kotlin")
        }
    }
}
''');

        testRegex(
          'matches no spacing',
          'kotlin{compilerOptions{jvmTarget=org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17}}',
        );

        testRegex('does not match generic block without kotlin.compilerOptions{} DSL', '''
android {
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
''', expected: false);
      });

      test('isKotlin is true if src/main/kotlin directory exists', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.android.hostAppGradleRoot
            .childDirectory('app')
            .childDirectory('src')
            .childDirectory('main')
            .childDirectory('kotlin')
            .createSync(recursive: true);
        expect(project.android.isKotlin, isTrue);
      });

      test('isKotlin is false if src/main/kotlin directory does not exist', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.android.hostAppGradleRoot
            .childDirectory('app')
            .childDirectory('src')
            .childDirectory('main')
            .childDirectory('java')
            .createSync(recursive: true);
        expect(project.android.isKotlin, isFalse);
      });
    });

    group('With mocked context', () {
      late MemoryFileSystem fs;
      late FakePlistParser testPlistUtils;
      late FakeXcodeProjectInterpreter xcodeProjectInterpreter;
      late FlutterProjectFactory flutterProjectFactory;
      late ToolContext toolContext;
      setUp(() {
        fs = MemoryFileSystem.test();
        testPlistUtils = FakePlistParser();
        xcodeProjectInterpreter = FakeXcodeProjectInterpreter();
        flutterProjectFactory = FlutterProjectFactory(
          config: FakeConfig(),
          fileSystem: fs,
          logger: logger,
          plistParser: testPlistUtils,
          xcodeProjectInterpreter: xcodeProjectInterpreter,
        );
        toolContext = FakeToolContext(
          fs: fs,
          logger: logger,
          projectFactory: flutterProjectFactory,
        );
      });

      void testWithMocks(String description, Future<void> Function() testMethod) {
        test(description, testMethod);
      }

      group('universal link', () {
        testWithMocks('build with flavor', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProject.createSync();
          project.ios.defaultHostInfoPlist.createSync(recursive: true);
          const entitlementFilePath = 'myEntitlement.Entitlement';
          project.ios.hostAppRoot.childFile(entitlementFilePath).createSync(recursive: true);

          const buildContext = XcodeProjectBuildContext(target: 'Runner', configuration: 'config');
          xcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
            IosProject.kProductBundleIdKey: 'io.flutter.someProject',
            IosProject.kTeamIdKey: 'ABC',
            IosProject.kEntitlementFilePathKey: entitlementFilePath,
            'SUFFIX': 'suffix',
          };
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );
          testPlistUtils.setProperty(
            PlistParser.kCFBundleIdentifierKey,
            r'$(PRODUCT_BUNDLE_IDENTIFIER).$(SUFFIX)',
          );
          testPlistUtils.setProperty(PlistParser.kAssociatedDomainsKey, <String>[
            'applinks:example.com',
            'applinks:example2.com',
            'applinks:example3.com?mode=developer',
          ]);
          final String outputFilePath = await project.ios.outputsUniversalLinkSettings(
            target: 'Runner',
            configuration: 'config',
          );
          final File outputFile = fs.file(outputFilePath);
          final json = jsonDecode(outputFile.readAsStringSync()) as Map<String, Object?>;

          expect(
            json['associatedDomains'],
            unorderedEquals(<String>['example.com', 'example2.com', 'example3.com']),
          );
          expect(json['teamIdentifier'], 'ABC');
          expect(json['bundleIdentifier'], 'io.flutter.someProject.suffix');
        });

        testWithMocks('can handle entitlement file in nested directory structure.', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProject.createSync();
          project.ios.defaultHostInfoPlist.createSync(recursive: true);
          const entitlementFilePath = 'nested/somewhere/myEntitlement.Entitlement';
          project.ios.hostAppRoot.childFile(entitlementFilePath).createSync(recursive: true);

          const buildContext = XcodeProjectBuildContext(target: 'Runner', configuration: 'config');
          xcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
            IosProject.kProductBundleIdKey: 'io.flutter.someProject',
            IosProject.kTeamIdKey: 'ABC',
            IosProject.kEntitlementFilePathKey: entitlementFilePath,
            'SUFFIX': 'suffix',
          };
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );
          testPlistUtils.setProperty(
            PlistParser.kCFBundleIdentifierKey,
            r'$(PRODUCT_BUNDLE_IDENTIFIER).$(SUFFIX)',
          );
          testPlistUtils.setProperty(PlistParser.kAssociatedDomainsKey, <String>[
            'applinks:example.com',
            'applinks:example2.com',
          ]);

          final String outputFilePath = await project.ios.outputsUniversalLinkSettings(
            target: 'Runner',
            configuration: 'config',
          );
          final File outputFile = fs.file(outputFilePath);
          final json = jsonDecode(outputFile.readAsStringSync()) as Map<String, Object?>;
          expect(
            json['associatedDomains'],
            unorderedEquals(<String>['example.com', 'example2.com']),
          );
          expect(json['teamIdentifier'], 'ABC');
          expect(json['bundleIdentifier'], 'io.flutter.someProject.suffix');
        });

        testWithMocks('return empty when no entitlement', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProject.createSync();
          project.ios.defaultHostInfoPlist.createSync(recursive: true);

          const buildContext = XcodeProjectBuildContext(target: 'Runner', configuration: 'config');
          xcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
            IosProject.kProductBundleIdKey: 'io.flutter.someProject',
            IosProject.kTeamIdKey: 'ABC',
          };
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );
          testPlistUtils.setProperty(
            PlistParser.kCFBundleIdentifierKey,
            r'$(PRODUCT_BUNDLE_IDENTIFIER)',
          );
          final String outputFilePath = await project.ios.outputsUniversalLinkSettings(
            target: 'Runner',
            configuration: 'config',
          );
          final File outputFile = fs.file(outputFilePath);
          final json = jsonDecode(outputFile.readAsStringSync()) as Map<String, Object?>;
          expect(json['teamIdentifier'], 'ABC');
          expect(json['bundleIdentifier'], 'io.flutter.someProject');
          expect(json['associatedDomains'], unorderedEquals(<String>[]));
        });
      });

      group('product bundle identifier', () {
        testWithMocks('null, if no build settings or plist entries', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          expect(await project.ios.productBundleIdentifier(null), isNull);
        });

        testWithMocks('from build settings, if no plist', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProject.createSync();
          const buildContext = XcodeProjectBuildContext(scheme: 'Runner');
          xcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
            IosProject.kProductBundleIdKey: 'io.flutter.someProject',
          };
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );

          expect(await project.ios.productBundleIdentifier(null), 'io.flutter.someProject');
        });

        testWithMocks('from project file, if no plist or build settings', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );

          addIosProjectFile(
            project.directory,
            projectFileContent: () {
              return projectFileWithBundleId('io.flutter.someProject');
            },
          );
          expect(await project.ios.productBundleIdentifier(null), 'io.flutter.someProject');
        });

        testWithMocks('from plist, if no variables', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.defaultHostInfoPlist.createSync(recursive: true);
          testPlistUtils.setProperty('CFBundleIdentifier', 'io.flutter.someProject');
          expect(await project.ios.productBundleIdentifier(null), 'io.flutter.someProject');
        });

        testWithMocks('from build settings and plist, if default variable', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProject.createSync();
          const buildContext = XcodeProjectBuildContext(scheme: 'Runner');
          xcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
            IosProject.kProductBundleIdKey: 'io.flutter.someProject',
          };
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );
          testPlistUtils.setProperty('CFBundleIdentifier', r'$(PRODUCT_BUNDLE_IDENTIFIER)');

          expect(await project.ios.productBundleIdentifier(null), 'io.flutter.someProject');
        });

        testWithMocks('from build settings and plist, by substitution', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProject.createSync();
          project.ios.defaultHostInfoPlist.createSync(recursive: true);
          const buildContext = XcodeProjectBuildContext(scheme: 'Runner');
          xcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
            IosProject.kProductBundleIdKey: 'io.flutter.someProject',
            'SUFFIX': 'suffix',
          };
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );
          testPlistUtils.setProperty(
            'CFBundleIdentifier',
            r'$(PRODUCT_BUNDLE_IDENTIFIER).$(SUFFIX)',
          );

          expect(await project.ios.productBundleIdentifier(null), 'io.flutter.someProject.suffix');
        });

        testWithMocks('Always pass parsing org on ios project with flavors', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          addIosProjectFile(
            project.directory,
            projectFileContent: () {
              return projectFileWithBundleId('io.flutter.someProject', qualifier: "'");
            },
          );
          project.ios.xcodeProject.createSync();
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['free', 'paid'],
            logger,
          );

          expect(await project.organizationNames, <String>[]);
        });

        testWithMocks('fails with no flavor and defined schemes', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProject.createSync();
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['free', 'paid'],
            logger,
          );

          await expectToolExitLater(
            project.ios.productBundleIdentifier(null),
            contains('You must specify a --flavor option to select one of the available schemes.'),
          );
        });

        testWithMocks('handles case insensitive flavor', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProject.createSync();
          const buildContext = XcodeProjectBuildContext(scheme: 'Free');
          xcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
            IosProject.kProductBundleIdKey: 'io.flutter.someProject',
          };
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Free'],
            logger,
          );
          const buildInfo = BuildInfo(
            BuildMode.debug,
            'free',
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          );

          expect(await project.ios.productBundleIdentifier(buildInfo), 'io.flutter.someProject');
        });

        testWithMocks('fails with flavor and default schemes', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProject.createSync();
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );
          const buildInfo = BuildInfo(
            BuildMode.debug,
            'free',
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          );

          await expectToolExitLater(
            project.ios.productBundleIdentifier(buildInfo),
            contains(
              'The Xcode project does not define custom schemes. You cannot use the --flavor option.',
            ),
          );
        });

        testWithMocks('empty surrounded by quotes', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );
          addIosProjectFile(
            project.directory,
            projectFileContent: () {
              return projectFileWithBundleId('', qualifier: '"');
            },
          );
          expect(await project.ios.productBundleIdentifier(null), '');
        });

        testWithMocks('surrounded by double quotes', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );
          addIosProjectFile(
            project.directory,
            projectFileContent: () {
              return projectFileWithBundleId('io.flutter.someProject', qualifier: '"');
            },
          );
          expect(await project.ios.productBundleIdentifier(null), 'io.flutter.someProject');
        });

        testWithMocks('surrounded by single quotes', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          xcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
            <String>[],
            <String>[],
            <String>['Runner'],
            logger,
          );
          addIosProjectFile(
            project.directory,
            projectFileContent: () {
              return projectFileWithBundleId('io.flutter.someProject', qualifier: "'");
            },
          );
          expect(await project.ios.productBundleIdentifier(null), 'io.flutter.someProject');
        });
      });

      group('flutterSwiftPackageInProjectSettings', () {
        testWithMocks('is false if pbxproj missing', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          expect(project.ios.xcodeProjectInfoFile.existsSync(), isFalse);
          expect(project.ios.flutterPluginSwiftPackageInProjectSettings, isFalse);
        });

        testWithMocks('is false if pbxproj does not contain FlutterGeneratedPluginSwiftPackage in build process', () async {
          final FlutterProject project = await someProject(toolContext: toolContext);
          project.ios.xcodeProjectInfoFile.createSync(recursive: true);
          expect(project.ios.xcodeProjectInfoFile.existsSync(), isTrue);
          expect(project.ios.flutterPluginSwiftPackageInProjectSettings, isFalse);
        });

        testWithMocks(
          'is true if pbxproj does contain FlutterGeneratedPluginSwiftPackage in build process',
          () async {
            final FlutterProject project = await someProject(toolContext: toolContext);
            project.ios.xcodeProjectInfoFile.createSync(recursive: true);
            project.ios.xcodeProjectInfoFile.writeAsStringSync('''
'		78A318202AECB46A00862997 /* FlutterGeneratedPluginSwiftPackage in Frameworks */ = {isa = PBXBuildFile; productRef = 78A3181F2AECB46A00862997 /* FlutterGeneratedPluginSwiftPackage */; };';
''');
            expect(project.ios.xcodeProjectInfoFile.existsSync(), isTrue);
            expect(project.ios.flutterPluginSwiftPackageInProjectSettings, isTrue);
          },
        );
      });
    });

    group('application bundle name', () {
      late MemoryFileSystem fs;
      late FakeXcodeProjectInterpreter mockXcodeProjectInterpreter;
      late ToolContext toolContext;
      setUp(() {
        fs = MemoryFileSystem.test();
        mockXcodeProjectInterpreter = FakeXcodeProjectInterpreter();
        final projectFactory = FlutterProjectFactory(
          config: FakeConfig(),
          fileSystem: fs,
          logger: logger,
          xcodeProjectInterpreter: mockXcodeProjectInterpreter,
        );
        toolContext = FakeToolContext(fs: fs, logger: logger, projectFactory: projectFactory);
      });

      test('app product name defaults to Runner', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        expect(await project.ios.productName(null), 'Runner');
      });

      test('app product name xcodebuild settings', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.ios.xcodeProject.createSync();
        const buildContext = XcodeProjectBuildContext(scheme: 'Runner');
        mockXcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
          'PRODUCT_NAME': 'My App',
        };
        mockXcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
          <String>[],
          <String>[],
          <String>['Runner'],
          logger,
        );

        expect(await project.ios.productName(null), 'My App');
      });
    });

    group('organization names set', () {
      _testInMemory('is empty, if project not created', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        expect(await project.organizationNames, isEmpty);
      });
      _testInMemory('is empty, if no platform folders exist', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.directory.createSync();
        expect(await project.organizationNames, isEmpty);
      });
      _testInMemory('is populated from iOS bundle identifier', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        addIosProjectFile(
          project.directory,
          projectFileContent: () {
            return projectFileWithBundleId('io.flutter.someProject', qualifier: "'");
          },
        );
        expect(await project.organizationNames, <String>['io.flutter']);
      });
      _testInMemory('is populated from Android application ID', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        addAndroidGradleFile(
          project.directory,
          gradleFileContent: () {
            return gradleFileWithApplicationId('io.flutter.someproject');
          },
        );
        expect(await project.organizationNames, <String>['io.flutter']);
      });
      _testInMemory('is populated from iOS bundle identifier in plugin example', (
        ToolContext toolContext,
        _,
      ) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        addIosProjectFile(
          project.example.directory,
          projectFileContent: () {
            return projectFileWithBundleId('io.flutter.someProject', qualifier: "'");
          },
        );
        expect(await project.organizationNames, <String>['io.flutter']);
      });
      _testInMemory('is populated from Android application ID in plugin example', (
        ToolContext toolContext,
        _,
      ) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        addAndroidGradleFile(
          project.example.directory,
          gradleFileContent: () {
            return gradleFileWithApplicationId('io.flutter.someproject');
          },
        );
        expect(await project.organizationNames, <String>['io.flutter']);
      });
      _testInMemory('is populated from Android group in plugin', (
        ToolContext toolContext,
        _,
      ) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        addAndroidWithGroup(project.directory, 'io.flutter.someproject');
        expect(await project.organizationNames, <String>['io.flutter']);
      });
      _testInMemory('is singleton, if sources agree', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        addIosProjectFile(
          project.directory,
          projectFileContent: () {
            return projectFileWithBundleId('io.flutter.someProject');
          },
        );
        addAndroidGradleFile(
          project.directory,
          gradleFileContent: () {
            return gradleFileWithApplicationId('io.flutter.someproject');
          },
        );
        expect(await project.organizationNames, <String>['io.flutter']);
      });
      _testInMemory('is non-singleton, if sources disagree', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        addIosProjectFile(
          project.directory,
          projectFileContent: () {
            return projectFileWithBundleId('io.flutter.someProject');
          },
        );
        addAndroidGradleFile(
          project.directory,
          gradleFileContent: () {
            return gradleFileWithApplicationId('io.clutter.someproject');
          },
        );
        expect(await project.organizationNames, <String>['io.flutter', 'io.clutter']);
      });
    });

    group('manifest', () {
      _testInMemory('can be replaced', (ToolContext toolContext, _) async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        final String originalPubspecContents = project.pubspecFile.readAsStringSync();
        final FlutterManifest updated = FlutterManifest.createFromString(
          validPubspecWithDependencies,
          logger: logger,
        )!;
        // Verifies the pubspec.yaml from [project] is overwritten with the pubspec
        // defined by [updated], both in the [FlutterProject] and on disk.
        expect(project.manifest, isNot(equals(updated)));
        project.replacePubspec(updated);
        expect(project.manifest, equals(updated));
        final String updatedPubspecContents = project.pubspecFile.readAsStringSync();
        expect(updatedPubspecContents, isNot(equals(originalPubspecContents)));
        expect(updatedPubspecContents, validPubspecWithDependenciesAndNullValues);
      });
    });

    group('Android project file getters', () {
      test('Project.android.gradleWrapperPropertiesFile resolves to gradle/wrapper/gradle-wrapper.properties', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync('flutter_project_test');
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        // Create gradle/wrapper/gradle-wrapper.properties inside the fake android dir
        final File expected =
            androidDir
                .childDirectory('gradle')
                .childDirectory('wrapper')
                .childFile('gradle-wrapper.properties')
              ..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.gradleWrapperPropertiesFile.path, expected.path);
      });
      test('Project.android.appGradleFile resolves to app/build.gradle', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync(
          'flutter_project_build_files',
        );
        final Directory androidDir = tempDir.childDirectory('android').childDirectory('app')
          ..createSync(recursive: true);

        final File expected = androidDir.childFile('build.gradle')..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.appGradleFile.path, expected.path);
      });
      test('Project.android.appGradleFile resolves to app/build.gradle.kts', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync(
          'flutter_project_build_files',
        );
        final Directory androidDir = tempDir.childDirectory('android').childDirectory('app')
          ..createSync(recursive: true);

        final File expected = androidDir.childFile('build.gradle.kts')..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.appGradleFile.path, expected.path);
      });
      test('Project.android.appGradleFile prefers app/build.gradle over app/build.gradle.kts', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync(
          'flutter_project_build_files',
        );
        final Directory androidDir = tempDir.childDirectory('android').childDirectory('app')
          ..createSync(recursive: true);
        androidDir.childFile('build.gradle.kts').createSync(recursive: true);
        final File expected = androidDir.childFile('build.gradle')..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.appGradleFile.path, expected.path);
      });

      test('Project.android.hostAppGradleFile resolves to android/build.gradle ', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync(
          'flutter_project_build_files',
        );
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        final File expected = androidDir.childFile('build.gradle')..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.hostAppGradleFile.path, expected.path);
      });
      test('Project.android.hostAppGradleFile resolves to android/build.gradle.kts', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync(
          'flutter_project_build_files',
        );
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        final File expected = androidDir.childFile('build.gradle.kts')..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.hostAppGradleFile.path, expected.path);
      });
      test('Project.android.hostAppGradleFile prefers android/build.gradle over android/build.gradle.kts', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync(
          'flutter_project_build_files',
        );
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);
        androidDir.childFile('build.gradle.kts').createSync(recursive: true);
        final File expected = androidDir.childFile('build.gradle')..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.hostAppGradleFile.path, expected.path);
      });
      test('Project.android.settingsGradleFile resolves to android/settings.gradle', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync(
          'flutter_project_build_files',
        );
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        final File expected = androidDir.childFile('settings.gradle')..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.settingsGradleFile.path, expected.path);
      });
      test('Project.android.settingsGradleFile resolves to android/settings.gradle.kts', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync(
          'flutter_project_build_files',
        );
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        final File expected = androidDir.childFile('settings.gradle.kts')
          ..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.settingsGradleFile.path, expected.path);
      });
      test('Project.android.settingsGradleFile prefers android/settings.gradle over android/settings.gradle.kts', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync(
          'flutter_project_build_files',
        );
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);
        androidDir.childFile('settings.gradle.kts').createSync(recursive: true);
        final File expected = androidDir.childFile('settings.gradle')..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.settingsGradleFile.path, expected.path);
      });
      test('Project.android.appManifestFile resolves to android/app/src/main/AndroidManifest.xml when build.gradle exists', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync('flutter_project_test');
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        androidDir.childFile('build.gradle').createSync();

        final File expected =
            androidDir
                .childDirectory('app')
                .childDirectory('src')
                .childDirectory('main')
                .childFile('AndroidManifest.xml')
              ..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.appManifestFile.path, expected.path);
      });
      test('Project.android.appManifestFile resolves to android/app/src/main/AndroidManifest.xml when build.gradle.kts exists', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync('flutter_project_test');
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        androidDir.childFile('build.gradle.kts').createSync();

        final File expected =
            androidDir
                .childDirectory('app')
                .childDirectory('src')
                .childDirectory('main')
                .childFile('AndroidManifest.xml')
              ..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.appManifestFile.path, expected.path);
      });
      test('Project.android.appManifestFile resolves to android/app/src/main/AndroidManifest.xml when both build.gradle and build.gradle.kts exists', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync('flutter_project_test');
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        androidDir.childFile('build.gradle').createSync();
        androidDir.childFile('build.gradle.kts').createSync();

        final File expected =
            androidDir
                .childDirectory('app')
                .childDirectory('src')
                .childDirectory('main')
                .childFile('AndroidManifest.xml')
              ..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.appManifestFile.path, expected.path);
      });
      test('Project.android.appManifestFile resolves to android/AndroidManifest.xml when not using Gradle', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync('flutter_project_test');
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        final File expected = androidDir.childFile('AndroidManifest.xml')
          ..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.appManifestFile.path, expected.path);
      });
      test('Project.android.localPropertiesFile resolves to android/local.properties', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory tempDir = fs.systemTempDirectory.createTempSync('flutter_project_test');
        final Directory androidDir = tempDir.childDirectory('android')..createSync(recursive: true);

        final File expected = androidDir.childFile('local.properties')..createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectory(tempDir, logger: logger);

        expect(project.android.localPropertiesFile.path, expected.path);
      });
    });

    group('workspaces', () {
      test('fails on invalid pubspec.yaml', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: parent
flutter:
workspace:
- child1
- child2
- child2/example
''');
        directory.childDirectory('child1').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child1
flutter:
resolution: workspace
''');
        directory.childDirectory('child2').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child2
flutter:
resolution: workspace
''');
        directory.childDirectory('child2').childDirectory('example').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child2_example
flutter:
resolution: workspace
''');

        expect(
          FlutterProject.fromDirectory(directory, logger: logger).workspaceProjects
              .map((FlutterProject subproject) => subproject.manifest.appName)
              .toList(),
          <String>['child1', 'child2', 'child2_example'],
        );
      });

      test('supports glob patterns in workspace entries', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: parent
flutter:
workspace:
- packages/*
''');
        directory.childDirectory('packages').childDirectory('child1').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child1
flutter:
resolution: workspace
''');
        directory.childDirectory('packages').childDirectory('child2').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child2
flutter:
resolution: workspace
''');

        expect(
          FlutterProject.fromDirectory(directory, logger: logger).workspaceProjects
              .map((FlutterProject subproject) => subproject.manifest.appName)
              .toList(),
          <String>['child1', 'child2'],
        );
      });

      test('supports recursive glob pattern ** in workspace entries', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: parent
flutter:
workspace:
- packages/**
''');
        directory.childDirectory('packages').childDirectory('child1').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child1
flutter:
resolution: workspace
''');
        directory
            .childDirectory('packages')
            .childDirectory('sub')
            .childDirectory('child2')
            .childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child2
flutter:
resolution: workspace
''');

        expect(
          FlutterProject.fromDirectory(directory, logger: logger).workspaceProjects
              .map((FlutterProject subproject) => subproject.manifest.appName)
              .toSet(),
          <String>{'child1', 'child2'},
        );
      });

      test('handles empty workspace entries gracefully', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: parent
flutter:
workspace:
- ''
''');
        expect(FlutterProject.fromDirectory(directory, logger: logger).workspaceProjects, isEmpty);
      });

      test('handles Windows backslash separators in workspace entries', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(r'''
name: parent
flutter:
workspace:
- packages\child1
- packages\*
''');
        directory.childDirectory('packages').childDirectory('child1').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child1
flutter:
resolution: workspace
''');
        directory.childDirectory('packages').childDirectory('child2').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child2
flutter:
resolution: workspace
''');

        expect(
          FlutterProject.fromDirectory(directory, logger: logger).workspaceProjects
              .map((FlutterProject subproject) => subproject.manifest.appName)
              .toSet(),
          <String>{'child1', 'child2'},
        );
      });

      test('ignores build and .dart_tool directories during workspace discovery', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: parent
flutter:
workspace:
- '*'
''');
        directory.childDirectory('packages').childDirectory('child1').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child1
flutter:
resolution: workspace
''');
        directory.childDirectory('other').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: other
flutter:
resolution: workspace
''');
        // A nested pubspec inside build/ or .dart_tool/ should be ignored when wildcard matching
        directory.childDirectory('build').childDirectory('nested').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: build_child
flutter:
resolution: workspace
''');
        directory.childDirectory('.dart_tool').childDirectory('nested').childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: dart_tool_child
flutter:
resolution: workspace
''');

        expect(
          FlutterProject.fromDirectory(directory, logger: logger).workspaceProjects
              .map((FlutterProject subproject) => subproject.manifest.appName)
              .toSet(),
          <String>{'other'},
        );
      });

      test('workspaceRoot returns root project for member projects', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: parent
flutter:
workspace:
- pkgs/*
''');
        final Directory child1Dir = directory.childDirectory('pkgs').childDirectory('child1');
        child1Dir.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: child1
flutter:
resolution: workspace
''');

        final FlutterProject parentProject = FlutterProject.fromDirectory(
          directory,
          logger: logger,
        );
        final FlutterProject childProject = FlutterProject.fromDirectory(child1Dir, logger: logger);

        expect(
          fs.path.canonicalize(childProject.workspaceRoot!.directory.path),
          fs.path.canonicalize(parentProject.directory.path),
        );
        expect(parentProject.workspaceRoot, null);
      });

      test('workspaceRoot works with relative paths', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject')..createSync(recursive: true);
        directory.childFile('pubspec.yaml').writeAsStringSync('''
name: parent
flutter:
workspace:
- child1
''');
        final Directory child1Dir = directory.childDirectory('child1')..createSync(recursive: true);
        child1Dir.childFile('pubspec.yaml').writeAsStringSync('''
name: child1
flutter:
resolution: workspace
''');

        final Directory originalCwd = fs.currentDirectory;
        try {
          fs.currentDirectory = directory;
          final FlutterProject childProject = FlutterProject.fromDirectory(
            fs.directory('child1'),
            logger: logger,
          );
          expect(
            fs.path.canonicalize(childProject.workspaceRoot!.directory.path),
            fs.path.canonicalize(fs.currentDirectory.path),
          );
        } finally {
          fs.currentDirectory = originalCwd;
        }
      });

      test('workspaceRoot is resilient to malformed sibling packages in workspace', () {
        final FileSystem fs = getFileSystemForPlatform();
        final Directory directory = fs.directory('myproject');
        directory.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: parent
flutter:
workspace:
- pkgs/*
''');
        final Directory validChildDir = directory
            .childDirectory('pkgs')
            .childDirectory('valid_child');
        validChildDir.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: valid_child
flutter:
resolution: workspace
''');
        final Directory brokenChildDir = directory
            .childDirectory('pkgs')
            .childDirectory('broken_child');
        brokenChildDir.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('invalid: yaml: [broken');

        final FlutterProject parentProject = FlutterProject.fromDirectory(
          directory,
          logger: logger,
        );
        final FlutterProject childProject = FlutterProject.fromDirectory(
          validChildDir,
          logger: logger,
        );

        expect(
          fs.path.canonicalize(childProject.workspaceRoot!.directory.path),
          fs.path.canonicalize(parentProject.directory.path),
        );
      });
    });
  });

  group('watch companion', () {
    late MemoryFileSystem fs;
    late FakePlistParser testPlistParser;
    late FakeXcodeProjectInterpreter mockXcodeProjectInterpreter;
    late FlutterProjectFactory flutterProjectFactory;
    late ToolContext toolContext;
    setUp(() {
      fs = MemoryFileSystem.test();
      testPlistParser = FakePlistParser();
      mockXcodeProjectInterpreter = FakeXcodeProjectInterpreter();
      flutterProjectFactory = FlutterProjectFactory(
        config: FakeConfig(),
        fileSystem: fs,
        logger: logger,
        plistParser: testPlistParser,
        xcodeProjectInterpreter: mockXcodeProjectInterpreter,
      );
      toolContext = FakeToolContext(fs: fs, logger: logger, projectFactory: flutterProjectFactory);
      const buildContext = XcodeProjectBuildContext(scheme: 'Runner');
      mockXcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
        IosProject.kProductBundleIdKey: 'io.flutter.someProject',
      };
    });

    test('cannot find bundle identifier', () async {
      final FlutterProject project = await someProject(toolContext: toolContext);
      final projectInfo = XcodeProjectInfo(<String>['WatchTarget'], <String>[], <String>[], logger);
      expect(
        await project.ios.containsWatchCompanion(
          projectInfo: projectInfo,
          buildInfo: BuildInfo.debug,
          deviceId: '123',
        ),
        isFalse,
      );
    });

    group('with bundle identifier and multiple schemes', () {
      setUp(() {
        mockXcodeProjectInterpreter.xcodeProjectInfo = XcodeProjectInfo(
          <String>['Runner', 'WatchTarget'],
          <String>[],
          <String>['Runner', 'WatchScheme'],
          logger,
        );
      });

      test('no Info.plist in target', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        expect(
          await project.ios.containsWatchCompanion(
            projectInfo: mockXcodeProjectInterpreter.xcodeProjectInfo,
            buildInfo: BuildInfo.debug,
            deviceId: '123',
          ),
          isFalse,
        );
      });

      test('Info.plist in target does not contain WKCompanionAppBundleIdentifier', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.ios.hostAppRoot
            .childDirectory('WatchTarget')
            .childFile('Info.plist')
            .createSync(recursive: true);

        expect(
          await project.ios.containsWatchCompanion(
            projectInfo: mockXcodeProjectInterpreter.xcodeProjectInfo,
            buildInfo: BuildInfo.debug,
            deviceId: '123',
          ),
          isFalse,
        );
      });

      test('target WKCompanionAppBundleIdentifier is not project bundle identifier', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.ios.hostAppRoot
            .childDirectory('WatchTarget')
            .childFile('Info.plist')
            .createSync(recursive: true);
        testPlistParser.setProperty(
          'WKCompanionAppBundleIdentifier',
          'io.flutter.someOTHERproject',
        );
        expect(
          await project.ios.containsWatchCompanion(
            projectInfo: mockXcodeProjectInterpreter.xcodeProjectInfo,
            buildInfo: BuildInfo.debug,
            deviceId: '123',
          ),
          isFalse,
        );
      });

      test('has watch companion in plist', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.ios.xcodeProject.createSync();
        project.ios.hostAppRoot
            .childDirectory('WatchTarget')
            .childFile('Info.plist')
            .createSync(recursive: true);
        testPlistParser.setProperty('WKCompanionAppBundleIdentifier', 'io.flutter.someProject');

        expect(
          await project.ios.containsWatchCompanion(
            projectInfo: mockXcodeProjectInterpreter.xcodeProjectInfo,
            buildInfo: BuildInfo.debug,
            deviceId: '123',
          ),
          isTrue,
        );
      });

      test('has watch companion in plist with xcode variable', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.ios.xcodeProject.createSync();
        const buildContext = XcodeProjectBuildContext(
          scheme: 'Runner',
          deviceId: '123',
        ); // for substituteXcodeVariables call of plist parsing
        mockXcodeProjectInterpreter.buildSettingsByBuildContext[buildContext] = <String, String>{
          IosProject.kProductBundleIdKey: 'io.flutter.someProject',
        };
        project.ios.hostAppRoot
            .childDirectory('WatchTarget')
            .childFile('Info.plist')
            .createSync(recursive: true);
        testPlistParser.setProperty(
          'WKCompanionAppBundleIdentifier',
          r'$(PRODUCT_BUNDLE_IDENTIFIER)',
        );

        expect(
          await project.ios.containsWatchCompanion(
            projectInfo: mockXcodeProjectInterpreter.xcodeProjectInfo,
            buildInfo: BuildInfo.debug,
            deviceId: '123',
          ),
          isTrue,
        );
      });

      test('has watch companion in other scheme build settings', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.ios.xcodeProject.createSync();
        project.ios.xcodeProjectInfoFile.writeAsStringSync('''
        Build settings for action build and target "WatchTarget":
            INFOPLIST_KEY_WKCompanionAppBundleIdentifier = io.flutter.someProject
''');

        const watchBuildContext = XcodeProjectBuildContext(
          scheme: 'WatchScheme',
          sdk: XcodeSdk.WatchOS,
        );
        mockXcodeProjectInterpreter.buildSettingsByBuildContext[watchBuildContext] =
            <String, String>{
              'INFOPLIST_KEY_WKCompanionAppBundleIdentifier': 'io.flutter.someProject',
            };

        expect(
          await project.ios.containsWatchCompanion(
            projectInfo: mockXcodeProjectInterpreter.xcodeProjectInfo,
            buildInfo: BuildInfo.debug,
            deviceId: '123',
          ),
          isTrue,
        );
      });

      test('has watch companion in other scheme build settings with xcode variable', () async {
        final FlutterProject project = await someProject(toolContext: toolContext);
        project.ios.xcodeProject.createSync();
        project.ios.xcodeProjectInfoFile.writeAsStringSync(r'''
        Build settings for action build and target "WatchTarget":
            INFOPLIST_KEY_WKCompanionAppBundleIdentifier = $(PRODUCT_BUNDLE_IDENTIFIER)
''');

        const watchBuildContext = XcodeProjectBuildContext(
          scheme: 'WatchScheme',
          sdk: XcodeSdk.WatchOS,
        );
        mockXcodeProjectInterpreter.buildSettingsByBuildContext[watchBuildContext] =
            <String, String>{
              IosProject.kProductBundleIdKey: 'io.flutter.someProject',
              'INFOPLIST_KEY_WKCompanionAppBundleIdentifier': r'$(PRODUCT_BUNDLE_IDENTIFIER)',
            };

        expect(
          await project.ios.containsWatchCompanion(
            projectInfo: mockXcodeProjectInterpreter.xcodeProjectInfo,
            buildInfo: BuildInfo.debug,
            deviceId: '123',
          ),
          isTrue,
        );
      });
    });

    test('FlutterProjectFactory lazily evaluates featureFlagsBuilder', () {
      final fs = MemoryFileSystem.test();
      final Directory projectDir = fs.directory('app');
      projectDir.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(validPubspec);
      projectDir.childDirectory('ios').createSync(recursive: true);
      var featureFlagsBuilderCalls = 0;
      final factory = FlutterProjectFactory(
        config: FakeConfig(),
        fileSystem: fs,
        logger: BufferLogger.test(),
        featureFlagsBuilder: () {
          featureFlagsBuilderCalls++;
          return TestFeatureFlags(isSwiftPackageManagerEnabled: true);
        },
        xcode: Xcode.test(
          toolContext: FakeToolContext.macosHost(processManager: FakeProcessManager.any()),
        ),
      );
      expect(featureFlagsBuilderCalls, 0);

      final FlutterProject project = factory.fromDirectory(projectDir);
      expect(featureFlagsBuilderCalls, 1);
      expect(project.ios.usesSwiftPackageManager, isTrue);
    });
  });
}

Future<void> regeneratePlatformSpecificTooling(
  FlutterProject project, {
  required bool releaseMode,
  required ToolContext toolContext,
  FeatureFlags? featureFlagsOverride,
}) {
  const analytics = NoOpAnalytics();
  final ToolContext(:Cache cache, :Logger logger, :OperatingSystemUtils os, :Platform platform) =
      toolContext;
  return project.regeneratePlatformSpecificTooling(
    toolContext: toolContext,
    analytics: analytics,
    cocoaPods: CocoaPods(
      analytics: analytics,
      toolContext: toolContext,
      xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
    ),
    featureFlags: featureFlagsOverride ?? TestFeatureFlags(),
    gradleUtils: gradle_utils.GradleUtils(
      operatingSystemUtils: os,
      logger: logger,
      platform: platform,
      cache: cache,
    ),
    plistParser: FakePlistParser(),
    releaseMode: releaseMode,
    templatePathProvider: TemplatePathProvider(flutterRoot: cache.flutterRoot),
    templateRenderer: const MustacheTemplateRenderer(),
  );
}

Future<FlutterProject> someProject({
  required ToolContext toolContext,
  String? androidManifestOverride,
  bool includePubspec = true,
}) async {
  final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
  final Directory directory = fs.directory('some_project');
  writePackageConfigFiles(directory: fs.currentDirectory, mainLibName: 'hello');
  if (includePubspec) {
    directory.childFile('pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync(validPubspec);
  }
  directory.childDirectory('ios').createSync(recursive: true);
  final Directory androidDirectory = directory.childDirectory('android')
    ..createSync(recursive: true);
  androidDirectory
      .childFile('AndroidManifest.xml')
      .writeAsStringSync(androidManifestOverride ?? '<manifest></manifest>');
  return projectFactory.fromDirectory(directory);
}

Future<FlutterProject> projectWithPluginDependency({required ToolContext toolContext}) async {
  final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
  final Directory directory = fs.directory('some_project');
  writePackageConfigFiles(
    directory: directory,
    mainLibName: 'app_name',
    packages: <String, String>{'my_plugin': '/plugin_project'},
    devDependencies: <String>['my_plugin'],
  );
  directory.childFile('pubspec.yaml')
    ..createSync(recursive: true)
    ..writeAsStringSync('''
name: app_name
flutter:

dev_dependencies:
  my_plugin:
    sdk: flutter
''');
  directory.childDirectory('ios').createSync(recursive: true);
  final Directory androidDirectory = directory.childDirectory('android')
    ..createSync(recursive: true);
  androidDirectory.childFile('AndroidManifest.xml').writeAsStringSync('<manifest></manifest>');
  return projectFactory.fromDirectory(directory);
}

Future<FlutterProject> aPluginProject({
  required ToolContext toolContext,
  bool includeAndroidMain = false,
  bool legacy = true,
}) async {
  final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
  final Directory directory = fs.directory('plugin_project');
  directory.childDirectory('ios').createSync(recursive: true);
  directory.childDirectory('android').createSync(recursive: true);
  directory.childDirectory('example').createSync(recursive: true);
  String pluginPubSpec;
  if (legacy) {
    pluginPubSpec = '''
name: my_plugin
flutter:
  plugin:
    androidPackage: com.example
    pluginClass: MyPlugin
    iosPrefix: FLT
''';
  } else {
    pluginPubSpec = '''
name: my_plugin
flutter:
  plugin:
    platforms:
      android:
        package: com.example
        pluginClass: MyPlugin
      ios:
        pluginClass: MyPlugin
      linux:
        pluginClass: MyPlugin
      macos:
        pluginClass: MyPlugin
      windows:
        pluginClass: MyPlugin
''';
  }
  directory.childFile('pubspec.yaml').writeAsStringSync(pluginPubSpec);
  if (includeAndroidMain) {
    directory
        .childDirectory('android')
        .childFile(fs.path.join('src', 'main', 'java', 'com', 'example', 'MyPlugin.java'))
      ..createSync(recursive: true)
      ..writeAsStringSync('''
import io.flutter.embedding.engine.plugins.FlutterPlugin;
class MyPlugin extends FluttPlugin { /* ... */ }
''');
  }
  return projectFactory.fromDirectory(directory);
}

Future<FlutterProject> aModuleProject({required ToolContext toolContext}) async {
  final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
  final Directory directory = fs.directory('module_project');
  writePackageConfigFiles(mainLibName: 'my_module', directory: directory);
  directory.childFile('pubspec.yaml').writeAsStringSync('''
name: my_module
flutter:
  module:
    androidPackage: com.example
''');
  return projectFactory.fromDirectory(directory);
}

FakeCommand createKgpVersionCommand(String kgpV, {String? gradlewPath}) {
  gradlewPath ??= getFileSystemForPlatform().path.join(
    'some_project',
    'android',
    gradle_utils.getGradlewFileName(const LocalPlatform()),
  );
  return FakeCommand(
    command: <String>[gradlewPath, 'kgpVersion', '-q'],
    stdout:
        '''
KGP Version: $kgpV
''',
  );
}

/// Returns a fake of the `cache/artifacts/gradle_wrapper` directory.
///
/// Otherwise this hermeric (general.shard) test needs to download files from
/// the internet to run.
///
/// See https://github.com/flutter/flutter/issues/83275 for details.
void _insertFakeGradleArtifactDir({required Directory flutterRoot}) {
  final Directory artifactDir = flutterRoot
      .childDirectory('bin')
      .childDirectory('cache')
      .childDirectory('artifacts')
      .childDirectory('gradle_wrapper');

  artifactDir
    ..childFile('gradlew').createSync(recursive: true)
    ..childFile('gradlew.bat').createSync(recursive: true)
    ..childDirectory('wrapper').childFile('gradle-wrapper.jar').createSync(recursive: true);
}

/// Executes the [testMethod] in a context where the file system
/// is in memory.
@isTest
void _testInMemory(
  String description,
  Future<void> Function(ToolContext toolContext, BufferLogger logger) testMethod, {
  FileSystem? fileSystem,
  ProcessManager? processManager,
}) {
  final String flutterRoot = getFlutterRoot();
  final FileSystem testFileSystem = fileSystem ?? getFileSystemForPlatform();
  final hostFileSystem = LocalFileSystem.test(signals: FakeSignals());
  final testBufferLogger = BufferLogger.test();
  final testConfig = Config.test();
  final osUtils = FakeOperatingSystemUtils();
  const platform = LocalPlatform();
  final ProcessManager testProcessManager = processManager ?? FakeProcessManager.any();
  final cache = Cache(
    flutterRoot: flutterRoot,
    isLocalEngineBuilder: () => false,
    logger: testBufferLogger,
    fileSystem: testFileSystem,
    osUtils: osUtils,
    platform: platform,
    artifacts: <ArtifactSet>[],
  );
  final toolContext = FakeToolContext(
    cache: cache,
    config: testConfig,
    fs: testFileSystem,
    logger: testBufferLogger,
    os: osUtils,
    platform: platform,
    processManager: testProcessManager,
  );

  final Directory fakeFlutterRoot = testFileSystem.directory(flutterRoot);
  _insertFakeGradleArtifactDir(flutterRoot: fakeFlutterRoot);
  transfer(
    hostFileSystem
        .directory(flutterRoot)
        .childDirectory('packages')
        .childDirectory('flutter_tools')
        .childDirectory('templates'),
    testFileSystem,
  );
  // Set up enough of the packages to satisfy the templating code.
  final Directory dummyTemplateImagesDirectory = fakeFlutterRoot.parent;
  dummyTemplateImagesDirectory.createSync(recursive: true);
  writePackageConfigFiles(
    directory: testFileSystem
        .directory(flutterRoot)
        .childDirectory('packages')
        .childDirectory('flutter_tools'),
    mainLibName: 'app_name',
    packages: <String, String>{
      'flutter_template_images': dummyTemplateImagesDirectory.uri.toString(),
    },
  );

  test(description, () async {
    await testMethod(toolContext, testBufferLogger);
  });
}

/// Transfers files and folders from the local file system's Flutter
/// installation to an (in-memory) file system used for testing.
void transfer(FileSystemEntity entity, FileSystem target) {
  if (entity is Directory) {
    target.directory(entity.absolute.path).createSync(recursive: true);
    for (final FileSystemEntity child in entity.listSync()) {
      transfer(child, target);
    }
  } else if (entity is File) {
    target.file(entity.absolute.path).writeAsBytesSync(entity.readAsBytesSync(), flush: true);
  } else {
    throw Exception('Unsupported FileSystemEntity ${entity.runtimeType}');
  }
}

void expectExists(FileSystemEntity entity) {
  expect(entity.existsSync(), isTrue);
}

void expectNotExists(FileSystemEntity entity) {
  expect(entity.existsSync(), isFalse);
}

void addIosProjectFile(Directory directory, {required String Function() projectFileContent}) {
  directory.childDirectory('ios').childDirectory('Runner.xcodeproj').childFile('project.pbxproj')
    ..createSync(recursive: true)
    ..writeAsStringSync(projectFileContent());
}

/// Adds app-level Gradle Groovy build file (build.gradle) to [directory].
///
/// If [kotlinDsl] is true, then build.gradle.kts is created instead of
/// build.gradle. It's the caller's responsibility to make sure that
/// [gradleFileContent] is consistent with the value of the [kotlinDsl] flag.
void addAndroidGradleFile(
  Directory directory, {
  required String Function() gradleFileContent,
  bool kotlinDsl = false,
}) {
  directory
      .childDirectory('android')
      .childDirectory('app')
      .childFile(kotlinDsl ? 'build.gradle.kts' : 'build.gradle')
    ..createSync(recursive: true)
    ..writeAsStringSync(gradleFileContent());
}

void addRootGradleFile(Directory directory, {required String Function() gradleFileContent}) {
  directory.childDirectory('android').childFile('build.gradle')
    ..createSync(recursive: true)
    ..writeAsStringSync(gradleFileContent());
}

void addGradleWrapperFile(Directory directory, String gradleVersion) {
  directory
      .childDirectory('android')
      .childDirectory(gradle_utils.gradleDirectoryName)
      .childDirectory(gradle_utils.gradleWrapperDirectoryName)
      .childFile(gradle_utils.gradleWrapperPropertiesFilename)
    ..createSync(recursive: true)
    ..writeAsStringSync('''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
distributionUrl=https://services.gradle.org/distributions/gradle-$gradleVersion-all.zip
''');
}

FileSystem getFileSystemForPlatform() {
  return MemoryFileSystem(
    style: const LocalPlatform().isWindows ? FileSystemStyle.windows : FileSystemStyle.posix,
  );
}

void addAndroidWithGroup(Directory directory, String id, {bool kotlinDsl = false}) {
  directory.childDirectory('android').childFile(kotlinDsl ? 'build.gradle.kts' : 'build.gradle')
    ..createSync(recursive: true)
    ..writeAsStringSync(gradleFileWithGroupId(id));
}

String get validPubspec => '''
name: hello
flutter:
''';

String get validPubspecWithDependencies => '''
name: hello
flutter:

dependencies:
  plugin_a:
  plugin_b:
''';

/// This is the equivalent to [validPubspecWithDependencies] after it's been
/// passed through [YamlEditor], which explicitly populates the null values
/// even if they were specified implicitly.
String get validPubspecWithDependenciesAndNullValues => '''
name: hello
flutter: null
dependencies:
  plugin_a: null
  plugin_b: null''';

String get invalidPubspec => '''
name: hello
flutter:
  invalid:
''';

String get parseErrorPubspec => '''
name: hello
# Whitespace is important.
flutter:
    something:
  something_else:
''';

String projectFileWithBundleId(String id, {String? qualifier}) {
  return '''
97C147061CF9000F007C117D /* Debug */ = {
  isa = XCBuildConfiguration;
  baseConfigurationReference = 9740EEB21CF90195004384FC /* Debug.xcconfig */;
  buildSettings = {
    PRODUCT_BUNDLE_IDENTIFIER = ${qualifier ?? ''}$id${qualifier ?? ''};
    PRODUCT_NAME = "\$(TARGET_NAME)";
  };
  name = Debug;
};
''';
}

String gradleFileWithApplicationId(String id) {
  return '''
apply plugin: 'com.android.application'
android {
    compileSdk 34

    defaultConfig {
        applicationId '$id'
    }
}
''';
}

String gradleFileWithGroupId(String id) {
  return '''
group '$id'
version '1.0-SNAPSHOT'

apply plugin: 'com.android.library'

android {
    compileSdk 34
}
''';
}

File androidPluginRegistrant(Directory parent) {
  return parent
      .childDirectory('src')
      .childDirectory('main')
      .childDirectory('java')
      .childDirectory('io')
      .childDirectory('flutter')
      .childDirectory('plugins')
      .childFile('GeneratedPluginRegistrant.java');
}

class FakeXcodeProjectInterpreter extends Fake implements XcodeProjectInterpreter {
  FakeXcodeProjectInterpreter({this.version});

  final buildSettingsByBuildContext = <XcodeProjectBuildContext, Map<String, String>>{};
  late XcodeProjectInfo xcodeProjectInfo;

  @override
  Future<Map<String, String>> getBuildSettings(
    XcodeBasedProject xcodeProject, {
    XcodeProjectBuildContext? buildContext,
    Duration timeout = const Duration(minutes: 1),
  }) async {
    if (buildSettingsByBuildContext[buildContext] == null) {
      return <String, String>{};
    }
    return buildSettingsByBuildContext[buildContext]!;
  }

  @override
  Future<XcodeProjectInfo> getInfo(
    XcodeBasedProject xcodeProject, {
    String? projectFilename,
    required Directory buildDirectory,
  }) async {
    return xcodeProjectInfo;
  }

  @override
  bool get isInstalled => true;

  @override
  Version? version;
}
