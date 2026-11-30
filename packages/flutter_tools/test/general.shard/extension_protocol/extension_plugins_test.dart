// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:args/command_runner.dart';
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
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_plugins.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/platform_plugins.dart';
import 'package:flutter_tools/src/plugins.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart' hide Category;
import 'package:flutter_tools_core/flutter_tools_core.dart' as core show Category;
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:yaml/yaml.dart';

import '../../src/common.dart';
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
        targetPlatform: 'custom-arm64',
      );

  final SendPort _pluginsPort;

  @override
  String get name => 'custom-pkg';

  @override
  String? get pluginPlatformKey => 'custom_os';

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    _pluginsPort.send(context.plugins);
    return ExtensionBuildResult(
      success: true,
      executableUri: Uri.parse('file:///tmp/custom_pkg/app'),
    );
  }
}

final class _CustomAssembleTarget extends AssembleTarget {
  const _CustomAssembleTarget(this._eventsPort)
    : super(description: 'Custom assemble target.', targetPlatform: 'custom-arm64');

  final SendPort _eventsPort;

  @override
  String get name => 'custom-assemble';

  @override
  Future<ExtensionBuildResult> build(ExtensionAssembleContext context) async {
    _eventsPort.send(<String, Object?>{
      'buildDir': context.buildDir.toString(),
      'buildMode': context.buildMode.cliName,
      'outputDir': context.outputDir.toString(),
    });
    return const ExtensionBuildResult(success: true);
  }
}

final class _PluginCapturingBuildService extends BuildService {
  _PluginCapturingBuildService(this._eventsPort);

  final SendPort _eventsPort;

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[_PluginCapturingBuildTarget(_eventsPort)];

  @override
  List<AssembleTarget> get assembleTargets => <AssembleTarget>[_CustomAssembleTarget(_eventsPort)];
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
  Future<bool> launchApp({
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
  }) async => true;

  @override
  Future<Uri?> getVmServiceUri({required String deviceId}) async => null;

  @override
  Future<bool> stopApp({required String deviceId}) async => true;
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

final class _TestBuildInfoCommand extends FlutterCommand {
  _TestBuildInfoCommand({required super.toolContext}) {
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
    required super.hostPlatform,
    required super.logger,
  });

  int ensureInitializedCalls = 0;

  @override
  Future<void> ensureInitialized() {
    ensureInitializedCalls += 1;
    return super.ensureInitialized();
  }
}

void main() {
  late MemoryFileSystem fileSystem;
  late BufferLogger logger;
  late Artifacts artifacts;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    logger = BufferLogger.test();
    artifacts = Artifacts.test();
  });

  group('CustomPlatformPlugin and plugin discovery', () {
    test(
      'parses custom platform keys including null pluginClass, none, and C++ qualified names',
      () {
        final plugin = Plugin.fromYaml(
          'camera_custom',
          '/pub/camera_custom',
          loadYaml('''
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
''') as YamlMap,
          null,
          const <String>[],
          extraPlatformKeys: const <String>{'custom_os'},
          isDevDependency: false,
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
        expect(
          plugin.rawPlatformConfigurations['custom_os'],
          equals(const <String, Object?>{
            'pluginClass': 'my_ns::sub_ns::CameraCustomPlugin',
            'dartPluginClass': 'CameraCustomDart',
            'dartFileName': 'src/camera_custom.dart',
            'ffiPlugin': true,
            'customMetadata': <String, Object?>{
              'nestedList': <Object?>['alpha', 42],
            },
          }),
        );

        final nullPluginClassPlugin = Plugin.fromYaml(
          'dart_only_custom',
          '/pub/dart_only_custom',
          loadYaml('''
platforms:
  custom_os:
    pluginClass: null
    dartPluginClass: DartOnlyCustom
''') as YamlMap,
          null,
          const <String>[],
          extraPlatformKeys: const <String>{'custom_os'},
          isDevDependency: false,
        );
        final nullCustom = nullPluginClassPlugin.platforms['custom_os']! as CustomPlatformPlugin;
        expect(nullCustom.hasMethodChannel(), isFalse);
        expect(nullCustom.dartPluginClass, 'DartOnlyCustom');

        final nonePluginClassPlugin = Plugin.fromYaml(
          'none_custom',
          '/pub/none_custom',
          loadYaml('''
platforms:
  custom_os:
    pluginClass: none
    dartPluginClass: NoneCustom
''') as YamlMap,
          null,
          const <String>[],
          extraPlatformKeys: const <String>{'custom_os'},
          isDevDependency: false,
        );
        final noneCustom = nonePluginClassPlugin.platforms['custom_os']! as CustomPlatformPlugin;
        expect(noneCustom.dartPluginClass, 'NoneCustom');
      },
    );

    test('ignores non-built-in platform entries when extraPlatformKeys is omitted', () {
      final plugin = Plugin.fromYaml(
        'hybrid_plugin',
        '/pub/hybrid_plugin',
        loadYaml('''
platforms:
  linux:
    pluginClass: HybridLinuxPlugin
  custom_os:
    pluginClass: HybridCustomPlugin
''') as YamlMap,
        null,
        const <String>[],
        isDevDependency: false,
      );

      expect(plugin.platforms.keys, equals(<String>['linux']));
      expect(plugin.platforms.containsKey('custom_os'), isFalse);
    });

    test('rejects malformed pluginClass values, empty entries, and invalid platform keys', () {
      const invalidPluginClasses = <Object?>[
        '::Foo',
        'Foo::',
        'Foo:::Bar',
        'Foo::123',
        'Foo Bar',
        '123',
        '',
        'a.b::c',
        123,
      ];
      for (final badClass in invalidPluginClasses) {
        final String yamlValue = switch (badClass) {
          final String s => "'$s'",
          final Object? other => '$other',
        };
        expect(
          () => Plugin.fromYaml(
            'bad_plugin',
            '/pub/bad_plugin',
            loadYaml('''
platforms:
  custom_os:
    pluginClass: $yamlValue
''') as YamlMap,
            null,
            const <String>[],
            extraPlatformKeys: const <String>{'custom_os'},
            isDevDependency: false,
          ),
          throwsToolExit(message: 'Invalid "custom_os" plugin specification'),
          reason: 'Expected pluginClass=$badClass to be rejected.',
        );
      }

      expect(
        () => Plugin.fromYaml(
          'empty_custom',
          '/pub/empty_custom',
          loadYaml('''
platforms:
  custom_os: {}
''') as YamlMap,
          null,
          const <String>[],
          extraPlatformKeys: const <String>{'custom_os'},
          isDevDependency: false,
        ),
        throwsToolExit(message: 'Invalid "custom_os" plugin specification.'),
      );

      expect(
        () => Plugin.fromYaml(
          'bad_key_plugin',
          '/pub/bad_key_plugin',
          loadYaml('''
platforms:
  bad-hyphen-key:
    pluginClass: ValidPlugin
''') as YamlMap,
          null,
          const <String>[],
          extraPlatformKeys: const <String>{'bad-hyphen-key'},
          isDevDependency: false,
        ),
        throwsToolExit(message: 'Invalid "bad-hyphen-key" plugin specification.'),
      );
    });

    test('resolveExtensionPluginsForPlatform returns consistent raw YAML for both built-in and custom keys and filters dev dependencies', () {
      // Parse built-in platform WITHOUT passing extraPlatformKeys.
      final builtInPlugin = Plugin.fromYaml(
        'url_launcher_linux',
        '/pub/url_launcher_linux',
        loadYaml('''
platforms:
  android:
    package: io.flutter.plugins.urllauncher
    pluginClass: UrlLauncherAndroidPlugin
  linux:
    pluginClass: UrlLauncherPlugin
    ffiPlugin: false
''') as YamlMap,
        null,
        const <String>[],
        isDevDependency: false,
      );
      expect(
        builtInPlugin.rawPlatformConfigurations['linux'],
        equals(const <String, Object?>{'pluginClass': 'UrlLauncherPlugin', 'ffiPlugin': false}),
      );
      expect(
        builtInPlugin.rawPlatformConfigurations['android'],
        equals(const <String, Object?>{
          'package': 'io.flutter.plugins.urllauncher',
          'pluginClass': 'UrlLauncherAndroidPlugin',
        }),
      );

      final devPlugin = Plugin.fromYaml(
        'integration_test',
        '/pub/integration_test',
        loadYaml('''
platforms:
  linux:
    pluginClass: IntegrationTestPlugin
  custom_os:
    pluginClass: IntegrationTestCustomPlugin
''') as YamlMap,
        null,
        const <String>[],
        extraPlatformKeys: const <String>{'custom_os'},
        isDevDependency: true,
      );

      final customProdPlugin = Plugin.fromYaml(
        'url_launcher_custom',
        '/pub/url_launcher_custom',
        loadYaml('''
platforms:
  custom_os:
    pluginClass: UrlLauncherCustomPlugin
    extraFlag: true
''') as YamlMap,
        null,
        const <String>[],
        extraPlatformKeys: const <String>{'custom_os'},
        isDevDependency: false,
      );

      // Built-in linux resolution returns raw pubspec YAML keys (not PluginPlatform.toMap()).
      final List<ExtensionPlugin> linuxReleasePlugins = resolveExtensionPluginsForPlatform(
        <Plugin>[builtInPlugin, devPlugin],
        'linux',
        fileSystem: fileSystem,
        includeDevDependencies: false,
        logger: logger,
      );
      expect(
        linuxReleasePlugins,
        equals(<ExtensionPlugin>[
          ExtensionPlugin(
            name: 'url_launcher_linux',
            path: fileSystem.directory('/pub/url_launcher_linux').absolute.uri,
            configuration: const <String, Object?>{
              'pluginClass': 'UrlLauncherPlugin',
              'ffiPlugin': false,
            },
          ),
        ]),
      );

      // Built-in android resolution also uses raw YAML without inspecting disk for Java/Kotlin files.
      final List<ExtensionPlugin> androidPlugins = resolveExtensionPluginsForPlatform(
        <Plugin>[builtInPlugin],
        'android',
        fileSystem: fileSystem,
        logger: logger,
      );
      expect(
        androidPlugins.single.configuration,
        equals(const <String, Object?>{
          'package': 'io.flutter.plugins.urllauncher',
          'pluginClass': 'UrlLauncherAndroidPlugin',
        }),
      );

      // Custom platform resolution returns matching raw YAML and filters dev dependencies in release.
      final List<ExtensionPlugin> customDebugPlugins = resolveExtensionPluginsForPlatform(
        <Plugin>[customProdPlugin, devPlugin],
        'custom_os',
        fileSystem: fileSystem,
        logger: logger,
      );
      expect(customDebugPlugins, hasLength(2));

      final List<ExtensionPlugin> customReleasePlugins = resolveExtensionPluginsForPlatform(
        <Plugin>[customProdPlugin, devPlugin],
        'custom_os',
        fileSystem: fileSystem,
        includeDevDependencies: false,
        logger: logger,
      );
      expect(
        customReleasePlugins,
        equals(<ExtensionPlugin>[
          ExtensionPlugin(
            name: 'url_launcher_custom',
            path: fileSystem.directory('/pub/url_launcher_custom').absolute.uri,
            configuration: const <String, Object?>{
              'pluginClass': 'UrlLauncherCustomPlugin',
              'extraFlag': true,
            },
          ),
        ]),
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
      fileSystem.directory('/path_provider_linux').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: path_provider_linux
flutter:
  plugin:
    implements: path_provider
    platforms:
      linux:
        dartPluginClass: PathProviderLinux
environment:
  sdk: ^3.7.0-0
  flutter: ">=1.20.0"
''');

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

    test('deduplicates identical imports and disambiguates colliding dartFileName import aliases', () async {
      final Directory projectDir = fileSystem.directory('/project')..createSync(recursive: true);
      writePackageConfigFiles(
        directory: projectDir,
        mainLibName: 'my_app',
        packages: <String, String>{
          'multi_file_plugin': '/multi_file_plugin',
          'multi_file_plugin_custom_os': '/multi_file_plugin_custom_os',
          'shared_file_plugin': '/shared_file_plugin',
        },
      );
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
dependencies:
  flutter:
    sdk: flutter
  multi_file_plugin: 1.0.0
  multi_file_plugin_custom_os: 1.0.0
  shared_file_plugin: 1.0.0
''');
      final File mainFile = projectDir.childDirectory('lib').childFile('main.dart')
        ..createSync(recursive: true);

      // Single package with DIFFERENT dartFileNames for linux vs custom_os.
      fileSystem.directory('/multi_file_plugin').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: multi_file_plugin
flutter:
  plugin:
    platforms:
      linux:
        dartPluginClass: MultiFileLinux
        dartFileName: src/linux_impl.dart
      custom_os:
        dartPluginClass: MultiFileCustom
        dartFileName: src/custom_impl.dart
environment:
  sdk: ^3.7.0-0
  flutter: ">=3.0.0"
''');
      // Another package literally named `multi_file_plugin_custom_os` to test collision avoidance.
      fileSystem.directory('/multi_file_plugin_custom_os').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: multi_file_plugin_custom_os
flutter:
  plugin:
    platforms:
      custom_os:
        dartPluginClass: CollidingPackageCustom
environment:
  sdk: ^3.7.0-0
  flutter: ">=3.0.0"
''');
      // Single package with SAME dartFileName for linux and custom_os.
      fileSystem.directory('/shared_file_plugin').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: shared_file_plugin
flutter:
  plugin:
    platforms:
      linux:
        dartPluginClass: SharedFileLinux
      custom_os:
        dartPluginClass: SharedFileCustom
environment:
  sdk: ^3.7.0-0
  flutter: ">=3.0.0"
''');

      final FlutterProject testProject = FlutterProject.fromDirectoryTest(projectDir, logger);
      await generateMainDartWithPluginRegistrant(
        testProject,
        await loadPackageConfigWithLogging(
          projectDir.childDirectory('.dart_tool').childFile('package_config.json'),
          logger: logger,
        ),
        mainFile,
        extraPlatformKeys: const <String>{'custom_os'},
        flutterRoot: '',
        logger: logger,
        templateRenderer: const MustacheTemplateRenderer(),
      );

      final String content = testProject.dartPluginRegistrant.readAsStringSync();
      // Same (package, dartFileName) is imported only once.
      expect(
        "import 'package:shared_file_plugin/shared_file_plugin.dart' as shared_file_plugin;"
            .allMatches(content)
            .length,
        1,
      );
      expect(content, contains('shared_file_plugin.SharedFileLinux.registerWith();'));
      expect(content, contains('shared_file_plugin.SharedFileCustom.registerWith();'));

      // Different dartFileNames for multi_file_plugin get distinct aliases without colliding
      // with the real `multi_file_plugin_custom_os` package.
      expect(
        content,
        contains("import 'package:multi_file_plugin/src/linux_impl.dart' as multi_file_plugin;"),
      );
      expect(
        content,
        contains(
          "import 'package:multi_file_plugin/src/custom_impl.dart' as multi_file_plugin_custom_os_1;",
        ),
      );
      expect(
        content,
        contains(
          "import 'package:multi_file_plugin_custom_os/multi_file_plugin_custom_os.dart' as multi_file_plugin_custom_os;",
        ),
      );
      expect(content, contains('multi_file_plugin.MultiFileLinux.registerWith();'));
      expect(content, contains('multi_file_plugin_custom_os_1.MultiFileCustom.registerWith();'));
      expect(
        content,
        contains('multi_file_plugin_custom_os.CollidingPackageCustom.registerWith();'),
      );
    });
  });

  group('KernelSnapshot and FlutterCommand FLUTTER_CUSTOM_PLATFORM handling', () {
    test('KernelSnapshot injects FLUTTER_CUSTOM_PLATFORM and omits --target-os for custom kTargetPlatform', () async {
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
    });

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

        final cache = FakeCache(fileSystem: fileSystem, flutterRoot: '/flutter');
        final command = _TestBuildInfoCommand(
          toolContext: FakeToolContext(
            cache: cache,
            fs: fileSystem,
            logger: logger,
            signals: FakeSignals(),
          ),
        );
        final CommandRunner<void> runner = createTestCommandRunner(command);
        await expectLater(
          () => runner.run(<String>[
            'test-build-info',
            '--dart-define=$kFlutterCustomPlatformDartDefine=custom_os',
          ]),
          throwsToolExit(message: kFlutterCustomPlatformDartDefine),
        );
      },
    );
  });

  group('ExtensionBuildManager and AssembleCommand integration', () {
    ({
      ExtensionBuildManager buildManager,
      List<ExtensionPlugin> expectedCustomPlugins,
      _TrackingExtensionManager extensionManager,
      FeatureFlags featureFlags,
      StreamIterator<Object?> events,
      Directory projectDir,
      FlutterProjectFactory projectFactory,
    })
    setUpCustomPluginProject({bool isToolExtensionsEnabled = true}) {
      final Directory projectDir = fileSystem.directory('/project')..createSync(recursive: true);
      fileSystem.directory('/flutter').createSync(recursive: true);
      fileSystem.currentDirectory = projectDir;
      writePackageConfigFiles(
        directory: projectDir,
        mainLibName: 'my_app',
        packages: <String, String>{
          'camera_custom': '/camera_custom',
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
''');
      projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);
      fileSystem.directory('/camera_custom').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: camera_custom
flutter:
  plugin:
    platforms:
      custom_os:
        pluginClass: CameraCustomPlugin
        archivePath: pkg/camera.pkg
environment:
  sdk: ^3.7.0-0
  flutter: ">=1.20.0"
''');
      fileSystem.directory('/url_launcher_linux').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: url_launcher_linux
flutter:
  plugin:
    platforms:
      linux:
        pluginClass: UrlLauncherPlugin
environment:
  sdk: ^3.7.0-0
  flutter: ">=1.20.0"
''');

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
      final extensionManager = _TrackingExtensionManager(
        entryPoints: <ExtensionEntryPoint>[_createPluginCapturingEntryPoint(eventsPort.sendPort)],
        featureFlags: featureFlags,
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
      );
      addTearDown(extensionManager.dispose);
      final buildManager = ExtensionBuildManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        logger: logger,
      );
      final projectFactory = FlutterProjectFactory(
        config: FakeConfig(),
        fileSystem: fileSystem,
        logger: logger,
      );

      return (
        buildManager: buildManager,
        expectedCustomPlugins: expectedCustomPlugins,
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        events: events,
        projectDir: projectDir,
        projectFactory: projectFactory,
      );
    }

    test('resolveExtensionBuildTargetPlugins and ExtensionBuildManager.build forward filtered plugins, strip dev_dependencies in release, and assemble does not send plugins', () async {
      final (
        :ExtensionBuildManager buildManager,
        :List<ExtensionPlugin> expectedCustomPlugins,
        extensionManager: _,
        featureFlags: _,
        :StreamIterator<Object?> events,
        :Directory projectDir,
        :FlutterProjectFactory projectFactory,
      ) = setUpCustomPluginProject();

      fileSystem.directory('/integration_test_custom').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: integration_test_custom
flutter:
  plugin:
    platforms:
      custom_os:
        pluginClass: IntegrationTestCustomPlugin
environment:
  sdk: ^3.7.0-0
  flutter: ">=1.20.0"
''');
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
      writePackageConfigFiles(
        directory: projectDir,
        mainLibName: 'my_app',
        devDependencies: <String>['integration_test_custom'],
        packages: <String, String>{
          'camera_custom': '/camera_custom',
          'integration_test_custom': '/integration_test_custom',
          'url_launcher_linux': '/url_launcher_linux',
        },
      );

      final List<ExtensionBuildTarget> targets = await buildManager.getBuildTargets();
      final ExtensionBuildTarget customPkgTarget = targets.singleWhere(
        (ExtensionBuildTarget target) => target.name == 'custom-pkg',
      );
      final FlutterProject project = projectFactory.fromDirectory(projectDir);

      final List<ExtensionPlugin> debugPlugins = await resolveExtensionBuildTargetPlugins(
        logger: logger,
        project: project,
        releaseMode: false,
        target: customPkgTarget,
      );
      final ExtensionBuildResult debugResult = await buildManager.build(
        buildMode: BuildMode.debug,
        flutterRoot: fileSystem.directory('/flutter').uri,
        mainPath: 'lib/main.dart',
        outputDir: fileSystem.directory('/project/build/custom_pkg').uri,
        plugins: debugPlugins,
        projectRoot: projectDir.uri,
        resolvedArtifacts: const <String, String>{},
        targetName: 'custom-pkg',
      );
      expect(debugResult.success, isTrue);
      expect(await events.moveNext(), isTrue);
      expect(
        events.current,
        equals(<ExtensionPlugin>[
          ...expectedCustomPlugins,
          ExtensionPlugin(
            name: 'integration_test_custom',
            path: fileSystem.directory('/integration_test_custom').uri,
            configuration: const <String, Object?>{'pluginClass': 'IntegrationTestCustomPlugin'},
          ),
        ]),
      );

      final List<ExtensionPlugin> releasePlugins = await resolveExtensionBuildTargetPlugins(
        logger: logger,
        project: project,
        releaseMode: true,
        target: customPkgTarget,
      );
      final ExtensionBuildResult releaseResult = await buildManager.build(
        buildMode: BuildMode.release,
        flutterRoot: fileSystem.directory('/flutter').uri,
        mainPath: 'lib/main.dart',
        outputDir: fileSystem.directory('/project/build/custom_pkg').uri,
        plugins: releasePlugins,
        projectRoot: projectDir.uri,
        resolvedArtifacts: const <String, String>{},
        targetName: 'custom-pkg',
      );
      expect(releaseResult.success, isTrue);
      expect(await events.moveNext(), isTrue);
      expect(events.current, equals(expectedCustomPlugins));

      // AssembleTarget RPC succeeds without receiving `plugins` (BuildService rejects `plugins` on assemble).
      final ExtensionBuildResult assembleResult = await buildManager.assemble(
        buildDir: fileSystem.directory('/project/.dart_tool/flutter_build').uri,
        buildMode: BuildMode.debug,
        flutterRoot: fileSystem.directory('/flutter').uri,
        mainPath: 'lib/main.dart',
        outputDir: fileSystem.directory('/project/build/custom_pkg').uri,
        projectRoot: projectDir.uri,
        resolvedArtifacts: const <String, String>{},
        targetName: 'custom-assemble',
      );
      expect(assembleResult.success, isTrue);
      expect(await events.moveNext(), isTrue);
      expect(
        events.current,
        equals(<String, Object?>{
          'buildDir': 'file:///project/.dart_tool/flutter_build/',
          'buildMode': 'debug',
          'outputDir': 'file:///project/build/custom_pkg/',
        }),
      );
    });

    test('ExtensionBuildSubCommand and ExtensionBackedDevice forward filtered plugins to BuildTarget.build', () async {
      final (
        :ExtensionBuildManager buildManager,
        :List<ExtensionPlugin> expectedCustomPlugins,
        :ExtensionManager extensionManager,
        featureFlags: _,
        :StreamIterator<Object?> events,
        projectDir: _,
        :FlutterProjectFactory projectFactory,
      ) = setUpCustomPluginProject();

      final List<ExtensionBuildTarget> targets = await buildManager.getBuildTargets();
      final ExtensionBuildTarget customPkgTarget = targets.singleWhere(
        (ExtensionBuildTarget target) => target.name == 'custom-pkg',
      );

      final cache = FakeCache(fileSystem: fileSystem, flutterRoot: '/flutter');
      final subCommand = ExtensionBuildSubCommand(
        buildManager: buildManager,
        target: customPkgTarget,
        toolContext: FakeToolContext(
          cache: cache,
          fs: fileSystem,
          logger: logger,
          signals: FakeSignals(),
        ),
        verboseHelp: false,
      );
      final FlutterCommandResult subCommandResult = await subCommand.runCommand();
      expect(subCommandResult.exitStatus, ExitStatus.success);
      expect(await events.moveNext(), isTrue);
      expect(events.current, equals(expectedCustomPlugins));

      final discovery = ExtensionDevices(
        extensionBuildManager: buildManager,
        extensionManager: extensionManager,
        fileSystem: fileSystem,
        logger: logger,
        projectFactory: projectFactory,
      );
      final List<Device> devices = await discovery.devices();
      expect(devices, hasLength(1));
      final LaunchResult launchResult = await devices.single.startApp(
        null,
        mainPath: 'lib/main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );
      expect(launchResult.started, isTrue);
      expect(await events.moveNext(), isTrue);
      expect(events.current, equals(expectedCustomPlugins));
    });

    ({AssembleCommand command, Environment? Function() capturedEnvironment}) createAssembleHarness({
      required ExtensionBuildManager buildManager,
      required FeatureFlags featureFlags,
    }) {
      Environment? capturedEnv;
      final cache = FakeCache(fileSystem: fileSystem, flutterRoot: '/flutter');
      final command = AssembleCommand(
        androidContext: FakeAndroidContext(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (Target _, Environment env) {
          capturedEnv = env;
        }),
        extensionBuildManager: buildManager,
        featureFlags: featureFlags,
        toolContext: FakeToolContext(
          cache: cache,
          fs: fileSystem,
          logger: logger,
          signals: FakeSignals(),
        ),
        xcode: null,
      );
      return (command: command, capturedEnvironment: () => capturedEnv);
    }

    test(
      'AssembleCommand avoids spawning extension isolates when ExtensionBuildTarget is omitted',
      () async {
        final (
          :ExtensionBuildManager buildManager,
          expectedCustomPlugins: _,
          :_TrackingExtensionManager extensionManager,
          :FeatureFlags featureFlags,
          events: _,
          projectDir: _,
          projectFactory: _,
        ) = setUpCustomPluginProject();
        final (:AssembleCommand command, :Environment? Function() capturedEnvironment) =
            createAssembleHarness(buildManager: buildManager, featureFlags: featureFlags);

        await createTestCommandRunner(command).run(<String>[
          'assemble',
          '--output=/project/build/no_target',
          '-dTargetPlatform=custom-arm64',
          '-d$kExtensionPluginPlatformKey=custom_os',
          '-dBuildMode=debug',
          'copy_assets',
        ]);

        expect(extensionManager.ensureInitializedCalls, 0);
        expect(capturedEnvironment()!.defines[kExtensionPluginPlatformKey], 'custom_os');
        expect(await command.requiredArtifacts, isEmpty);
        expect(extensionManager.ensureInitializedCalls, 0);
      },
    );

    test('AssembleCommand resolves targetPlatform and pluginPlatformKey from explicit ExtensionBuildTarget', () async {
      final (
        :ExtensionBuildManager buildManager,
        expectedCustomPlugins: _,
        extensionManager: _,
        :FeatureFlags featureFlags,
        events: _,
        projectDir: _,
        projectFactory: _,
      ) = setUpCustomPluginProject();
      final (:AssembleCommand command, :Environment? Function() capturedEnvironment) =
          createAssembleHarness(buildManager: buildManager, featureFlags: featureFlags);

      await createTestCommandRunner(command).run(<String>[
        'assemble',
        '--output=/project/build/custom',
        '-d$kExtensionBuildTarget=custom-pkg',
        '-dBuildMode=debug',
        'copy_assets',
      ]);

      expect(capturedEnvironment()!.defines[kTargetPlatform], 'custom-arm64');
      expect(capturedEnvironment()!.defines[kExtensionPluginPlatformKey], 'custom_os');
    });

    test(
      'AssembleCommand preserves explicit CLI targetPlatform and pluginPlatformKey overrides',
      () async {
        final (
          :ExtensionBuildManager buildManager,
          expectedCustomPlugins: _,
          extensionManager: _,
          :FeatureFlags featureFlags,
          events: _,
          projectDir: _,
          projectFactory: _,
        ) = setUpCustomPluginProject();
        final (:AssembleCommand command, :Environment? Function() capturedEnvironment) =
            createAssembleHarness(buildManager: buildManager, featureFlags: featureFlags);

        await createTestCommandRunner(command).run(<String>[
          'assemble',
          '--output=/project/build/override',
          '-dTargetPlatform=custom-override-arm64',
          '-d$kExtensionBuildTarget=custom-pkg',
          '-d$kExtensionPluginPlatformKey=override_os',
          '-dBuildMode=debug',
          'copy_assets',
        ]);

        expect(capturedEnvironment()!.defines[kTargetPlatform], 'custom-override-arm64');
        expect(capturedEnvironment()!.defines[kExtensionPluginPlatformKey], 'override_os');
      },
    );

    test('AssembleCommand throws ToolExit for unknown ExtensionBuildTarget', () async {
      final (
        :ExtensionBuildManager buildManager,
        expectedCustomPlugins: _,
        extensionManager: _,
        :FeatureFlags featureFlags,
        events: _,
        projectDir: _,
        projectFactory: _,
      ) = setUpCustomPluginProject();
      final (:AssembleCommand command, capturedEnvironment: _) = createAssembleHarness(
        buildManager: buildManager,
        featureFlags: featureFlags,
      );

      await expectLater(
        () => createTestCommandRunner(command).run(<String>[
          'assemble',
          '--output=/project/build/unknown',
          '-d$kExtensionBuildTarget=does-not-exist',
          '-dBuildMode=debug',
          'copy_assets',
        ]),
        throwsToolExit(message: 'Unknown extension build target "does-not-exist"'),
      );
    });

    test('AssembleCommand rejects ExtensionBuildTarget and ExtensionPluginPlatformKey when tool extensions are disabled', () async {
      final (
        :ExtensionBuildManager buildManager,
        expectedCustomPlugins: _,
        :_TrackingExtensionManager extensionManager,
        featureFlags: _,
        events: _,
        projectDir: _,
        projectFactory: _,
      ) = setUpCustomPluginProject(
        isToolExtensionsEnabled: false,
      );

      final (command: AssembleCommand targetDisabledCommand, capturedEnvironment: _) =
          createAssembleHarness(buildManager: buildManager, featureFlags: TestFeatureFlags());
      await expectLater(
        () => createTestCommandRunner(targetDisabledCommand).run(<String>[
          'assemble',
          '--output=/project/build/disabled_target',
          '-d$kExtensionBuildTarget=custom-pkg',
          '-dBuildMode=debug',
          'copy_assets',
        ]),
        throwsToolExit(message: 'require the tool extensions feature to be enabled'),
      );

      final (command: AssembleCommand pluginKeyDisabledCommand, capturedEnvironment: _) =
          createAssembleHarness(buildManager: buildManager, featureFlags: TestFeatureFlags());
      await expectLater(
        () => createTestCommandRunner(pluginKeyDisabledCommand).run(<String>[
          'assemble',
          '--output=/project/build/disabled_plugin_key',
          '-dTargetPlatform=custom-arm64',
          '-d$kExtensionPluginPlatformKey=custom_os',
          '-dBuildMode=debug',
          'copy_assets',
        ]),
        throwsToolExit(message: 'require the tool extensions feature to be enabled'),
      );
      expect(extensionManager.ensureInitializedCalls, 0);
    });
  });
}
