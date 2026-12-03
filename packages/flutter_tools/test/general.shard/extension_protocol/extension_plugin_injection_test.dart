// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/flutter_plugins.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/package_graph.dart';
import 'package:flutter_tools/src/project.dart';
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
        targetPlatform: 'custom-arm64',
      );

  @override
  final String name;

  @override
  final String? pluginPlatformKey;

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async =>
      const ExtensionBuildResult(success: true);
}

final class _TestPluginBuildService extends BuildService {
  _TestPluginBuildService({
    this.buildTargets = const <BuildTarget>[],
    this.pluginPlatforms = const <ExtensionPluginPlatform>{},
    this.onInject,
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
    this.platformsResult,
    this.getPluginPlatformsError,
    this.injectPluginsError,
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

  Error? initError;
  int ensureInitializedCalls = 0;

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

Directory _createAppWithPlugins(
  MemoryFileSystem fileSystem, {
  String appPath = '/workspace/my_app',
  String appName = 'my_app',
  Map<String, String> pathDependencies = const <String, String>{},
  Map<String, String> devPathDependencies = const <String, String>{},
  Map<String, String> pubCachePackages = const <String, String>{},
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

  final packages = <String, String>{
    ...pathDependencies,
    ...devPathDependencies,
    ...pubCachePackages,
  };
  writePackageConfigFiles(
    directory: appDir,
    mainLibName: appName,
    packages: packages,
    devDependencies: devPathDependencies.keys.toList(),
  );
  return appDir;
}

Directory _writePluginPackage(
  MemoryFileSystem fileSystem, {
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

ExtensionEntryPoint _createIsolatedBuildEntryPoint({
  required String extensionName,
  required Set<ExtensionPluginPlatform> pluginPlatforms,
  List<BuildTarget> buildTargets = const <BuildTarget>[],
  SendPort? injectedPort,
}) {
  return (SendPort sendPort) {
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
  };
}

void main() {
  group('BuildService.pluginPlatforms RPC and validation', () {
    test('returns declared pluginPlatforms and validates BuildTarget.pluginPlatformKey', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final extensionManager = ExtensionManager(
        entryPoints: <ExtensionEntryPoint>[
          _createIsolatedBuildEntryPoint(
            extensionName: 'elinux_ext',
            pluginPlatforms: <ExtensionPluginPlatform>{
              ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'elinux'),
              ExtensionPluginPlatform(key: 'custom_dart_only'),
            },
            buildTargets: const <BuildTarget>[
              _SimpleBuildTarget(name: 'elinux-app', pluginPlatformKey: 'linux'),
              _SimpleBuildTarget(name: 'custom-dart', pluginPlatformKey: 'custom_dart_only'),
            ],
          ),
        ],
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

      final List<ExtensionBuildTarget> targets = await buildManager.getBuildTargets();
      expect(
        targets.map((ExtensionBuildTarget t) => t.name),
        containsAll(<String>['elinux-app', 'custom-dart']),
      );

      final fileSystem = MemoryFileSystem.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      appDir.childDirectory('elinux').createSync();
      await buildManager.injectPlugins(FlutterProject.fromDirectoryTest(appDir));
      final stamp = json.decode(
        appDir.childFile(_kExtensionStampRelativePath).readAsStringSync(),
      ) as Map<String, Object?>;
      expect(
        ExtensionPluginPlatform.listFromJson(stamp['declaredPlatforms']),
        equals(<ExtensionPluginPlatform>[
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'elinux'),
        ]),
      );
    });

    test(
      'rejects BuildTarget.pluginPlatformKey not declared in non-empty pluginPlatforms',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final extensionManager = ExtensionManager(
          entryPoints: <ExtensionEntryPoint>[
            _createIsolatedBuildEntryPoint(
              extensionName: 'mismatch_ext',
              pluginPlatforms: <ExtensionPluginPlatform>{
                ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen'),
              },
              buildTargets: const <BuildTarget>[
                _SimpleBuildTarget(name: 'wrong-target', pluginPlatformKey: 'undeclared_os'),
              ],
            ),
          ],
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

        final List<ExtensionBuildTarget> targets = await buildManager.getBuildTargets();
        expect(targets, isEmpty);
        expect(logger.warningText, contains('undeclared_os'));
      },
    );

    test('allows BuildTarget.pluginPlatformKey standalone when pluginPlatforms is empty', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final extensionManager = ExtensionManager(
        entryPoints: <ExtensionEntryPoint>[
          _createIsolatedBuildEntryPoint(
            extensionName: 'standalone_ext',
            pluginPlatforms: const <ExtensionPluginPlatform>{},
            buildTargets: const <BuildTarget>[
              _SimpleBuildTarget(name: 'standalone-target', pluginPlatformKey: 'custom_os'),
            ],
          ),
        ],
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

      final List<ExtensionBuildTarget> targets = await buildManager.getBuildTargets();
      expect(targets, hasLength(1));
      expect(targets.single.pluginPlatformKey, 'custom_os');
      expect(logger.warningText, isEmpty);
    });

    test(
      'rejects duplicate key and duplicate runnerDirectory in BuildService.pluginPlatforms',
      () async {
        final duplicateKeyService = _TestPluginBuildService(
          pluginPlatforms: <ExtensionPluginPlatform>{
            ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'elinux'),
            ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'embedded_linux'),
          },
        );
        final Map<String, ExtensionRpcHandler> duplicateKeyHandlers = await duplicateKeyService
            .initialize();
        await expectLater(
          () => duplicateKeyHandlers['getPluginPlatforms']!(const <String, Object?>{}),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              contains('Duplicate plugin platform key'),
            ),
          ),
        );

        final duplicateRunnerService = _TestPluginBuildService(
          pluginPlatforms: <ExtensionPluginPlatform>{
            ExtensionPluginPlatform(key: 'foo_os', runnerDirectory: 'custom_runner'),
            ExtensionPluginPlatform(key: 'bar_os', runnerDirectory: 'CUSTOM_RUNNER'),
          },
        );
        final Map<String, ExtensionRpcHandler> duplicateRunnerHandlers =
            await duplicateRunnerService.initialize();
        await expectLater(
          () => duplicateRunnerHandlers['getPluginPlatforms']!(const <String, Object?>{}),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              contains('Duplicate plugin runner directory'),
            ),
          ),
        );
      },
    );
  });

  group('ExtensionBuildManager plugin platform validation', () {
    test('allows built-in key reuse with custom runnerDirectory and rejects reserved dirs, traversal, and overlapping runner paths', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      for (final runnerDir in <String>[
        'aosp',
        'elinux',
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
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'elinux').toMap(),
          ExtensionPluginPlatform(key: 'android', runnerDirectory: 'aosp').toMap(),
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
          ExtensionPluginPlatform(key: 'custom_linux', runnerDirectory: 'linux').toMap(),
          ExtensionPluginPlatform(key: 'custom_android', runnerDirectory: 'ANDROID').toMap(),
          ExtensionPluginPlatform(key: 'custom_macos', runnerDirectory: 'macos/sub').toMap(),
          ExtensionPluginPlatform(key: 'dot_tool_os', runnerDirectory: '.dart_tool').toMap(),
          ExtensionPluginPlatform(key: 'build_os', runnerDirectory: 'build').toMap(),
          ExtensionPluginPlatform(key: 'lib_os', runnerDirectory: 'LIB').toMap(),
          ExtensionPluginPlatform(key: 'test_os', runnerDirectory: 'test/runner').toMap(),
          const <String, Object?>{'key': 'escape_os', 'runnerDirectory': '../escape'},
          const <String, Object?>{'key': 'abs_os', 'runnerDirectory': '/etc/passwd'},
          const <String, Object?>{'key': 'backslash_os', 'runnerDirectory': r'a\b'},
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
      final extensionManager = _CountingFakeExtensionManager(
        connections: <ExtensionConnection>[connA, connB],
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: extensionManager,
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        logger: logger,
      );

      await buildManager.injectPlugins(FlutterProject.fromDirectoryTest(appDir));

      final stamp = json.decode(
        appDir.childFile(_kExtensionStampRelativePath).readAsStringSync(),
      ) as Map<String, Object?>;
      expect(
        ExtensionPluginPlatform.listFromJson(stamp['declaredPlatforms']),
        equals(<ExtensionPluginPlatform>[
          ExtensionPluginPlatform(key: 'android', runnerDirectory: 'aosp'),
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'elinux'),
          ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'my_linux'),
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen'),
          ExtensionPluginPlatform(key: 'tizen_tv', runnerDirectory: 'tizen_tv'),
        ]),
      );
      expect(logger.warningText, contains('conflicts with reserved project directory "linux"'));
      expect(logger.warningText, contains('conflicts with reserved project directory "android"'));
      expect(logger.warningText, contains('conflicts with reserved project directory "macos"'));
      expect(
        logger.warningText,
        contains('conflicts with reserved project directory ".dart_tool"'),
      );
      expect(logger.warningText, contains('conflicts with reserved project directory "build"'));
      expect(logger.warningText, contains('conflicts with reserved project directory "lib"'));
      expect(logger.warningText, contains('conflicts with reserved project directory "test"'));
      expect(logger.warningText, contains('../escape'));
      expect(logger.warningText, contains('/etc/passwd'));
      expect(logger.warningText, contains(r'a\b'));
      expect(logger.warningText, contains('overlaps with "elinux" claimed by extension "ext_a"'));
      expect(logger.warningText, contains('overlaps with "tizen" claimed by extension "ext_a"'));
    });
  });

  group('ExtensionBuildManager.injectPlugins end-to-end and stamp caching', () {
    test('invokes RPC only for existing runner dirs with resolved plugins and absolute URIs (including built-in key reuse)', () async {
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
      // Intentionally do NOT create appDir/missing_runner.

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

      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final extensionManager = ExtensionManager(
        entryPoints: <ExtensionEntryPoint>[
          _createIsolatedBuildEntryPoint(
            extensionName: 'elinux_ext',
            pluginPlatforms: <ExtensionPluginPlatform>{
              ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'elinux'),
              ExtensionPluginPlatform(key: 'custom_os', runnerDirectory: 'missing_runner'),
            },
            injectedPort: receivedPort.sendPort,
          ),
        ],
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

      await buildManager.injectPlugins(relativeProject, releaseMode: true);
      await firstContextReceived.future;
      // Shutting down the isolate flushes any pending isolate messages cleanly.
      await extensionManager.dispose();

      expect(receivedContexts, hasLength(1));
      final ExtensionPluginInjectionContext context = receivedContexts.single;
      expect(context.pluginPlatformKey, 'linux');
      expect(context.releaseMode, isTrue);
      expect(context.runnerDirectory, equals(appDir.childDirectory('elinux').absolute.uri));
      expect(context.project.directory, equals(appDir.absolute.uri));
      expect(context.project.buildDirectory, equals(appDir.childDirectory('build').absolute.uri));
      // Dev dependency excluded in releaseMode.
      expect(context.plugins.map((ExtensionPlugin p) => p.name), equals(<String>['linux_sensor']));
      expect(context.plugins.single.configuration['pluginClass'], 'LinuxSensorPlugin');
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isTrue);
    });

    test('warm hit skips isolate initialization and makes zero RPC calls across fresh managers (including empty declaredPlatforms)', () async {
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

      // Cold run populates stamp.
      await buildManager1.injectPlugins(project);
      expect(manager1.ensureInitializedCalls, 1);
      expect(conn1.getPluginPlatformsCalls, 1);
      expect(conn1.injectPluginsCalls, 1);

      // Warm run on same ExtensionBuildManager makes zero additional RPC calls.
      await buildManager1.injectPlugins(project);
      expect(manager1.ensureInitializedCalls, 1);
      expect(conn1.getPluginPlatformsCalls, 1);
      expect(conn1.injectPluginsCalls, 1);

      // Warm run on brand-new ExtensionBuildManager (simulating new CLI process)
      // makes zero ensureInitialized calls and zero RPC calls.
      final conn2 = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
        ],
      );
      final manager2 = _CountingFakeExtensionManager(connections: <ExtensionConnection>[conn2]);
      final buildManager2 = ExtensionBuildManager(
        extensionManager: manager2,
        featureFlags: featureFlags,
        logger: logger,
      );

      await buildManager2.injectPlugins(project);
      expect(manager2.ensureInitializedCalls, 0);
      expect(conn2.getPluginPlatformsCalls, 0);
      expect(conn2.injectPluginsCalls, 0);

      // Projects with zero BuildService extensions still write an empty
      // declaredPlatforms stamp so subsequent runs skip ensureInitialized().
      final Directory noBuildExtDir = _createAppWithPlugins(
        fileSystem,
        appPath: '/workspace/no_build_ext',
      );
      final FlutterProject noBuildExtProject = FlutterProject.fromDirectoryTest(noBuildExtDir);
      final emptyManager1 = _CountingFakeExtensionManager();
      await ExtensionBuildManager(
        extensionManager: emptyManager1,
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(noBuildExtProject);
      expect(emptyManager1.ensureInitializedCalls, 1);
      expect(noBuildExtDir.childFile(_kExtensionStampRelativePath).existsSync(), isTrue);

      final emptyManager2 = _CountingFakeExtensionManager();
      await ExtensionBuildManager(
        extensionManager: emptyManager2,
        featureFlags: featureFlags,
        logger: logger,
      ).injectPlugins(noBuildExtProject);
      expect(emptyManager2.ensureInitializedCalls, 0);
    });

    test('invalidates stamp on package_config.json (with .dill.stamp present), local path plugin pubspec, new runner dir, releaseMode, and .dill.stamp changes', () async {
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
      final Directory pubCachePluginDir = _writePluginPackage(
        fileSystem,
        path: '/home/user/.pub-cache/hosted/pub.dev/cached_plugin-1.0.0',
        name: 'cached_plugin',
        platforms: const <String, Map<String, Object?>>{
          'tizen': <String, Object?>{'pluginClass': 'CachedV1'},
        },
      );
      final Directory appDir = _createAppWithPlugins(
        fileSystem,
        pathDependencies: <String, String>{'local_plugin': localPluginDir.path},
        pubCachePackages: <String, String>{'cached_plugin': pubCachePluginDir.path},
      );
      appDir.childDirectory('tizen').createSync();
      // Custom-only project: NO .flutter-plugins-dependencies file, and .dill.stamp ALREADY exists.
      final File dillStamp = appDir.childFile(_kDillStampRelativePath)
        ..createSync(recursive: true)
        ..writeAsStringSync('{"buildToken":"v1"}');
      final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);

      final conn = _CountingFakeConnection(
        extensionName: 'tizen_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
          ExtensionPluginPlatform(key: 'elinux', runnerDirectory: 'elinux').toMap(),
        ],
      );
      final extensionManager = _CountingFakeExtensionManager(
        connections: <ExtensionConnection>[conn],
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        logger: logger,
      );

      // 1. Cold run -> injects tizen only (elinux dir does not exist yet).
      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 1);

      // 2. Editing a .pub-cache package pubspec does NOT invalidate stamp.
      pubCachePluginDir.childFile('pubspec.yaml').writeAsStringSync('name: cached_plugin\n');
      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 1);

      // 3. Editing package_config.json when .dill.stamp ALREADY exists invalidates stamp!
      final File packageConfigFile = appDir
          .childDirectory('.dart_tool')
          .childFile('package_config.json');
      packageConfigFile.writeAsStringSync('${packageConfigFile.readAsStringSync()}\n');
      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 2);

      // 4. Editing a local path: plugin's pubspec.yaml invalidates stamp!
      _writePluginPackage(
        fileSystem,
        path: localPluginDir.path,
        name: 'local_plugin',
        platforms: const <String, Map<String, Object?>>{
          'tizen': <String, Object?>{'pluginClass': 'LocalV2'},
        },
      );
      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 3);
      expect(
        conn.receivedInjectionContexts.last.plugins.single.configuration['pluginClass'],
        'LocalV2',
      );

      // 5. Creating a new runner directory (<project>/elinux) invalidates stamp!
      appDir.childDirectory('elinux').createSync();
      await buildManager.injectPlugins(project);
      // Both tizen and elinux are injected on this miss (+2 calls).
      expect(conn.injectPluginsCalls, 5);

      // 6. Changing releaseMode invalidates stamp!
      await buildManager.injectPlugins(project, releaseMode: true);
      expect(conn.injectPluginsCalls, 7);

      // 7. Editing .dill.stamp invalidates stamp!
      dillStamp.writeAsStringSync('{"buildToken":"v2"}');
      await buildManager.injectPlugins(project, releaseMode: true);
      expect(conn.injectPluginsCalls, 9);

      // 8. Editing .flutter-plugins-dependencies invalidates stamp!
      appDir.childFile('.flutter-plugins-dependencies').writeAsStringSync('{"plugins":{}}');
      await buildManager.injectPlugins(project, releaseMode: true);
      expect(conn.injectPluginsCalls, 11);
    });

    test('soft-fails on RPC, init, and malformed package_config errors without writing stamp and recovers on retry', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      appDir.childDirectory('tizen').createSync();
      final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);

      // Part A: injectPlugins RPC fails initially, warns without writing stamp, then recovers.
      final conn = _CountingFakeConnection(
        extensionName: 'flaky_ext',
        platformsResult: <Object?>[
          ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
        ],
        injectPluginsError: const ToolExtensionException('temporary injection failure'),
      );
      final extensionManager = _CountingFakeExtensionManager(
        connections: <ExtensionConnection>[conn],
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        logger: logger,
      );

      await buildManager.injectPlugins(project);
      expect(logger.warningText, contains('temporary injection failure'));
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);
      expect(conn.injectPluginsCalls, 1);

      conn.injectPluginsError = null;
      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 2);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isTrue);

      // Subsequent warm run makes zero RPC calls.
      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 2);

      // Part B: ensureInitialized failure soft-fails without writing stamp.
      buildManager.deletePluginsStamp(appDir);
      final brokenManager = _CountingFakeExtensionManager(
        initError: StateError('isolate startup failed'),
      );
      final brokenBuildManager = ExtensionBuildManager(
        extensionManager: brokenManager,
        featureFlags: featureFlags,
        logger: logger,
      );
      await brokenBuildManager.injectPlugins(project);
      expect(logger.warningText, contains('isolate startup failed'));
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);

      // Part C: getPluginPlatforms RPC failure soft-fails without writing stamp.
      final failingPlatformsConn = _CountingFakeConnection(
        extensionName: 'broken_platforms_ext',
        getPluginPlatformsError: const ToolExtensionException('getPluginPlatforms crashed'),
      );
      final failingPlatformsBuildManager = ExtensionBuildManager(
        extensionManager: _CountingFakeExtensionManager(
          connections: <ExtensionConnection>[failingPlatformsConn],
        ),
        featureFlags: featureFlags,
        logger: logger,
      );
      await failingPlatformsBuildManager.injectPlugins(project);
      expect(logger.warningText, contains('getPluginPlatforms crashed'));
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isFalse);

      // Part D: package_config.json with duplicate package names (PackageConfigError)
      // does not crash stamp hashing.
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
      await buildManager.injectPlugins(project);
      expect(conn.injectPluginsCalls, 3);
      expect(appDir.childFile(_kExtensionStampRelativePath).existsSync(), isTrue);
    });
  });

  group('Host wiring: FlutterProject and CreateCommand', () {
    test('FlutterProject.ensureReadyForPlatformSpecificTooling invokes extensionBuildManager.injectPlugins once for built-in and custom-only projects, and skips plugins', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final toolContext = FakeToolContext(fs: fileSystem, logger: logger);
      final featureFlags = TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true);
      final templatePathProvider = TemplatePathProvider(flutterRoot: toolContext.cache.flutterRoot);
      const templateRenderer = MustacheTemplateRenderer();

      // 1. Custom-only project (!anyPlatformEnabled).
      final Directory customOnlyDir = _createAppWithPlugins(
        fileSystem,
        appPath: '/workspace/custom_only',
      );
      final FlutterProject customOnlyProject = FlutterProject.fromDirectoryTest(customOnlyDir);
      final customOnlyRecorder = _RecordingInjectBuildManager(logger: logger);
      await customOnlyProject.ensureReadyForPlatformSpecificTooling(
        analytics: const NoOpAnalytics(),
        cocoaPods: null,
        extensionBuildManager: customOnlyRecorder,
        featureFlags: featureFlags,
        gradleUtils: null,
        plistParser: FakePlistParser(),
        releaseMode: false,
        templatePathProvider: templatePathProvider,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
      );
      expect(customOnlyRecorder.injectedProjects, hasLength(1));

      // 2. Built-in-enabled project (linuxPlatform: true) still invokes injectPlugins exactly once.
      final Directory linuxAppDir = _createAppWithPlugins(
        fileSystem,
        appPath: '/workspace/linux_app',
      );
      linuxAppDir.childDirectory('linux').createSync();
      final FlutterProject linuxProject = FlutterProject.fromDirectoryTest(linuxAppDir);
      final linuxRecorder = _RecordingInjectBuildManager(logger: logger);
      await linuxProject.ensureReadyForPlatformSpecificTooling(
        analytics: const NoOpAnalytics(),
        cocoaPods: null,
        extensionBuildManager: linuxRecorder,
        featureFlags: featureFlags,
        gradleUtils: null,
        linuxPlatform: true,
        plistParser: FakePlistParser(),
        releaseMode: false,
        templatePathProvider: templatePathProvider,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
      );
      expect(linuxRecorder.injectedProjects, hasLength(1));

      // 3. Plugin project (isPlugin: true) skips extension plugin injection.
      final Directory pluginDir = _createAppWithPlugins(
        fileSystem,
        appPath: '/workspace/my_plugin',
        appName: 'my_plugin',
        isPlugin: true,
      );
      final FlutterProject pluginProject = FlutterProject.fromDirectoryTest(pluginDir);
      final pluginRecorder = _RecordingInjectBuildManager(logger: logger);
      await pluginProject.ensureReadyForPlatformSpecificTooling(
        analytics: const NoOpAnalytics(),
        cocoaPods: null,
        extensionBuildManager: pluginRecorder,
        featureFlags: featureFlags,
        gradleUtils: null,
        linuxPlatform: true,
        plistParser: FakePlistParser(),
        releaseMode: false,
        templatePathProvider: templatePathProvider,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
      );
      expect(pluginRecorder.injectedProjects, isEmpty);
    });

    test(
      'deletePluginsStamp and CreateCommand --overwrite delete stamps for project and example dirs',
      () async {
        Cache.disableLocking();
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
        fs.file(
            fs.path.join(
              'flutter',
              'packages',
              'flutter_tools',
              '.dart_tool',
              'package_config.json',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync(
            json.encode(<String, Object>{
              'configVersion': 2,
              'packages': <Object>[
                <String, Object>{
                  'name': 'flutter_template_images',
                  'languageVersion': '2.8',
                  'rootUri': templateImagesDirectory.uri.toString(),
                  'packageUri': 'lib/',
                },
              ],
            }),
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

        // Without --overwrite, stamps are untouched.
        final commandWithoutOverwrite = CreateCommand(
          androidContext: FakeAndroidContext(),
          appleContext: FakeAppleContext(),
          extensionBuildManager: recorder,
          featureFlags: featureFlags,
          pub: const ThrowingPub(),
          templatePathProvider: TemplatePathProvider(flutterRoot: cache.flutterRoot),
          templateRenderer: const MustacheTemplateRenderer(),
          toolContext: toolContext,
        );
        final CommandRunner<void> runnerWithoutOverwrite = createTestCommandRunner(
          commandWithoutOverwrite,
          null,
          toolContext,
          featureFlags,
        );
        await runnerWithoutOverwrite.run(<String>['create', '--no-pub', 'my_app']);
        expect(rootStamp.existsSync(), isTrue);
        expect(exampleStamp.existsSync(), isTrue);
        expect(recorder.deletedStampDirs, isEmpty);

        // With --overwrite, stamps in both projectDir and exampleDir are deleted.
        final commandWithOverwrite = CreateCommand(
          androidContext: FakeAndroidContext(),
          appleContext: FakeAppleContext(),
          extensionBuildManager: recorder,
          featureFlags: featureFlags,
          pub: const ThrowingPub(),
          templatePathProvider: TemplatePathProvider(flutterRoot: cache.flutterRoot),
          templateRenderer: const MustacheTemplateRenderer(),
          toolContext: toolContext,
        );
        final CommandRunner<void> runnerWithOverwrite = createTestCommandRunner(
          commandWithOverwrite,
          null,
          toolContext,
          featureFlags,
        );
        await runnerWithOverwrite.run(<String>['create', '--no-pub', '--overwrite', 'my_app']);
        expect(rootStamp.existsSync(), isFalse);
        expect(exampleStamp.existsSync(), isFalse);
        expect(recorder.deletedStampDirs, hasLength(2));
      },
    );
  });
}
