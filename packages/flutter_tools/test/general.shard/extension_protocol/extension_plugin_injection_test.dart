// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/flutter_plugins.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/package_graph.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as json_rpc_error;
import 'package:json_rpc_2/json_rpc_2.dart' show RpcException;
import 'package:package_config/package_config.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';
import '../../src/test_flutter_command_runner.dart';
import '../../src/throwing_pub.dart';

const _kExtensionStampRelativePath = '.dart_tool/flutter_build/extension_plugins.stamp';
const _kDillStampRelativePath = '.dart_tool/flutter_tools/extensions/my_ext/extension.dill.stamp';

final class _SimpleBuildTarget extends BuildTarget {
  const _SimpleBuildTarget({required this.name, this.pluginPlatformKey})
    : super(
        description: 'Test target',
        outputDir: '${BuiltInPlaceholders.outputDir}/custom',
        targetPlatforms: const <String>{'custom-arm64'},
      );

  @override
  final String name;

  @override
  final String? pluginPlatformKey;

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async =>
      const ExtensionBuildResult();
}

final class _TestPluginBuildService extends BuildService {
  _TestPluginBuildService({
    this.buildTargets = const <BuildTarget>[],
    this.onInject,
    this.pluginPlatforms = const <ExtensionPluginPlatform>{},
  });

  @override
  final List<BuildTarget> buildTargets;

  @override
  final Set<ExtensionPluginPlatform> pluginPlatforms;

  final Future<void> Function(ExtensionPluginInjectionContext context)? onInject;

  @override
  Future<void> injectPlugins(ExtensionPluginInjectionContext context) async {
    await onInject?.call(context);
  }
}

final class _CountingFakeConnection extends Fake implements ExtensionConnection {
  _CountingFakeConnection({
    required this.extensionName,
    this.getPluginPlatformsError,
    this.platformsResult,
  }) : capabilities = ToolExtensionCapabilities(
         extensionName: extensionName,
         services: const <String>[BuildService.serviceNamespace],
       );

  @override
  final String extensionName;

  @override
  final ToolExtensionCapabilities capabilities;

  Object? platformsResult;
  Exception? getPluginPlatformsError;
  Exception? injectPluginsError;

  int getPluginPlatformsCalls = 0;
  int injectPluginsCalls = 0;
  final injectPluginsTimeouts = <Duration?>[];
  final receivedInjectionContexts = <ExtensionPluginInjectionContext>[];

  @override
  Future<Object?> sendRequest(
    String method, {
    Object? params,
    Duration? timeout = const Duration(seconds: 30),
  }) async {
    if (method == BuildService.getPluginPlatformsMethod) {
      getPluginPlatformsCalls += 1;
      if (getPluginPlatformsError != null) {
        throw getPluginPlatformsError!;
      }
      return platformsResult ?? const <Object?>[];
    }
    if (method == BuildService.injectPluginsMethod) {
      injectPluginsCalls += 1;
      injectPluginsTimeouts.add(timeout);
      if (injectPluginsError != null) {
        throw injectPluginsError!;
      }
      final Map<String, Object?> nonNullParams =
          params as Map<String, Object?>? ?? const <String, Object?>{};
      receivedInjectionContexts.add(ExtensionPluginInjectionContext.fromJson(nonNullParams));
      return null;
    }
    throw RpcException(json_rpc_error.METHOD_NOT_FOUND, 'Unknown method: $method');
  }
}

final class _CountingFakeExtensionManager extends Fake implements ExtensionManager {
  _CountingFakeExtensionManager({this.connections = const <ExtensionConnection>[], this.initError});

  @override
  List<ExtensionConnection> connections;

  @override
  bool isDisabled = false;

  @override
  bool isDisposed = false;

  Error? initError;
  int ensureInitializedCalls = 0;

  @override
  void disable() {
    isDisabled = true;
  }

  @override
  Future<void> dispose() async {
    isDisposed = true;
  }

  @override
  Future<void> ensureInitialized() async {
    ensureInitializedCalls += 1;
    if (initError != null) {
      throw initError!;
    }
  }
}

final class _RecordingInjectBuildManager extends ExtensionBuildManager {
  _RecordingInjectBuildManager({required super.logger})
    : super(
        extensionManager: _CountingFakeExtensionManager(),
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
      );

  final injectedProjects = <FlutterProject>[];
  final deletedStampDirs = <String>[];

  @override
  Future<void> injectPlugins(
    FlutterProject project, {
    PackageConfig? packageConfig,
    PackageGraph? packageGraph,
    PubspecCache? pubspecCache,
    bool releaseMode = false,
  }) async {
    injectedProjects.add(project);
  }

  @override
  void deletePluginsStamp(Directory projectDir) {
    deletedStampDirs.add(projectDir.path);
    super.deletePluginsStamp(projectDir);
  }
}

final class _FakeWritingPub extends Fake implements Pub {
  @override
  Future<void> get({
    required PubContext context,
    required FlutterProject project,
    bool checkUpToDate = false,
    bool enforceLockfile = false,
    String? flutterRootOverride,
    bool offline = false,
    PubOutputMode outputMode = PubOutputMode.all,
    bool shouldSkipThirdPartyGenerator = true,
    bool upgrade = false,
  }) async {
    writePackageConfigFiles(directory: project.directory, mainLibName: project.manifest.appName);
  }
}

final class _RegenerateToolingTestCommand extends FlutterCommand with PubAndToolingCommandMixin {
  _RegenerateToolingTestCommand({required this.targetProject, required super.toolContext});

  final FlutterProject targetProject;

  @override
  final String name = 'regen-test';

  @override
  final String description = 'Test command verifying regeneratePlatformSpecificTooling wiring.';

  @override
  Future<FlutterCommandResult> runCommand() async {
    await regeneratePlatformSpecificTooling(targetProject, releaseMode: false);
    return FlutterCommandResult.success();
  }
}

Directory _createAppWithPlugins(
  FileSystem fileSystem, {
  String appPath = '/workspace/my_app',
  String appName = 'my_app',
  Map<String, String> pathDependencies = const <String, String>{},
  Map<String, String> devPathDependencies = const <String, String>{},
  bool isPlugin = false,
}) {
  final Directory appDir = fileSystem.directory(appPath)..createSync(recursive: true);
  final pubspecLines = <String>[
    'name: $appName',
    'environment:',
    '  sdk: ">=3.0.0 <4.0.0"',
    if (isPlugin) ...<String>[
      'flutter:',
      '  plugin:',
      '    platforms:',
      '      linux:',
      '        pluginClass: SamplePlugin',
    ],
    if (pathDependencies.isNotEmpty) ...<String>[
      'dependencies:',
      for (final MapEntry(key: String pkg, value: String pkgPath)
          in pathDependencies.entries) ...<String>['  $pkg:', '    path: $pkgPath'],
    ],
    if (devPathDependencies.isNotEmpty) ...<String>[
      'dev_dependencies:',
      for (final MapEntry(key: String pkg, value: String pkgPath)
          in devPathDependencies.entries) ...<String>['  $pkg:', '    path: $pkgPath'],
    ],
  ];
  appDir.childFile('pubspec.yaml').writeAsStringSync('${pubspecLines.join('\n')}\n');
  writePackageConfigFiles(
    directory: appDir,
    mainLibName: appName,
    packages: <String, String>{...pathDependencies, ...devPathDependencies},
    devDependencies: devPathDependencies.keys.toList(),
  );
  return appDir;
}

Directory _writePluginPackage(
  FileSystem fileSystem, {
  required String path,
  required String name,
  required Map<String, Map<String, Object?>> platforms,
}) {
  final Directory dir = fileSystem.directory(path)..createSync(recursive: true);
  final lines = <String>[
    'name: $name',
    'flutter:',
    '  plugin:',
    '    platforms:',
    for (final MapEntry(key: String platformKey, value: Map<String, Object?> config)
        in platforms.entries) ...<String>[
      '      $platformKey:',
      for (final MapEntry(key: String k, value: Object? v) in config.entries) '        $k: $v',
    ],
  ];
  dir.childFile('pubspec.yaml').writeAsStringSync('${lines.join('\n')}\n');
  return dir;
}

ExtensionBuildManager _createBuildManager(
  List<ExtensionConnection> connections,
  Logger logger, {
  bool enabled = true,
}) => ExtensionBuildManager(
  extensionManager: _CountingFakeExtensionManager(connections: connections),
  featureFlags: TestFeatureFlags(isToolExtensionsEnabled: enabled),
  logger: logger,
);

({ExtensionBuildManager buildManager, ExtensionManager extensionManager})
_createIsolatedBuildManager({
  required String extensionName,
  required Set<ExtensionPluginPlatform> pluginPlatforms,
  required Logger logger,
  List<BuildTarget> buildTargets = const <BuildTarget>[],
  SendPort? injectedPort,
}) {
  final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
  final extensionManager = ExtensionManager(
    entryPoints: <ExtensionEntryPoint>[
      (SendPort sendPort) {
        ToolExtensionEntryPoint.run(
          sendPort,
          <ToolExtensionService>[
            _TestPluginBuildService(
              buildTargets: buildTargets,
              pluginPlatforms: pluginPlatforms,
              onInject: injectedPort == null
                  ? null
                  : (ExtensionPluginInjectionContext context) async {
                      injectedPort.send(context.toMap());
                    },
            ),
          ],
          extensionName: extensionName,
          supportedPlatforms: const <String>{'linux', 'macos', 'windows'},
        );
      },
    ],
    featureFlags: featureFlags,
    hostPlatform: HostPlatform.linux_x64,
    logger: logger,
  );
  addTearDown(extensionManager.dispose);
  return (
    buildManager: ExtensionBuildManager(
      extensionManager: extensionManager,
      featureFlags: featureFlags,
      logger: logger,
    ),
    extensionManager: extensionManager,
  );
}

void main() {
  group('BuildService.pluginPlatforms RPC and validation', () {
    test('validates BuildTarget.pluginPlatformKey against non-empty pluginPlatforms', () async {
      final mismatchService = _TestPluginBuildService(
        pluginPlatforms: <ExtensionPluginPlatform>{
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen'),
        },
        buildTargets: const <BuildTarget>[
          _SimpleBuildTarget(name: 'wrong-target', pluginPlatformKey: 'undeclared_os'),
        ],
      );
      final Map<String, ExtensionRpcHandler> mismatchHandlers = await mismatchService.initialize();
      await expectLater(
        () => mismatchHandlers['getBuildTargets']!(const <String, Object?>{}),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('undeclared_os'),
          ),
        ),
      );

      final standaloneService = _TestPluginBuildService(
        buildTargets: const <BuildTarget>[
          _SimpleBuildTarget(name: 'standalone-target', pluginPlatformKey: 'custom_os'),
        ],
      );
      final Map<String, ExtensionRpcHandler> standaloneHandlers = await standaloneService
          .initialize();
      final List<ExtensionBuildTarget> targets = ExtensionBuildTarget.listFromJson(
        await standaloneHandlers['getBuildTargets']!(const <String, Object?>{}),
      );
      expect(targets, hasLength(1));
      expect(targets.single.pluginPlatformKey, 'custom_os');
    });
  });

  group('ExtensionBuildManager plugin platform validation', () {
    test('allows built-in key reuse and rejects reserved dirs, duplicates, and overlapping runner paths preserving original casing', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      for (final runnerDir in <String>[
        'aosp',
        'ELinux',
        'my_linux',
        'tizen',
        'tizen/runner',
        'tizen_tv',
        'linux',
        'build',
        'lib',
      ]) {
        appDir.childDirectory(runnerDir).createSync(recursive: true);
      }

      final connA = _CountingFakeConnection(
        extensionName: 'ext_a',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'ELinux').toMap(),
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'dup_linux').toMap(),
          ExtensionPluginPlatform(key: 'android', runnerDirectory: 'aosp').toMap(),
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
          ExtensionPluginPlatform(key: 'custom_linux', runnerDirectory: 'linux').toMap(),
          ExtensionPluginPlatform(key: 'custom_android', runnerDirectory: 'ANDROID').toMap(),
          ExtensionPluginPlatform(key: 'custom_macos', runnerDirectory: 'macos/sub').toMap(),
          ExtensionPluginPlatform(key: 'dot_tool_os', runnerDirectory: '.dart_tool').toMap(),
          ExtensionPluginPlatform(key: 'build_os', runnerDirectory: 'build').toMap(),
          ExtensionPluginPlatform(key: 'lib_os', runnerDirectory: 'LIB').toMap(),
          ExtensionPluginPlatform(key: 'test_os', runnerDirectory: 'test/runner').toMap(),
          ExtensionPluginPlatform(key: 'no_runner_os').toMap(),
        ],
      );
      final connB = _CountingFakeConnection(
        extensionName: 'ext_b',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'other_linux', runnerDirectory: 'elinux').toMap(),
          ExtensionPluginPlatform(key: 'nested_tizen', runnerDirectory: 'tizen/runner').toMap(),
          ExtensionPluginPlatform(key: 'tizen_tv', runnerDirectory: 'tizen_tv').toMap(),
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'my_linux').toMap(),
        ],
      );

      await _createBuildManager(<ExtensionConnection>[
        connA,
        connB,
      ], logger).injectPlugins(FlutterProject.fromDirectoryTest(appDir));

      expect(
        connA.receivedInjectionContexts
            .map((ExtensionPluginInjectionContext c) => (c.pluginPlatformKey, c.runnerDirectory))
            .toList(),
        equals(<(String, Uri)>[
          ('linux', appDir.childDirectory('ELinux').absolute.uri),
          ('android', appDir.childDirectory('aosp').absolute.uri),
          ('tizen', appDir.childDirectory('tizen').absolute.uri),
        ]),
      );
      expect(
        connB.receivedInjectionContexts
            .map((ExtensionPluginInjectionContext c) => (c.pluginPlatformKey, c.runnerDirectory))
            .toList(),
        equals(<(String, Uri)>[
          ('linux', appDir.childDirectory('my_linux').absolute.uri),
          ('tizen_tv', appDir.childDirectory('tizen_tv').absolute.uri),
        ]),
      );
      final stamp = json.decode(
        appDir.childFile(_kExtensionStampRelativePath).readAsStringSync(),
      ) as Map<String, Object?>;
      expect(
        ExtensionPluginPlatform.listFromJson(stamp['declaredPlatforms']),
        equals(<ExtensionPluginPlatform>[
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'ELinux'),
          ExtensionPluginPlatform(key: 'android', runnerDirectory: 'aosp'),
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'my_linux'),
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen'),
          ExtensionPluginPlatform(key: 'tizen_tv', runnerDirectory: 'tizen_tv'),
        ]),
      );
      for (final expected in const <String>[
        'Skipping duplicate plugin platform key "linux"',
        'conflicts with reserved project directory "linux"',
        'conflicts with reserved project directory "android"',
        'conflicts with reserved project directory "macos"',
        'conflicts with reserved project directory ".dart_tool"',
        'conflicts with reserved project directory "build"',
        'conflicts with reserved project directory "lib"',
        'conflicts with reserved project directory "test"',
        'overlaps with "ELinux" claimed by extension "ext_a"',
        'overlaps with "tizen" claimed by extension "ext_a"',
      ]) {
        expect(logger.warningText, contains(expected));
      }
    });

    test('warns and skips stamp on malformed getPluginPlatforms responses without invoking injectPlugins', () async {
      final fileSystem = MemoryFileSystem.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);

      for (final invalidRunner in const <String>[
        '../escape',
        '/etc/passwd',
        r'a\b',
        'linux.',
        'linux ',
        'CON',
      ]) {
        final logger = BufferLogger.test();
        final conn = _CountingFakeConnection(
          extensionName: 'bad_ext',
          platformsResult: <Object?>[
            <String, Object?>{'key': 'custom_os', 'runnerDirectory': invalidRunner},
          ],
        );
        await _createBuildManager(<ExtensionConnection>[conn], logger).injectPlugins(project);
        expect(logger.warningText, contains('"$invalidRunner"'));
        expect(conn.injectPluginsCalls, 0);
        expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);
      }
    });
  });

  group('ExtensionBuildManager.injectPlugins end-to-end and stamp caching', () {
    test(
      'invokes RPC only for existing runner dirs with resolved plugins and absolute URIs',
      () async {
        final fileSystem = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final Directory linuxPluginDir = _writePluginPackage(
          fileSystem,
          path: '/workspace/plugins/linux_sensor',
          name: 'linux_sensor',
          platforms: const <String, Map<String, Object?>>{
            'linux': <String, Object?>{'pluginClass': 'LinuxSensorPlugin'},
          },
        );
        final Directory devPluginDir = _writePluginPackage(
          fileSystem,
          path: '/workspace/plugins/dev_helper',
          name: 'dev_helper',
          platforms: const <String, Map<String, Object?>>{
            'linux': <String, Object?>{'pluginClass': 'DevHelperPlugin'},
          },
        );
        final Directory appDir = _createAppWithPlugins(
          fileSystem,
          pathDependencies: <String, String>{'linux_sensor': linuxPluginDir.path},
          devPathDependencies: <String, String>{'dev_helper': devPluginDir.path},
        );
        appDir.childDirectory('elinux').createSync();

        // Use a relative directory view (matching `flutter create <relative_dir>`) to
        // confirm ExtensionFlutterProject and runnerDirectory URIs are absolute.
        fileSystem.currentDirectory = fileSystem.directory('/workspace');
        final FlutterProject relativeProject = FlutterProject.fromDirectoryTest(
          fileSystem.directory('my_app'),
        );

        final receivedPort = ReceivePort();
        addTearDown(receivedPort.close);
        final receivedContexts = <ExtensionPluginInjectionContext>[];
        final firstContextReceived = Completer<void>();
        final StreamSubscription<Object?> sub = receivedPort.listen((Object? message) {
          receivedContexts.add(
            ExtensionPluginInjectionContext.fromJson(message! as Map<String, Object?>),
          );
          if (!firstContextReceived.isCompleted) {
            firstContextReceived.complete();
          }
        });
        addTearDown(sub.cancel);

        final (
          :ExtensionBuildManager buildManager,
          :ExtensionManager extensionManager,
        ) = _createIsolatedBuildManager(
          extensionName: 'elinux_ext',
          pluginPlatforms: <ExtensionPluginPlatform>{
            ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'elinux'),
            ExtensionPluginPlatform(key: 'custom_os', runnerDirectory: 'missing_runner'),
            ExtensionPluginPlatform(key: 'custom_dart_only'),
          },
          buildTargets: const <BuildTarget>[
            _SimpleBuildTarget(name: 'elinux-app', pluginPlatformKey: 'linux'),
            _SimpleBuildTarget(name: 'custom-dart', pluginPlatformKey: 'custom_dart_only'),
          ],
          injectedPort: receivedPort.sendPort,
          logger: logger,
        );

        final List<ExtensionBuildTarget> targets = await buildManager.getBuildTargets();
        expect(
          targets.map((ExtensionBuildTarget t) => t.name),
          containsAll(<String>['elinux-app', 'custom-dart']),
        );

        await buildManager.injectPlugins(relativeProject, releaseMode: true);
        await firstContextReceived.future;
        await extensionManager.dispose();

        expect(receivedContexts, hasLength(1));
        final ExtensionPluginInjectionContext context = receivedContexts.single;
        expect(context.pluginPlatformKey, 'linux');
        expect(context.releaseMode, isTrue);
        expect(context.runnerDirectory, equals(appDir.childDirectory('elinux').absolute.uri));
        expect(context.project.directory, equals(appDir.absolute.uri));
        expect(context.project.buildDirectory, equals(appDir.childDirectory('build').absolute.uri));
        expect(
          context.plugins.map((ExtensionPlugin p) => p.name),
          equals(<String>['linux_sensor']),
        );
        expect(context.plugins.single.configuration['pluginClass'], 'LinuxSensorPlugin');
        final stamp = json.decode(
          appDir.childFile(_kExtensionStampRelativePath).readAsStringSync(),
        ) as Map<String, Object?>;
        expect(
          ExtensionPluginPlatform.listFromJson(stamp['declaredPlatforms']),
          equals(<ExtensionPluginPlatform>[
            ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'elinux'),
            ExtensionPluginPlatform(key: 'custom_os', runnerDirectory: 'missing_runner'),
          ]),
        );
      },
    );

    test('returns early without initializing or poisoning stamp when flag is off, disabled (--no-extensions), or disposed', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      appDir.childDirectory('tizen').createSync();
      final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final conn = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
        ],
      );
      void failingEntryPoint(SendPort _) {
        throw StateError('Extension entrypoint should not be spawned');
      }

      // 1. Feature flag off.
      final flagOffManager = _CountingFakeExtensionManager(
        connections: <ExtensionConnection>[conn],
      );
      await ExtensionBuildManager(
        extensionManager: flagOffManager,
        featureFlags: TestFeatureFlags(),
        logger: logger,
      ).injectPlugins(project);
      expect(flagOffManager.ensureInitializedCalls, 0);
      expect(conn.injectPluginsCalls, 0);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);

      // 2. --no-extensions (`ExtensionManager.disable()`).
      final disabledManager = ExtensionManager(
        entryPoints: <ExtensionEntryPoint>[failingEntryPoint],
        featureFlags: featureFlags,
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
      )..disable();
      await ExtensionBuildManager(
        extensionManager: disabledManager,
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(project);
      expect(disabledManager.isDisabled, isTrue);
      expect(disabledManager.isInitialized, isFalse);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);

      final disabledFake = _CountingFakeExtensionManager(connections: <ExtensionConnection>[conn])
        ..disable();
      await ExtensionBuildManager(
        extensionManager: disabledFake,
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(project);
      expect(disabledFake.ensureInitializedCalls, 0);
      expect(conn.injectPluginsCalls, 0);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);

      // 3. Disposed ExtensionManager.
      final disposedManager = ExtensionManager(
        entryPoints: <ExtensionEntryPoint>[failingEntryPoint],
        featureFlags: featureFlags,
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
      );
      await disposedManager.dispose();
      await ExtensionBuildManager(
        extensionManager: disposedManager,
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(project);
      expect(disposedManager.isDisposed, isTrue);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);

      final disposedFake = _CountingFakeExtensionManager(connections: <ExtensionConnection>[conn]);
      await disposedFake.dispose();
      await ExtensionBuildManager(
        extensionManager: disposedFake,
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(project);
      expect(disposedFake.ensureInitializedCalls, 0);
      expect(conn.injectPluginsCalls, 0);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);

      // 4. Subsequent normal run still performs injection (proving none of the
      // guards above poisoned the stamp).
      await _createBuildManager(<ExtensionConnection>[conn], logger).injectPlugins(project);
      expect(conn.injectPluginsCalls, 1);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isTrue);
    });

    test('warm hit skips isolate initialization across fresh managers', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      appDir.childDirectory('tizen').createSync();
      final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);

      final conn1 = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
        ],
      );
      final manager1 = _CountingFakeExtensionManager(connections: <ExtensionConnection>[conn1]);
      final buildManager1 = ExtensionBuildManager(
        extensionManager: manager1,
        featureFlags: featureFlags,
        logger: logger,
      );

      await buildManager1.injectPlugins(project);
      expect(manager1.ensureInitializedCalls, 1);
      expect(conn1.getPluginPlatformsCalls, 1);
      expect(conn1.injectPluginsCalls, 1);

      // Warm run on same manager makes zero additional RPC calls.
      await buildManager1.injectPlugins(project);
      expect(manager1.ensureInitializedCalls, 1);
      expect(conn1.getPluginPlatformsCalls, 1);
      expect(conn1.injectPluginsCalls, 1);

      // Warm run on brand-new manager skips ensureInitialized and RPCs.
      final conn2 = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
        ],
      );
      final manager2 = _CountingFakeExtensionManager(connections: <ExtensionConnection>[conn2]);
      await ExtensionBuildManager(
        extensionManager: manager2,
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(project);
      expect(manager2.ensureInitializedCalls, 0);
      expect(conn2.getPluginPlatformsCalls, 0);
      expect(conn2.injectPluginsCalls, 0);

      // Zero BuildService extensions still writes an empty declaredPlatforms stamp.
      final FlutterProject emptyProject = FlutterProject.fromDirectoryTest(
        _createAppWithPlugins(fileSystem, appPath: '/workspace/no_build_ext'),
      );
      final emptyManager1 = _CountingFakeExtensionManager();
      await ExtensionBuildManager(
        extensionManager: emptyManager1,
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(emptyProject);
      expect(emptyManager1.ensureInitializedCalls, 1);

      final emptyManager2 = _CountingFakeExtensionManager();
      await ExtensionBuildManager(
        extensionManager: emptyManager2,
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(emptyProject);
      expect(emptyManager2.ensureInitializedCalls, 0);
    });

    test('gracefully skips extensions returning METHOD_NOT_FOUND for getPluginPlatforms', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      appDir.childDirectory('tizen').createSync();

      final conn = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
        ],
      );
      final legacyConn = _CountingFakeConnection(
        extensionName: 'legacy_ext',
        getPluginPlatformsError: RpcException(json_rpc_error.METHOD_NOT_FOUND, 'Method not found'),
      );

      await _createBuildManager(<ExtensionConnection>[
        conn,
        legacyConn,
      ], logger).injectPlugins(FlutterProject.fromDirectoryTest(appDir));
      expect(legacyConn.getPluginPlatformsCalls, 1);
      expect(conn.injectPluginsCalls, 1);
      expect(logger.warningText, isEmpty);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isTrue);
    });

    test('invalidates stamp when tracked inputs change', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory localPluginDir = _writePluginPackage(
        fileSystem,
        path: '/workspace/local_plugin',
        name: 'local_plugin',
        platforms: const <String, Map<String, Object?>>{
          'tizen': <String, Object?>{'pluginClass': 'LocalV1'},
        },
      );
      final Directory appDir = _createAppWithPlugins(
        fileSystem,
        pathDependencies: <String, String>{'local_plugin': localPluginDir.path},
      );
      appDir.childDirectory('tizen').createSync();
      final File dillStamp = appDir.childFile(_kDillStampRelativePath)
        ..createSync(recursive: true)
        ..writeAsStringSync('{"buildToken":"v1"}');
      final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);

      final conn = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
          ExtensionPluginPlatform(key: 'elinux', runnerDirectory: 'elinux').toMap(),
        ],
      );
      final ExtensionBuildManager buildManager = _createBuildManager(<ExtensionConnection>[
        conn,
      ], logger);

      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 1);

      final invalidations = <({int delta, String label, void Function() mutate, bool releaseMode})>[
        (
          label: 'package_config.json edit with .dill.stamp present',
          delta: 1,
          releaseMode: false,
          mutate: () {
            final File f = appDir.childDirectory('.dart_tool').childFile('package_config.json');
            f.writeAsStringSync('${f.readAsStringSync()}\n');
          },
        ),
        (
          label: 'project pubspec.yaml edit',
          delta: 1,
          releaseMode: false,
          mutate: () {
            final File f = appDir.childFile('pubspec.yaml');
            f.writeAsStringSync('${f.readAsStringSync()}version: 1.0.1\n');
          },
        ),
        (
          label: 'local path plugin pubspec.yaml edit',
          delta: 1,
          releaseMode: false,
          mutate: () {
            _writePluginPackage(
              fileSystem,
              path: localPluginDir.path,
              name: 'local_plugin',
              platforms: const <String, Map<String, Object?>>{
                'tizen': <String, Object?>{'pluginClass': 'LocalV2'},
              },
            );
          },
        ),
        (
          label: 'new runner directory created',
          delta: 2,
          releaseMode: false,
          mutate: () => appDir.childDirectory('elinux').createSync(),
        ),
        (label: 'releaseMode change', delta: 2, releaseMode: true, mutate: () {}),
        (
          label: '.dill.stamp edit',
          delta: 2,
          releaseMode: true,
          mutate: () => dillStamp.writeAsStringSync('{"buildToken":"v2"}'),
        ),
        (
          label: '.flutter-plugins-dependencies edit',
          delta: 2,
          releaseMode: true,
          mutate: () =>
              appDir.childFile('.flutter-plugins-dependencies').writeAsStringSync('{"plugins":{}}'),
        ),
      ];

      var expectedCalls = 1;
      for (final (:int delta, :String label, :void Function() mutate, :bool releaseMode)
          in invalidations) {
        mutate();
        await buildManager.injectPlugins(project, releaseMode: releaseMode);
        expectedCalls += delta;
        expect(conn.injectPluginsCalls, expectedCalls, reason: label);
      }
      expect(
        conn.receivedInjectionContexts.last.plugins.single.configuration['pluginClass'],
        'LocalV2',
      );
    });

    test('skips packages inside extraData.pubCache while hashing local pub/cache paths', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory customPubCacheDir = fileSystem.directory('/opt/dart_cache')
        ..createSync(recursive: true);
      final Directory hostedPluginDir = _writePluginPackage(
        fileSystem,
        path: '/opt/dart_cache/hosted/pub.dev/hosted_plugin-1.0.0',
        name: 'hosted_plugin',
        platforms: const <String, Map<String, Object?>>{
          'tizen': <String, Object?>{'pluginClass': 'HostedV1'},
        },
      );
      final Directory localPubCacheNamedDir = _writePluginPackage(
        fileSystem,
        path: '/workspace/pub/cache/local_plugin',
        name: 'local_plugin',
        platforms: const <String, Map<String, Object?>>{
          'tizen': <String, Object?>{'pluginClass': 'LocalV1'},
        },
      );
      final Directory appDir = _createAppWithPlugins(
        fileSystem,
        pathDependencies: <String, String>{
          'hosted_plugin': hostedPluginDir.path,
          'local_plugin': localPubCacheNamedDir.path,
        },
      );
      appDir.childDirectory('tizen').createSync();
      final File pkgConfigFile = appDir
          .childDirectory('.dart_tool')
          .childFile('package_config.json');
      final pkgConfigJson = json.decode(pkgConfigFile.readAsStringSync()) as Map<String, Object?>;
      pkgConfigJson['pubCache'] = customPubCacheDir.uri.toString();
      pkgConfigFile.writeAsStringSync(json.encode(pkgConfigJson));

      final conn = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
        ],
      );
      final ExtensionBuildManager buildManager = _createBuildManager(<ExtensionConnection>[
        conn,
      ], logger);
      final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);

      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 1);

      hostedPluginDir.childFile('pubspec.yaml').writeAsStringSync('name: hosted_plugin\n');
      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 1);

      localPubCacheNamedDir
          .childFile('pubspec.yaml')
          .writeAsStringSync('name: local_plugin\nversion: 2.0.0\n');
      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 2);
    });

    test('normalizes nested runner paths and URIs on Windows', () async {
      final windowsFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final logger = BufferLogger.test();
      final Directory winAppDir = _createAppWithPlugins(
        windowsFs,
        appPath: r'C:\workspace\win_app',
        appName: 'win_app',
      );
      winAppDir.childDirectory(r'platforms\elinux').createSync(recursive: true);

      final winConn = _CountingFakeConnection(
        extensionName: 'elinux_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'platforms/elinux').toMap(),
        ],
      );
      await _createBuildManager(<ExtensionConnection>[
        winConn,
      ], logger).injectPlugins(FlutterProject.fromDirectoryTest(winAppDir));
      expect(winConn.injectPluginsCalls, 1);
      expect(winConn.injectPluginsTimeouts, equals(<Duration?>[null]));
      expect(
        winConn.receivedInjectionContexts.single.runnerDirectory,
        equals(winAppDir.childDirectory(r'platforms\elinux').absolute.uri),
      );
    });

    test(
      'deletes stale stamp on failed injectPlugins RPC so releaseMode revert re-injects',
      () async {
        final fileSystem = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final Directory appDir = _createAppWithPlugins(fileSystem);
        appDir.childDirectory('tizen').createSync();
        final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);

        final conn = _CountingFakeConnection(
          extensionName: 'flaky_ext',
          platformsResult: <Object?>[
            ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
          ],
        );
        final ExtensionBuildManager buildManager = _createBuildManager(<ExtensionConnection>[
          conn,
        ], logger);

        await buildManager.injectPlugins(project);
        expect(conn.injectPluginsCalls, 1);
        expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isTrue);

        conn.injectPluginsError = const ToolExtensionException('temporary injection failure');
        await buildManager.injectPlugins(project, releaseMode: true);
        expect(logger.warningText, contains('temporary injection failure'));
        expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);
        expect(conn.injectPluginsCalls, 2);

        // Reverting to releaseMode: false must re-run injection instead of a false warm hit.
        conn.injectPluginsError = null;
        await buildManager.injectPlugins(project);
        expect(conn.injectPluginsCalls, 3);
        expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isTrue);

        await buildManager.injectPlugins(project);
        expect(conn.injectPluginsCalls, 3);
      },
    );

    test('soft-fails on init, getPluginPlatforms, malformed package_config, and ErrorHandlingFileSystem I/O errors', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      appDir.childDirectory('tizen').createSync();
      final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);

      // 1. ensureInitialized failure soft-fails without writing stamp.
      await ExtensionBuildManager(
        extensionManager: _CountingFakeExtensionManager(
          initError: StateError('isolate startup failed'),
        ),
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(project);
      expect(logger.warningText, contains('isolate startup failed'));
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);

      // 2. getPluginPlatforms RPC failure soft-fails without writing stamp.
      final failingConn = _CountingFakeConnection(
        extensionName: 'broken_platforms_ext',
        getPluginPlatformsError: const ToolExtensionException('getPluginPlatforms crashed'),
      );
      await _createBuildManager(<ExtensionConnection>[failingConn], logger).injectPlugins(project);
      expect(logger.warningText, contains('getPluginPlatforms crashed'));
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);

      // 3. Duplicate package names in package_config.json (PackageConfigError)
      // do not crash stamp hashing.
      appDir
          .childDirectory('.dart_tool')
          .childFile('package_config.json')
          .writeAsStringSync(
            json.encode(<String, Object?>{
              'configVersion': 2,
              'packages': <Object?>[
                <String, Object?>{'name': 'dup_pkg', 'rootUri': '../dup_a', 'packageUri': 'lib/'},
                <String, Object?>{'name': 'dup_pkg', 'rootUri': '../dup_b', 'packageUri': 'lib/'},
              ],
            }),
          );
      final conn = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
        ],
      );
      await _createBuildManager(<ExtensionConnection>[conn], logger).injectPlugins(project);
      expect(conn.injectPluginsCalls, 1);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isTrue);

      // 4. ErrorHandlingFileSystem I/O errors during stamp read/write do not
      // turn into ToolExit.
      var failStampIo = false;
      final errorHandlingFs = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(
          opHandle: (String context, FileSystemOp operation) {
            if (failStampIo && context.endsWith('extension_plugins.stamp')) {
              throw FileSystemException('Permission denied', context);
            }
          },
        ),
        platform: FakePlatform(),
      );
      final Directory ehAppDir = _createAppWithPlugins(errorHandlingFs);
      ehAppDir.childDirectory('tizen').createSync();
      ehAppDir.childFile(_kExtensionStampRelativePath)
        ..createSync(recursive: true)
        ..writeAsStringSync('unreadable');
      failStampIo = true;
      final ehConn = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
        ],
      );
      await _createBuildManager(<ExtensionConnection>[
        ehConn,
      ], logger).injectPlugins(FlutterProject.fromDirectoryTest(ehAppDir));
      expect(ehConn.injectPluginsCalls, 1);
    });
  });

  group('Host wiring: FlutterProject, FlutterCommand, and CreateCommand', () {
    test('FlutterProject.ensureReadyForPlatformSpecificTooling invokes injectPlugins once for apps and skips plugins', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final cache = Cache.test(
        flutterRoot: '/flutter',
        rootOverride: fileSystem.directory('/flutter'),
        fileSystem: fileSystem,
        logger: logger,
        platform: FakePlatform(),
        processManager: FakeProcessManager.any(),
      );
      final toolContext = FakeToolContext(cache: cache, fs: fileSystem, logger: logger);
      final featureFlags = TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true);
      final templatePathProvider = TemplatePathProvider(flutterRoot: cache.flutterRoot);
      const templateRenderer = MustacheTemplateRenderer();

      Future<void> runTooling(
        FlutterProject project,
        ExtensionBuildManager recorder, {
        bool linuxPlatform = false,
      }) => project.ensureReadyForPlatformSpecificTooling(
        analytics: const NoOpAnalytics(),
        cocoaPods: null,
        extensionBuildManager: recorder,
        featureFlags: featureFlags,
        gradleUtils: null,
        linuxPlatform: linuxPlatform,
        plistParser: FakePlistParser(),
        releaseMode: false,
        templatePathProvider: templatePathProvider,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
      );

      final customOnlyRecorder = _RecordingInjectBuildManager(logger: logger);
      await runTooling(
        FlutterProject.fromDirectoryTest(
          _createAppWithPlugins(fileSystem, appPath: '/workspace/custom_only'),
        ),
        customOnlyRecorder,
      );
      expect(customOnlyRecorder.injectedProjects, hasLength(1));

      final Directory linuxAppDir = _createAppWithPlugins(
        fileSystem,
        appPath: '/workspace/linux_app',
      )..childDirectory('linux').createSync();
      final linuxRecorder = _RecordingInjectBuildManager(logger: logger);
      await runTooling(
        FlutterProject.fromDirectoryTest(linuxAppDir),
        linuxRecorder,
        linuxPlatform: true,
      );
      expect(linuxRecorder.injectedProjects, hasLength(1));

      final pluginRecorder = _RecordingInjectBuildManager(logger: logger);
      await runTooling(
        FlutterProject.fromDirectoryTest(
          _createAppWithPlugins(
            fileSystem,
            appPath: '/workspace/my_plugin',
            appName: 'my_plugin',
            isPlugin: true,
          ),
        ),
        pluginRecorder,
        linuxPlatform: true,
      );
      expect(pluginRecorder.injectedProjects, isEmpty);
    });

    test(
      'FlutterCommand.regeneratePlatformSpecificTooling forwards runner.extensionBuildManager',
      () async {
        Cache.disableLocking();
        addTearDown(Cache.enableLocking);
        final fileSystem = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final cache = Cache.test(
          flutterRoot: '/flutter',
          rootOverride: fileSystem.directory('/flutter'),
          fileSystem: fileSystem,
          logger: logger,
          platform: FakePlatform(),
          processManager: FakeProcessManager.any(),
        );
        final toolContext = FakeToolContext(cache: cache, fs: fileSystem, logger: logger);
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final FlutterProject project = FlutterProject.fromDirectoryTest(
          _createAppWithPlugins(fileSystem, appPath: '/workspace/cmd_app'),
        );
        final recorder = _RecordingInjectBuildManager(logger: logger);
        final runner = TestFlutterCommandRunner(
          extensionBuildManager: recorder,
          featureFlags: featureFlags,
          templatePathProvider: TemplatePathProvider(flutterRoot: cache.flutterRoot),
          toolContext: toolContext,
        );
        runner.addCommand(
          _RegenerateToolingTestCommand(targetProject: project, toolContext: toolContext),
        );
        await runner.run(<String>['regen-test']);
        expect(recorder.injectedProjects, hasLength(1));
      },
    );

    test(
      'CreateCommand --overwrite deletes stamps and pub-enabled create invokes injectPlugins',
      () async {
        Cache.disableLocking();
        addTearDown(Cache.enableLocking);
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final platform = FakePlatform(environment: <String, String>{});
        final processManager = FakeProcessManager.any();
        final cache = Cache.test(
          flutterRoot: 'flutter',
          rootOverride: fs.directory('flutter'),
          fileSystem: fs,
          logger: logger,
          platform: platform,
          processManager: processManager,
        );
        final config = Config.test(name: Config.kFlutterSettings, logger: logger);

        for (final filePath in <String>[
          fs.path.join('flutter', 'packages', 'flutter', 'pubspec.yaml'),
          fs.path.join('flutter', 'packages', 'flutter_driver', 'pubspec.yaml'),
          fs.path.join('flutter', 'packages', 'flutter_test', 'pubspec.yaml'),
          fs.path.join('flutter', 'bin', 'cache', 'artifacts', 'gradle_wrapper', 'wrapper'),
          fs.path.join('flutter', 'pubspec.lock'),
          fs.path.join('flutter', 'version'),
        ]) {
          final File file = fs.file(filePath)..createSync(recursive: true);
          if (filePath.endsWith('pubspec.yaml')) {
            file.writeAsStringSync('dependencies: {}\n');
          } else if (filePath.endsWith('pubspec.lock')) {
            file.writeAsStringSync('packages: {}\n');
          }
        }
        for (final templatePath in <String>[
          fs.path.join('flutter', 'packages', 'flutter_tools', 'templates', 'app'),
          fs.path.join('flutter', 'packages', 'flutter_tools', 'templates', 'app_integration_test'),
          fs.path.join('flutter', 'packages', 'flutter_tools', 'templates', 'app_test_widget'),
          fs.path.join('flutter', 'packages', 'flutter_tools', 'templates', 'app_shared'),
        ]) {
          fs.directory(templatePath).createSync(recursive: true);
          fs
              .directory(templatePath)
              .childFile('pubspec.yaml.tmpl')
              .writeAsStringSync('name: {{projectName}}\ndependencies: {}\n');
        }
        final Directory templateImagesDirectory = fs.directory('flutter_template_images')
          ..createSync(recursive: true);
        writePackageConfigFiles(
          directory: fs.directory(fs.path.join('flutter', 'packages', 'flutter_tools')),
          mainLibName: 'flutter_tools',
          packages: <String, String>{'flutter_template_images': templateImagesDirectory.path},
        );
        fs.file(
            fs.path.join(
              'flutter',
              'packages',
              'flutter_tools',
              'templates',
              'template_manifest.json',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('{"files":[]}');

        final Directory projectDir = fs.directory('my_app')..createSync(recursive: true);
        final Directory exampleDir = projectDir.childDirectory('example')
          ..createSync(recursive: true);
        final File rootStamp = projectDir.childFile(_kExtensionStampRelativePath)
          ..createSync(recursive: true)
          ..writeAsStringSync('stale-root');
        final File exampleStamp = exampleDir.childFile(_kExtensionStampRelativePath)
          ..createSync(recursive: true)
          ..writeAsStringSync('stale-example');

        final recorder = _RecordingInjectBuildManager(logger: logger);
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final toolContext = FakeToolContext(
          cache: cache,
          config: config,
          fs: fs,
          logger: logger,
          platform: platform,
          processManager: processManager,
        );

        Future<void> runCreate(List<String> args, {Pub pub = const ThrowingPub()}) {
          final command = CreateCommand(
            androidContext: FakeAndroidContext(),
            appleContext: FakeAppleContext(),
            extensionBuildManager: recorder,
            featureFlags: featureFlags,
            pub: pub,
            templatePathProvider: TemplatePathProvider(flutterRoot: cache.flutterRoot),
            templateRenderer: const MustacheTemplateRenderer(),
            toolContext: toolContext,
          );
          final CommandRunner<void> runner = createTestCommandRunner(
            command,
            null,
            toolContext,
            featureFlags,
            pub,
          );
          return runner.run(<String>['create', ...args]);
        }

        await runCreate(<String>['--no-pub', 'my_app']);
        expect(rootStamp.existsSync(), isTrue);
        expect(exampleStamp.existsSync(), isTrue);
        expect(recorder.deletedStampDirs, isEmpty);

        await runCreate(<String>['--no-pub', '--overwrite', 'my_app']);
        expect(rootStamp.existsSync(), isFalse);
        expect(exampleStamp.existsSync(), isFalse);
        expect(recorder.deletedStampDirs, hasLength(2));

        await runCreate(<String>['--overwrite', 'my_app'], pub: _FakeWritingPub());
        expect(recorder.injectedProjects, hasLength(1));
        expect(recorder.injectedProjects.single.directory.path, equals(projectDir.absolute.path));
      },
    );
  });
}
