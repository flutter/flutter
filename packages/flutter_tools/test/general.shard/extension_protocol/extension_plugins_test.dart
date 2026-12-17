// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/build_info.dart' hide BuildMode;
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/targets/common.dart';
import 'package:flutter_tools/src/build_system/targets/dart_plugin_registrant.dart';
import 'package:flutter_tools/src/build_system/targets/extension.dart';
import 'package:flutter_tools/src/commands/assemble.dart';
import 'package:flutter_tools/src/commands/build.dart';
import 'package:flutter_tools/src/compile.dart' show buildModeOptions;
import 'package:flutter_tools/src/dart/package_map.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_device_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/flutter_plugins.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/platform_plugins.dart';
import 'package:flutter_tools/src/plugins.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart' hide Category;
import 'package:flutter_tools_core/flutter_tools_core.dart' as core show Category;
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:package_config/package_config.dart';
import 'package:yaml/yaml.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

final class _PluginCapturingBuildTarget extends BuildTarget {
  const _PluginCapturingBuildTarget(this._pluginsPort)
    : super(
        description: 'Custom package build target.',
        outputDir: '{OUTPUT_DIR}/custom_pkg',
        targetPlatforms: const <String>{'custom-arm64'},
      );

  final SendPort _pluginsPort;

  @override
  String get name => 'custom-pkg';

  @override
  String? get pluginPlatformKey => 'custom_os';

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    _pluginsPort.send(context.plugins);
    return ExtensionBuildResult(executableUri: Uri.parse('file:///tmp/custom_pkg/app'));
  }
}

final class _BuiltInPlatformBuildTarget extends BuildTarget {
  const _BuiltInPlatformBuildTarget()
    : super(
        description: 'Custom Linux build target.',
        outputDir: '{OUTPUT_DIR}/custom_linux',
        targetPlatforms: const <String>{'linux-x64'},
      );

  @override
  String get name => 'custom-linux';

  @override
  String? get pluginPlatformKey => 'linux';

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async =>
      const ExtensionBuildResult();
}

final class _ArtifactAssembleTarget extends AssembleTarget {
  const _ArtifactAssembleTarget()
    : super(description: 'Assemble target with a custom artifact.', targetPlatform: 'fallback');

  @override
  String get name => 'custom_artifact_target';

  @override
  List<ExtensionSource> get inputs => const <ExtensionSource>[
    ExtensionSource.artifact(ExtensionArtifact('custom_sdk')),
  ];

  @override
  Future<void> build(ExtensionAssembleContext context) async {}
}

final class _PluginCapturingBuildService extends BuildService {
  _PluginCapturingBuildService(this._eventsPort);

  final SendPort _eventsPort;

  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[_ArtifactAssembleTarget()];

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[
    _PluginCapturingBuildTarget(_eventsPort),
    const _BuiltInPlatformBuildTarget(),
  ];
}

final class _CustomDeviceService extends DeviceService {
  @override
  Future<List<TargetDevice>> getDevices() async => const <TargetDevice>[
    TargetDevice(
      buildTarget: 'custom-pkg',
      category: core.Category.desktop,
      ephemeral: false,
      id: 'custom-device-1',
      name: 'Custom Device',
      targetPlatform: 'custom-arm64',
    ),
  ];

  @override
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  }) async => true;

  @override
  Future<void> launchApp({
    required String appId,
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
    bool prebuiltApplication = false,
  }) async {}

  @override
  Future<Uri?> getVmServiceUri({required String deviceId}) async => null;

  @override
  Future<void> stopApp({required String deviceId, String? appId}) async {}
}

ExtensionEntryPoint _createPluginCapturingEntryPoint(SendPort eventsPort) {
  return (SendPort sendPort) {
    ToolExtensionEntryPoint.run(
      sendPort,
      <ToolExtensionService>[_PluginCapturingBuildService(eventsPort), _CustomDeviceService()],
      extensionName: 'custom_plugin_extension',
      supportedPlatforms: const <String>{'linux'},
    );
  };
}

final class _TestBuildInfoCommand extends FlutterCommand<FlutterCommandContext> {
  _TestBuildInfoCommand({required super.context}) {
    registerOptionBundle(const BuildModeOptionsBundle());
    registerOptionBundle(const BuildInfoOptionsBundle());
    registerOptionBundle(const DartCompileOptionsBundle());
  }

  @override
  String get description => 'Test command validating build info.';

  @override
  String get name => 'test-build-info';

  @override
  Future<FlutterCommandResult> runCommand() async {
    await getBuildInfo();
    return FlutterCommandResult.success();
  }
}

final class _TrackingExtensionManager extends ExtensionManager {
  _TrackingExtensionManager({
    required super.entryPoints,
    required super.featureFlags,
    required super.toolContext,
  });

  int ensureInitializedCalls = 0;

  @override
  Future<void> ensureInitialized() {
    ensureInitializedCalls += 1;
    return super.ensureInitialized();
  }
}

typedef _CustomPluginProject = ({
  ExtensionBuildManager buildManager,
  List<ExtensionPlugin> expectedCustomPlugins,
  _TrackingExtensionManager extensionManager,
  StreamIterator<Object?> events,
  TestFeatureFlags featureFlags,
  FakeToolContext toolContext,
});

typedef _AssembleHarness = ({
  FakeExtensionArtifactManager artifactManager,
  AssembleCommand command,
  Environment? Function() capturedEnvironment,
  _TrackingExtensionManager extensionManager,
});

Plugin _parsePlugin(
  String name,
  String yaml, {
  Set<String>? appDependencies,
  List<String> dependencies = const <String>[],
  Iterable<String> extraPlatformKeys = const <String>[],
  bool isDevDependency = false,
}) => Plugin.fromYaml(
  name,
  '/pub/$name',
  loadYaml(yaml) as YamlMap,
  null,
  dependencies,
  appDependencies: appDependencies,
  extraPlatformKeys: extraPlatformKeys,
  isDevDependency: isDevDependency,
);

void main() {
  late MemoryFileSystem fileSystem;
  late BufferLogger logger;
  late Artifacts artifacts;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    logger = BufferLogger.test();
    artifacts = Artifacts.test();
  });

  void writePluginPubspec(String name, String body) {
    fileSystem.directory('/$name').childFile('pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
name: $name
$body
environment:
  sdk: ^3.7.0-0
  flutter: ">=3.0.0"
''');
  }

  group('CustomPlatformPlugin and plugin discovery', () {
    test('parses custom platform keys including null pluginClass and C++ qualified names', () {
      final Plugin plugin = _parsePlugin(
        'camera_custom',
        '''
platforms:
  custom_os:
    pluginClass: my_ns::sub_ns::CameraCustomPlugin
    dartPluginClass: CameraCustomDart
    dartFileName: src/camera_custom.dart
    ffiPlugin: true
    customMetadata:
      nestedList:
        - alpha
        - 42
''',
        extraPlatformKeys: const <String>{'custom_os'},
      );

      final PluginPlatform? platform = plugin.platforms['custom_os'];
      expect(platform, isA<CustomPlatformPlugin>());
      final custom = platform! as CustomPlatformPlugin;
      expect(custom.name, 'camera_custom');
      expect(custom.platformKey, 'custom_os');
      expect(custom.dartPluginClass, 'CameraCustomDart');
      expect(custom.dartFileName, 'src/camera_custom.dart');
      expect(custom.hasMethodChannel(), isTrue);
      expect(custom.hasFfi(), isTrue);
      expect(plugin.pluginDartClassPlatforms['custom_os'], (
        dartClass: 'CameraCustomDart',
        dartFileName: 'src/camera_custom.dart',
      ));

      final Plugin nullPlugin = _parsePlugin(
        'dart_only_custom',
        '''
platforms:
  custom_os:
    pluginClass: null
    dartPluginClass: DartOnlyCustom
''',
        extraPlatformKeys: const <String>{'custom_os'},
      );
      final nullCustom = nullPlugin.platforms['custom_os']! as CustomPlatformPlugin;
      expect(nullCustom.hasMethodChannel(), isFalse);
      expect(nullCustom.dartPluginClass, 'DartOnlyCustom');
    });

    test('ignores non-built-in platform entries when extraPlatformKeys is omitted', () {
      final Plugin plugin = _parsePlugin('hybrid_plugin', '''
platforms:
  linux:
    pluginClass: HybridLinuxPlugin
  custom_os:
    pluginClass: HybridCustomPlugin
''');

      expect(plugin.platforms.keys, equals(<String>['linux']));
      expect(plugin.platforms.containsKey('custom_os'), isFalse);
    });

    test('CustomPlatformPlugin rejects non-String pluginClass and empty entries', () {
      expect(
        () => _parsePlugin(
          'bad_plugin',
          '''
platforms:
  custom_os:
    pluginClass: 123
''',
          extraPlatformKeys: const <String>{'custom_os'},
        ),
        throwsToolExit(message: 'Invalid "custom_os" plugin specification'),
      );

      expect(
        () => _parsePlugin(
          'empty_custom',
          '''
platforms:
  custom_os: {}
''',
          extraPlatformKeys: const <String>{'custom_os'},
        ),
        throwsToolExit(message: 'Invalid "custom_os" plugin specification.'),
      );
    });

    test('yamlMapToPlatformConfiguration rejects non-String keys lazily', () {
      expect(
        () => yamlMapToPlatformConfiguration(loadYaml('28: non_string_key') as YamlMap),
        throwsFormatException,
      );

      // Plain Plugin.fromYaml does not eagerly convert or reject built-in platform YAML;
      // conversion fails only lazily when resolved for an extension.
      final Plugin builtInWithNonStringKey = _parsePlugin('non_string_key_linux_plugin', '''
platforms:
  linux:
    pluginClass: ValidPlugin
    28: non_string_key
''');
      expect(builtInWithNonStringKey.platforms['linux'], isNotNull);
      expect(
        () => resolveExtensionPluginsForPlatform(
          <Plugin>[builtInWithNonStringKey],
          'linux',
          fileSystem: fileSystem,
          logger: logger,
        ),
        throwsToolExit(
          message: 'Invalid "linux" plugin specification in "non_string_key_linux_plugin"',
        ),
      );
    });

    test(
      'resolveExtensionPluginsForPlatform returns raw YAML for built-in and custom platforms',
      () {
        final Plugin builtInPlugin = _parsePlugin('url_launcher_linux', '''
platforms:
  android:
    package: io.flutter.plugins.urllauncher
    pluginClass: UrlLauncherAndroidPlugin
  linux:
    pluginClass: UrlLauncherPlugin
    ffiPlugin: false
''');
        final Plugin customPlugin = _parsePlugin(
          'url_launcher_custom',
          '''
platforms:
  custom_os:
    pluginClass: UrlLauncherCustomPlugin
    customMetadata:
      nestedList:
        - alpha
        - 42
''',
          extraPlatformKeys: const <String>{'custom_os'},
        );

        // Built-in android/linux resolution uses raw YAML without inspecting disk.
        expect(
          resolveExtensionPluginsForPlatform(
            <Plugin>[builtInPlugin],
            'android',
            fileSystem: fileSystem,
            logger: logger,
          ).single.configuration,
          equals(const <String, Object?>{
            'package': 'io.flutter.plugins.urllauncher',
            'pluginClass': 'UrlLauncherAndroidPlugin',
          }),
        );
        expect(
          resolveExtensionPluginsForPlatform(
            <Plugin>[builtInPlugin],
            'linux',
            fileSystem: fileSystem,
            logger: logger,
          ).single.configuration,
          equals(const <String, Object?>{'pluginClass': 'UrlLauncherPlugin', 'ffiPlugin': false}),
        );
        expect(
          resolveExtensionPluginsForPlatform(
            <Plugin>[customPlugin],
            'custom_os',
            fileSystem: fileSystem,
            logger: logger,
          ),
          equals(<ExtensionPlugin>[
            ExtensionPlugin(
              name: 'url_launcher_custom',
              path: fileSystem.directory('/pub/url_launcher_custom').absolute.uri,
              configuration: const <String, Object?>{
                'pluginClass': 'UrlLauncherCustomPlugin',
                'customMetadata': <String, Object?>{
                  'nestedList': <Object?>['alpha', 42],
                },
              },
            ),
          ]),
        );
      },
    );

    test('resolveExtensionPluginsForPlatform excludes dev_dependencies when includeDevDependencies is false', () {
      final Plugin prodPlugin = _parsePlugin(
        'url_launcher_custom',
        '''
platforms:
  custom_os:
    pluginClass: UrlLauncherCustomPlugin
''',
        extraPlatformKeys: const <String>{'custom_os'},
      );
      final Plugin devPlugin = _parsePlugin(
        'integration_test',
        '''
platforms:
  custom_os:
    pluginClass: IntegrationTestCustomPlugin
''',
        extraPlatformKeys: const <String>{'custom_os'},
        isDevDependency: true,
      );

      expect(
        resolveExtensionPluginsForPlatform(
          <Plugin>[prodPlugin, devPlugin],
          'custom_os',
          fileSystem: fileSystem,
          logger: logger,
        ).map((ExtensionPlugin p) => p.name),
        unorderedEquals(<String>['url_launcher_custom', 'integration_test']),
      );
      expect(
        resolveExtensionPluginsForPlatform(
          <Plugin>[prodPlugin, devPlugin],
          'custom_os',
          fileSystem: fileSystem,
          includeDevDependencies: false,
          logger: logger,
        ).map((ExtensionPlugin p) => p.name),
        <String>['url_launcher_custom'],
      );
    });

    test('resolves federated custom platform plugins using default_package, implements, and direct-dependency override', () {
      final Plugin appFacing = _parsePlugin(
        'camera',
        '''
platforms:
  custom_os:
    default_package: camera_custom_default
''',
        appDependencies: const <String>{'camera'},
        dependencies: const <String>['camera_custom_default'],
        extraPlatformKeys: const <String>{'custom_os'},
      );
      final Plugin defaultImpl = _parsePlugin(
        'camera_custom_default',
        '''
implements: camera
platforms:
  custom_os:
    pluginClass: CameraCustomDefaultPlugin
    dartPluginClass: CameraCustomDefaultDart
''',
        appDependencies: const <String>{'camera'},
        extraPlatformKeys: const <String>{'custom_os'},
      );
      final Plugin directOverrideImpl = _parsePlugin(
        'camera_custom_override',
        '''
implements: camera
platforms:
  custom_os:
    pluginClass: CameraCustomOverridePlugin
    dartPluginClass: CameraCustomOverrideDart
''',
        appDependencies: const <String>{'camera', 'camera_custom_override'},
        extraPlatformKeys: const <String>{'custom_os'},
      );

      expect(
        resolveExtensionPluginsForPlatform(
          <Plugin>[appFacing, defaultImpl],
          'custom_os',
          fileSystem: fileSystem,
          logger: logger,
        ).map((ExtensionPlugin p) => p.name),
        <String>['camera_custom_default'],
      );
      expect(
        resolveExtensionPluginsForPlatform(
          <Plugin>[appFacing, defaultImpl, directOverrideImpl],
          'custom_os',
          fileSystem: fileSystem,
          logger: logger,
        ).map((ExtensionPlugin p) => p.name),
        <String>['camera_custom_override'],
      );
    });

    test('resolveCustomPluginPlatformKey validates and filters keys', () {
      expect(resolveCustomPluginPlatformKey(const <String, String>{}), isNull);
      expect(
        resolveCustomPluginPlatformKey(const <String, String>{
          kExtensionPluginPlatformKey: 'linux',
        }),
        isNull,
      );
      expect(
        resolveCustomPluginPlatformKey(const <String, String>{
          kExtensionPluginPlatformKey: 'custom_os',
        }),
        'custom_os',
      );
      expect(
        () => resolveCustomPluginPlatformKey(const <String, String>{
          kExtensionPluginPlatformKey: 'bad-key',
        }),
        throwsToolExit(message: 'Invalid "$kExtensionPluginPlatformKey" define "bad-key"'),
      );
    });
  });

  group('Dart plugin registrant for custom platforms', () {
    test('emits empty FLUTTER_CUSTOM_PLATFORM guard before built-in checks when 0 custom Dart plugins exist', () async {
      final Directory projectDir = fileSystem.directory('/project')..createSync(recursive: true);
      final environment = Environment.test(
        fileSystem.currentDirectory,
        projectDir: projectDir,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        fileSystem: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.any(),
        defines: <String, String>{
          kTargetPlatform: 'custom-arm64',
          kExtensionPluginPlatformKey: 'custom_os',
          kTargetFile: projectDir.childDirectory('lib').childFile('main.dart').absolute.path,
        },
        generateDartPluginRegistry: true,
      );

      expect(await const DartPluginRegistrantTarget().canSkip(environment), isFalse);

      writePackageConfigFiles(
        directory: projectDir,
        mainLibName: 'my_app',
        packages: <String, String>{'path_provider_linux': '/path_provider_linux'},
      );
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
dependencies:
  flutter:
    sdk: flutter
  path_provider_linux: 1.0.0
''');
      projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);
      writePluginPubspec('path_provider_linux', '''
flutter:
  plugin:
    implements: path_provider
    platforms:
      linux:
        dartPluginClass: PathProviderLinux''');

      final FlutterProject testProject = FlutterProject.fromDirectoryTest(projectDir, logger);
      await DartPluginRegistrantTarget.test(testProject).build(environment);

      final File generatedMain = projectDir
          .childDirectory('.dart_tool')
          .childDirectory('flutter_build')
          .childFile('dart_plugin_registrant.dart');
      expect(generatedMain, exists);
      final String content = generatedMain.readAsStringSync();
      const guard =
          "if (const String.fromEnvironment('$kFlutterCustomPlatformDartDefine') == 'custom_os') {\n"
          '      return;\n'
          '    }';
      expect(content, contains(guard));
      expect(content.indexOf(guard), lessThan(content.indexOf('if (Platform.isAndroid)')));
      expect(content, contains('path_provider_linux.PathProviderLinux.registerWith();'));
    });

    test('generates FLUTTER_CUSTOM_PLATFORM branch for federated custom Dart plugin', () async {
      final Directory projectDir = fileSystem.directory('/project')..createSync(recursive: true);
      writePackageConfigFiles(
        directory: projectDir,
        mainLibName: 'my_app',
        packages: <String, String>{
          'camera': '/camera',
          'camera_custom_default': '/camera_custom_default',
        },
      );
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
dependencies:
  flutter:
    sdk: flutter
  camera: 1.0.0
''');
      final File mainFile = projectDir.childDirectory('lib').childFile('main.dart')
        ..createSync(recursive: true);

      writePluginPubspec('camera', '''
dependencies:
  camera_custom_default: 1.0.0
flutter:
  plugin:
    platforms:
      custom_os:
        default_package: camera_custom_default''');
      writePluginPubspec('camera_custom_default', '''
flutter:
  plugin:
    implements: camera
    platforms:
      custom_os:
        dartPluginClass: CameraCustomDefaultDart''');

      final FlutterProject testProject = FlutterProject.fromDirectoryTest(projectDir, logger);
      final PackageConfig packageConfig = await loadPackageConfigWithLogging(
        projectDir.childDirectory('.dart_tool').childFile('package_config.json'),
        logger: logger,
      );
      await generateMainDartWithPluginRegistrant(
        testProject,
        packageConfig,
        mainFile,
        customPlatformKey: 'custom_os',
        flutterRoot: '',
        logger: logger,
        templateRenderer: const MustacheTemplateRenderer(),
      );

      final String content = testProject.dartPluginRegistrant.readAsStringSync();
      expect(
        content,
        contains(
          "import 'package:camera_custom_default/camera_custom_default.dart' as camera_custom_default;",
        ),
      );
      expect(
        content,
        contains(
          "if (const String.fromEnvironment('$kFlutterCustomPlatformDartDefine') == 'custom_os') {",
        ),
      );
      expect(content, contains('camera_custom_default.CameraCustomDefaultDart.registerWith();'));
    });
  });

  group('KernelSnapshot and FlutterCommand FLUTTER_CUSTOM_PLATFORM handling', () {
    test(
      'KernelSnapshot strips bare and assigned FLUTTER_CUSTOM_PLATFORM and injects resolved key',
      () async {
        const boundaryKey = '4d2d9609-c662-4571-afde-31410f96caa6';
        writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
        final processManager = FakeProcessManager.empty();
        final environment = Environment.test(
          fileSystem.currentDirectory,
          artifacts: artifacts,
          defines: <String, String>{
            kBuildMode: BuildMode.profile.cliName,
            kTargetPlatform: 'custom-embedder-arm64',
            kExtensionPluginPlatformKey: 'custom_embedder',
            kDartDefines: encodeDartDefines(<String>[
              kFlutterCustomPlatformDartDefine,
              '$kFlutterCustomPlatformDartDefine=stale',
              'OTHER_FLAG=1',
            ]),
          },
          featureFlags: TestFeatureFlags(),
          fileSystem: fileSystem,
          inputs: <String, String>{},
          logger: logger,
          processManager: processManager,
        );
        environment.buildDir.createSync(recursive: true);
        final String build = environment.buildDir.path;
        final String flutterPatchedSdkPath = artifacts.getArtifactPath(
          Artifact.flutterPatchedSdkPath,
          mode: BuildMode.profile,
        );
        processManager.addCommand(
          FakeCommand(
            command: <String>[
              artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
              artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
              '--sdk-root',
              '$flutterPatchedSdkPath/',
              '--target=flutter',
              '--no-print-incremental-dependencies',
              '-DOTHER_FLAG=1',
              '-DFLUTTER_CUSTOM_PLATFORM=custom_embedder',
              ...buildModeOptions(BuildMode.profile, <String>[]),
              '--track-creation-locations',
              '--aot',
              '--tfa',
              '--packages',
              '/.dart_tool/package_config.json',
              '--output-dill',
              '$build/app.dill',
              '--depfile',
              '$build/kernel_snapshot_program.d',
              '--verbosity=error',
              '--recorded-uses=$build/recorded_uses.json',
              'package:my_app/main.dart',
            ],
            stdout: 'result $boundaryKey\n$boundaryKey\n$boundaryKey $build/app.dill 0\n',
            onRun: (_) {
              fileSystem.file('$build/recorded_uses.json').createSync();
            },
          ),
        );

        await const KernelSnapshot().build(environment);

        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test('unknown kTargetPlatform without extension defines throws in KernelSnapshot and DartPluginRegistrantTarget', () async {
      final environment = Environment.test(
        fileSystem.currentDirectory,
        artifacts: artifacts,
        defines: <String, String>{
          kBuildMode: BuildMode.debug.cliName,
          kTargetPlatform: 'linux-x46',
        },
        featureFlags: TestFeatureFlags(),
        fileSystem: fileSystem,
        inputs: <String, String>{},
        logger: logger,
        processManager: FakeProcessManager.empty(),
        generateDartPluginRegistry: true,
      );

      final Matcher throwsUnsupportedPlatform = throwsA(
        isA<Exception>().having(
          (Exception e) => e.toString(),
          'toString',
          contains('Unsupported platform name "linux-x46"'),
        ),
      );
      await expectLater(() => const KernelSnapshot().build(environment), throwsUnsupportedPlatform);
      await expectLater(
        () => const DartPluginRegistrantTarget().canSkip(environment),
        throwsUnsupportedPlatform,
      );
    });

    test(
      'FlutterCommand reserves FLUTTER_CUSTOM_PLATFORM against user --dart-define overrides',
      () async {
        final Directory projectDir = fileSystem.directory('/project')..createSync(recursive: true);
        fileSystem.currentDirectory = projectDir;
        fileSystem.directory('/flutter').createSync(recursive: true);
        projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
environment:
  sdk: ^3.7.0-0
flutter:
  uses-material-design: false
''');
        writePackageConfigFiles(directory: projectDir, mainLibName: 'my_app');

        final command = _TestBuildInfoCommand(
          context: TestFlutterCommandContext(
            toolContext: FakeToolContext(
              cache: FakeCache(fileSystem: fileSystem, flutterRoot: '/flutter'),
              fs: fileSystem,
              logger: logger,
              signals: FakeSignals(),
            ),
          ),
        );
        await expectLater(
          () => createTestCommandRunner(command).run(<String>[
            'test-build-info',
            '--dart-define=$kFlutterCustomPlatformDartDefine=custom_os',
          ]),
          throwsToolExit(message: kFlutterCustomPlatformDartDefine),
        );
      },
    );
  });

  group('ExtensionBuildManager and AssembleCommand integration', () {
    _CustomPluginProject setUpCustomPluginProject({bool isToolExtensionsEnabled = true}) {
      final Directory projectDir = fileSystem.directory('/project')..createSync(recursive: true);
      fileSystem.directory('/flutter').createSync(recursive: true);
      fileSystem.currentDirectory = projectDir;
      writePackageConfigFiles(
        directory: projectDir,
        mainLibName: 'my_app',
        devDependencies: const <String>['integration_test_custom'],
        packages: const <String, String>{
          'camera_custom': '/camera_custom',
          'integration_test_custom': '/integration_test_custom',
          'url_launcher_linux': '/url_launcher_linux',
        },
      );
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
dependencies:
  flutter:
    sdk: flutter
  camera_custom: 1.0.0
  url_launcher_linux: 1.0.0
dev_dependencies:
  integration_test_custom: 1.0.0
''');
      projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);
      writePluginPubspec('camera_custom', '''
flutter:
  plugin:
    platforms:
      custom_os:
        pluginClass: CameraCustomPlugin
        archivePath: pkg/camera.pkg''');
      writePluginPubspec('integration_test_custom', '''
flutter:
  plugin:
    platforms:
      custom_os:
        pluginClass: IntegrationTestCustomPlugin''');
      writePluginPubspec('url_launcher_linux', '''
flutter:
  plugin:
    platforms:
      linux:
        pluginClass: UrlLauncherPlugin''');

      final expectedCustomPlugins = <ExtensionPlugin>[
        ExtensionPlugin(
          name: 'camera_custom',
          path: fileSystem.directory('/camera_custom').uri,
          configuration: const <String, Object?>{
            'pluginClass': 'CameraCustomPlugin',
            'archivePath': 'pkg/camera.pkg',
          },
        ),
      ];

      final eventsPort = ReceivePort();
      addTearDown(eventsPort.close);
      final events = StreamIterator<Object?>(eventsPort);
      addTearDown(events.cancel);
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: isToolExtensionsEnabled);
      final toolContext = FakeToolContext(
        cache: FakeCache(fileSystem: fileSystem, flutterRoot: '/flutter'),
        fs: fileSystem,
        logger: logger,
        signals: FakeSignals(),
      );
      final extensionManager = _TrackingExtensionManager(
        entryPoints: <ExtensionEntryPoint>[_createPluginCapturingEntryPoint(eventsPort.sendPort)],
        featureFlags: featureFlags,
        toolContext: toolContext,
      );
      addTearDown(extensionManager.dispose);
      final buildManager = ExtensionBuildManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        logger: logger,
      );

      return (
        buildManager: buildManager,
        expectedCustomPlugins: expectedCustomPlugins,
        extensionManager: extensionManager,
        events: events,
        featureFlags: featureFlags,
        toolContext: toolContext,
      );
    }

    _AssembleHarness createAssembleHarness({
      bool isLinuxEnabled = false,
      bool isToolExtensionsEnabled = true,
    }) {
      final _CustomPluginProject project = setUpCustomPluginProject(
        isToolExtensionsEnabled: isToolExtensionsEnabled,
      );
      final artifactManager = FakeExtensionArtifactManager();
      Environment? capturedEnv;
      final command = AssembleCommand(
        context: TestAssembleCommandContext(
          buildSystem: TestBuildSystem.all(BuildResult(success: true), (Target _, Environment env) {
            capturedEnv = env;
          }),
          extensionArtifactManager: artifactManager,
          extensionBuildManager: project.buildManager,
          featureFlags: TestFeatureFlags(
            isLinuxEnabled: isLinuxEnabled,
            isToolExtensionsEnabled: isToolExtensionsEnabled,
          ),
          toolContext: project.toolContext,
        ),
      );
      return (
        artifactManager: artifactManager,
        command: command,
        capturedEnvironment: () => capturedEnv,
        extensionManager: project.extensionManager,
      );
    }

    Future<void> runAssemble(
      AssembleCommand command,
      List<String> defines, {
      String target = 'copy_assets',
    }) => createTestCommandRunner(command).run(<String>[
      'assemble',
      '--output=/project/build/out',
      ...defines,
      '-dBuildMode=debug',
      target,
    ]);

    test('ExtensionBuildSubCommand forwards resolved custom plugins including dev_dependencies in debug', () async {
      final _CustomPluginProject setup = setUpCustomPluginProject();
      final List<ExtensionBuildTarget> targets = await setup.buildManager.getBuildTargets();
      final ExtensionBuildTarget customPkgTarget = targets.singleWhere(
        (ExtensionBuildTarget target) => target.name == 'custom-pkg',
      );

      final subCommand = ExtensionBuildSubCommand(
        context: TestBuildCommandContext(
          extensionBuildManager: setup.buildManager,
          toolContext: setup.toolContext,
        ),
        target: customPkgTarget,
        verboseHelp: false,
      );
      await createTestCommandRunner(
        subCommand,
        null,
        setup.toolContext,
        setup.featureFlags,
      ).run(<String>['custom-pkg', '--debug', '--no-pub']);
      expect(await setup.events.moveNext(), isTrue);
      expect(
        setup.events.current,
        equals(<ExtensionPlugin>[
          ...setup.expectedCustomPlugins,
          ExtensionPlugin(
            name: 'integration_test_custom',
            path: fileSystem.directory('/integration_test_custom').uri,
            configuration: const <String, Object?>{'pluginClass': 'IntegrationTestCustomPlugin'},
          ),
        ]),
      );
    });

    test('ExtensionBackedDevice.startApp forwards resolved custom plugins and strips dev_dependencies in release', () async {
      final _CustomPluginProject setup = setUpCustomPluginProject();
      final discovery = ExtensionDevices(
        extensionArtifactManager: FakeExtensionArtifactManager(),
        extensionBuildManager: setup.buildManager,
        extensionManager: setup.extensionManager,
        fileSystem: fileSystem,
        logger: logger,
      );
      addTearDown(discovery.dispose);
      final List<Device> devices = await discovery.devices();
      final LaunchResult launchResult = await devices.single.startApp(
        ExtensionBackedApplicationPackage(id: 'my_app'),
        mainPath: 'lib/main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );
      expect(launchResult.started, isTrue);
      expect(await setup.events.moveNext(), isTrue);
      expect(setup.events.current, equals(setup.expectedCustomPlugins));
    });

    test(
      'AssembleCommand avoids spawning extension isolates when ExtensionBuildTarget is omitted',
      () async {
        final _AssembleHarness harness = createAssembleHarness();
        await runAssemble(harness.command, <String>[
          '-dTargetPlatform=custom-arm64',
          '-d$kExtensionPluginPlatformKey=custom_os',
        ]);

        expect(harness.extensionManager.ensureInitializedCalls, 0);
        expect(harness.capturedEnvironment()!.defines[kExtensionPluginPlatformKey], 'custom_os');
        expect(await harness.command.requiredArtifacts, isEmpty);
        expect(harness.extensionManager.ensureInitializedCalls, 0);
      },
    );

    test('AssembleCommand resolves targetPlatform and pluginPlatformKey from ExtensionBuildTarget over blank CLI defines', () async {
      final _AssembleHarness harness = createAssembleHarness();
      await runAssemble(harness.command, <String>[
        '-dTargetPlatform=',
        '-d$kExtensionPluginPlatformKey=   ',
        '-d$kExtensionBuildTarget=custom-pkg',
      ]);

      expect(harness.capturedEnvironment()!.defines[kTargetPlatform], 'custom-arm64');
      expect(harness.capturedEnvironment()!.defines[kExtensionPluginPlatformKey], 'custom_os');

      final _AssembleHarness artifactHarness = createAssembleHarness();
      await runAssemble(artifactHarness.command, <String>[
        '-d$kExtensionBuildTarget=custom-pkg',
      ], target: 'custom_artifact_target');
      expect(
        artifactHarness.artifactManager.requestedTargetPlatforms,
        equals(const <String>{'custom-arm64'}),
      );
    });

    test('AssembleCommand populates requiredArtifacts and analytics from built-in ExtensionBuildTarget platform', () async {
      final _AssembleHarness linuxHarness = createAssembleHarness(isLinuxEnabled: true);
      await runAssemble(linuxHarness.command, <String>['-d$kExtensionBuildTarget=custom-linux']);

      expect(await linuxHarness.command.requiredArtifacts, <DevelopmentArtifact>{
        DevelopmentArtifact.linux,
      });
      expect(
        (await linuxHarness.command.unifiedAnalyticsUsageValues('assemble'))
            .eventData['buildBundleTargetPlatform'],
        'linux-x64',
      );
      expect(linuxHarness.extensionManager.ensureInitializedCalls, 1);
    });

    test(
      'AssembleCommand preserves explicit CLI targetPlatform and pluginPlatformKey overrides',
      () async {
        final _AssembleHarness harness = createAssembleHarness();
        await runAssemble(harness.command, <String>[
          '-dTargetPlatform=custom-override-arm64',
          '-d$kExtensionBuildTarget=custom-pkg',
          '-d$kExtensionPluginPlatformKey=override_os',
        ]);

        expect(harness.capturedEnvironment()!.defines[kTargetPlatform], 'custom-override-arm64');
        expect(harness.capturedEnvironment()!.defines[kExtensionPluginPlatformKey], 'override_os');
      },
    );

    test('AssembleCommand rejects unknown ExtensionBuildTarget', () async {
      await expectLater(
        () => runAssemble(createAssembleHarness().command, <String>[
          '-d$kExtensionBuildTarget=does-not-exist',
        ]),
        throwsToolExit(message: 'Unknown extension build target "does-not-exist"'),
      );
    });

    test(
      'AssembleCommand rejects invalid ExtensionPluginPlatformKey on non-kernel targets',
      () async {
        await expectLater(
          () => runAssemble(createAssembleHarness().command, <String>[
            '-dTargetPlatform=typo',
            '-d$kExtensionPluginPlatformKey=bad-key',
          ]),
          throwsToolExit(message: 'Invalid "$kExtensionPluginPlatformKey" define "bad-key"'),
        );
      },
    );

    test('AssembleCommand rejects ExtensionBuildTarget and ExtensionPluginPlatformKey when tool extensions are disabled', () async {
      final disabledCases = <List<String>>[
        <String>['-d$kExtensionBuildTarget=custom-pkg'],
        <String>['-dTargetPlatform=custom-arm64', '-d$kExtensionPluginPlatformKey=custom_os'],
      ];
      for (final extraDefines in disabledCases) {
        final _AssembleHarness harness = createAssembleHarness(isToolExtensionsEnabled: false);
        await expectLater(
          () => runAssemble(harness.command, extraDefines),
          throwsToolExit(message: 'require the tool extensions feature to be enabled'),
        );
        expect(harness.extensionManager.ensureInitializedCalls, 0);
      }
    });
  });
}
