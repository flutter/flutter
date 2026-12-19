// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/build_info.dart' hide BuildMode;
import 'package:flutter_tools/src/commands/build.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_device_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/flutter_plugins.dart';
import 'package:flutter_tools/src/platform_plugins.dart';
import 'package:flutter_tools/src/plugins.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart' hide Category;
import 'package:flutter_tools_core/flutter_tools_core.dart' as core show Category;
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:yaml/yaml.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';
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

final class _PluginCapturingBuildService extends BuildService {
  _PluginCapturingBuildService(this._eventsPort);

  final SendPort _eventsPort;

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[_PluginCapturingBuildTarget(_eventsPort)];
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

typedef _CustomPluginProject = ({
  ExtensionBuildManager buildManager,
  List<ExtensionPlugin> expectedCustomPlugins,
  ExtensionManager extensionManager,
  StreamIterator<Object?> events,
  TestFeatureFlags featureFlags,
  FakeToolContext toolContext,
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

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    logger = BufferLogger.test();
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
  });

  group('Extension build and device plugin forwarding', () {
    _CustomPluginProject setUpCustomPluginProject() {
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
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final toolContext = FakeToolContext(
        cache: FakeCache(fileSystem: fileSystem, flutterRoot: '/flutter'),
        fs: fileSystem,
        logger: logger,
        signals: FakeSignals(),
      );
      final extensionManager = ExtensionManager(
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
  });
}
