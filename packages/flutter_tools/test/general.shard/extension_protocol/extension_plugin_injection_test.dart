// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/cache.dart';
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
    this.injectPluginsError,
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

    test(
      'warns on malformed getPluginPlatforms responses without invoking injectPlugins',
      () async {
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
        }
      },
    );
  });

  group('ExtensionBuildManager.injectPlugins end-to-end and error handling', () {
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
      },
    );

    test('returns early without initializing when tool extensions feature flag is off', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory appDir = _createAppWithPlugins(fileSystem);
      appDir.childDirectory('tizen').createSync();
      final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);

      final flagOffManager = _CountingFakeExtensionManager();
      await ExtensionBuildManager(
        extensionManager: flagOffManager,
        featureFlags: TestFeatureFlags(),
        logger: logger,
      ).injectPlugins(project);
      expect(flagOffManager.ensureInitializedCalls, 0);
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
      'logs warnings and continues on init, getPluginPlatforms, and injectPlugins errors',
      () async {
        final fileSystem = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final Directory appDir = _createAppWithPlugins(fileSystem);
        appDir.childDirectory('tizen').createSync();
        final FlutterProject project = FlutterProject.fromDirectoryTest(appDir);
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);

        // 1. ensureInitialized failure logs a warning without throwing.
        await ExtensionBuildManager(
          extensionManager: _CountingFakeExtensionManager(
            initError: StateError('isolate startup failed'),
          ),
          featureFlags: featureFlags,
          logger: logger,
        ).injectPlugins(project);
        expect(logger.warningText, contains('isolate startup failed'));

        // 2. getPluginPlatforms RPC failure logs a warning without throwing.
        final failingPlatformsConn = _CountingFakeConnection(
          extensionName: 'broken_platforms_ext',
          getPluginPlatformsError: const ToolExtensionException('getPluginPlatforms crashed'),
        );
        await _createBuildManager(<ExtensionConnection>[
          failingPlatformsConn,
        ], logger).injectPlugins(project);
        expect(logger.warningText, contains('getPluginPlatforms crashed'));

        // 3. injectPlugins RPC failure logs a warning without throwing.
        final failingInjectConn = _CountingFakeConnection(
          extensionName: 'flaky_ext',
          platformsResult: <Object?>[
            ExtensionPluginPlatform(key: 'tizen', runnerDirectory: 'tizen').toMap(),
          ],
          injectPluginsError: const ToolExtensionException('temporary injection failure'),
        );
        await _createBuildManager(<ExtensionConnection>[
          failingInjectConn,
        ], logger).injectPlugins(project);
        expect(failingInjectConn.injectPluginsCalls, 1);
        expect(logger.warningText, contains('temporary injection failure'));
      },
    );
  });

  group('Host wiring: FlutterProject and FlutterCommand', () {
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
  });
}
