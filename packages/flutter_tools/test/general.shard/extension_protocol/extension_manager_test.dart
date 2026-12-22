// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/context/tool_dependencies.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_kernel_compiler.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/experimental/project_extension_finder.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';

final class _ShutdownNotifyingService extends ToolExtensionService {
  @override
  String get namespace => 'lifecycle';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async => <String, ExtensionRpcHandler>{};

  @override
  Future<void> shutdown() async {
    sendNotification('lifecycle.shutdown', const <String, Object?>{'shuttingDown': true});
  }
}

final class _GatedLifecycleService extends ToolExtensionService {
  _GatedLifecycleService({
    this.handlers = const <String, ExtensionRpcHandler>{},
    this.initStartedPort,
    this.namespace = 'lifecycle',
    this.shutdownStartedPort,
  });

  final Map<String, ExtensionRpcHandler> handlers;
  final SendPort? initStartedPort;
  @override
  final String namespace;
  final SendPort? shutdownStartedPort;

  static Future<void> _waitForGate(SendPort? port) async {
    if (port == null) {
      return;
    }
    final gatePort = ReceivePort();
    port.send(gatePort.sendPort);
    await gatePort.first;
    gatePort.close();
  }

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    await _waitForGate(initStartedPort);
    return handlers;
  }

  @override
  Future<void> shutdown() => _waitForGate(shutdownStartedPort);
}

void _shutdownNotifyingEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_ShutdownNotifyingService()]),
  );
}

void _dummyExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[]);
}

void _linuxOnlyExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[],
    supportedPlatforms: const <String>{'linux'},
  );
}

final class _CountingProjectExtensionFinder extends ProjectExtensionFinder {
  _CountingProjectExtensionFinder({required super.fileSystem, required super.logger});

  int findCount = 0;

  @override
  Future<List<DiscoveredProjectExtension>> findProjectExtensions({
    bool includeWorkspaceMembers = false,
    Directory? startDirectory,
  }) {
    findCount++;
    return super.findProjectExtensions(
      includeWorkspaceMembers: includeWorkspaceMembers,
      startDirectory: startDirectory,
    );
  }
}

class _FakeExtensionKernelCompiler extends Fake implements ExtensionKernelCompiler {
  final compileAttempts = <String>[];
  final compiledExtensions = <String>[];
  final capabilityWrites = <String>[];
  final cachedKernels = <String, CompiledExtensionKernel>{};
  final failingCompiles = <String>{};
  final _latestBuildTokens = <String, String>{};
  int _compileCount = 0;

  Future<CompiledExtensionKernel> Function(DiscoveredProjectExtension extension)? onCompile;
  Future<void> Function(
    DiscoveredProjectExtension extension,
    ToolExtensionCapabilities capabilities,
    String buildToken,
  )?
  onWriteCapabilities;

  void invalidate(String extensionName) {
    cachedKernels.remove(extensionName);
  }

  @override
  Future<CompiledExtensionKernel> compile(DiscoveredProjectExtension extension) async {
    compileAttempts.add(extension.name);
    if (onCompile case final handler?) {
      return handler(extension);
    }
    if (failingCompiles.contains(extension.name)) {
      throw ExtensionCompileException('Simulated compile failure for ${extension.name}');
    }
    if (cachedKernels[extension.name] case final CompiledExtensionKernel cached) {
      return cached;
    }
    final token = 'token-${++_compileCount}';
    _latestBuildTokens[extension.name] = token;
    compiledExtensions.add(extension.name);
    final CompiledExtensionKernel kernel = (
      buildToken: token,
      cachedCapabilities: null,
      dillUri: Uri.file('/cache/${extension.name}.dill'),
    );
    cachedKernels[extension.name] = kernel;
    return kernel;
  }

  @override
  Future<void> writeCachedCapabilities(
    DiscoveredProjectExtension extension,
    ToolExtensionCapabilities capabilities, {
    required String buildToken,
  }) async {
    if (onWriteCapabilities case final handler?) {
      await handler(extension, capabilities, buildToken);
      return;
    }
    expect(buildToken, _latestBuildTokens[extension.name]);
    capabilityWrites.add(extension.name);
    final CompiledExtensionKernel? existing = cachedKernels[extension.name];
    cachedKernels[extension.name] = (
      buildToken: buildToken,
      cachedCapabilities: capabilities,
      dillUri: existing?.dillUri ?? Uri.file('/cache/${extension.name}.dill'),
    );
  }
}

class _FakeExtensionConnection extends Fake implements ExtensionConnection {
  _FakeExtensionConnection({required this.capabilities, String? extensionName})
    : extensionName = extensionName ?? ExtensionConnection.defaultExtensionName;

  @override
  final ToolExtensionCapabilities capabilities;

  @override
  final String extensionName;

  final requestedMethods = <String>[];
  final registeredRequestHandlers = <String, ExtensionRpcHandler>{};
  bool _disposed = false;

  @override
  bool get isDisposed => _disposed;

  @override
  void registerRequestHandler(String method, ExtensionRpcHandler handler) {
    registeredRequestHandlers[method] = handler;
  }

  @override
  Future<Object?> sendRequest(
    String method, {
    Object? params,
    Duration? timeout = const Duration(seconds: 5),
  }) async {
    requestedMethods.add(method);
    return null;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
  }
}

void _writeExtensionStub(Directory rootDir, String name) {
  rootDir
      .childDirectory(name)
      .childDirectory('extension')
      .childDirectory('flutter_tools')
      .childFile('extension.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync('Future<void> main(List<String> args, Object? message) async {}');
}

Directory _seedProjectExtensions(
  MemoryFileSystem fs,
  List<String> extensionNames, {
  String workspacePath = '/workspace',
  String appDirName = 'app',
}) {
  final Directory workspaceRoot = fs.directory(workspacePath)..createSync(recursive: true);
  final Directory projectDir = workspaceRoot.childDirectory(appDirName)
    ..createSync(recursive: true);
  final devDepsYaml = StringBuffer('name: $appDirName\ndev_dependencies:\n');
  final packages = <String, String>{};
  for (final name in extensionNames) {
    devDepsYaml.writeln('  $name:\n    path: ../$name');
    _writeExtensionStub(workspaceRoot, name);
    packages[name] = '../$name';
  }
  projectDir.childFile('pubspec.yaml').writeAsStringSync(devDepsYaml.toString());
  writePackageConfigFiles(
    directory: projectDir,
    mainLibName: appDirName,
    packages: packages,
    devDependencies: extensionNames,
  );
  return projectDir;
}

ExtensionUriSpawner _fakeSpawner(
  Map<String, ToolExtensionCapabilities> capabilitiesByName, {
  List<String>? spawnedExtensions,
  Map<String, _FakeExtensionConnection>? spawnedConnections,
  Set<String> failingExtensions = const <String>{},
}) {
  return (
    Uri entrypointUri, {
    required Logger logger,
    required Uri packageConfigUri,
    String? extensionName,
  }) async {
    final String name = extensionName!;
    spawnedExtensions?.add(name);
    if (failingExtensions.contains(name)) {
      throw StateError('Simulated spawn failure for $name');
    }
    final ToolExtensionCapabilities capabilities =
        capabilitiesByName[name] ?? (throw StateError('Unexpected extension "$name"'));
    final connection = _FakeExtensionConnection(capabilities: capabilities, extensionName: name);
    spawnedConnections?[name] = connection;
    return connection;
  };
}

void main() {
  group('ExtensionManager Integration', () {
    test('ExtensionManager loads extension compatible with hostPlatform', () async {
      final logger = BufferLogger.test();
      final manager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(logger: logger),
      );
      await manager.initialize(entryPoints: <ExtensionEntryPoint>[_dummyExtensionEntryPoint]);

      expect(manager.connections, hasLength(1));
      await manager.dispose();
      expect(manager.connections, isEmpty);
    });

    test('ExtensionManager filters out extension incompatible with hostPlatform', () async {
      final logger = BufferLogger.test();
      final manager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(
          logger: logger,
          os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_arm64),
        ),
      );
      await manager.initialize(entryPoints: <ExtensionEntryPoint>[_linuxOnlyExtensionEntryPoint]);

      expect(manager.connections, isEmpty);
      await manager.dispose();
    });

    const sampleCapabilities = <String, ToolExtensionCapabilities>{
      'diag_ext': ToolExtensionCapabilities(
        services: <String>['diagnostics'],
        supportedPlatforms: <String>{'linux'},
      ),
      'build_ext': ToolExtensionCapabilities(
        services: <String>['build'],
        supportedPlatforms: <String>{'linux'},
      ),
      'win_ext': ToolExtensionCapabilities(
        services: <String>['diagnostics'],
        supportedPlatforms: <String>{'windows'},
      ),
    };

    ExtensionManager createDiscoveredManager({
      required MemoryFileSystem fs,
      required BufferLogger logger,
      required _FakeExtensionKernelCompiler compiler,
      required Map<String, ToolExtensionCapabilities> capabilitiesByName,
      ProjectExtensionFinder? extensionFinder,
      List<String>? spawnedExtensions,
      Map<String, _FakeExtensionConnection>? spawnedConnections,
      Set<String> failingExtensions = const <String>{},
    }) {
      final manager = ExtensionManager(
        extensionFinder: extensionFinder ?? ProjectExtensionFinder(fileSystem: fs, logger: logger),
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        kernelCompiler: compiler,
        toolContext: FakeToolContext(logger: logger),
        uriSpawner: _fakeSpawner(
          capabilitiesByName,
          spawnedExtensions: spawnedExtensions,
          spawnedConnections: spawnedConnections,
          failingExtensions: failingExtensions,
        ),
      );
      addTearDown(manager.dispose);
      return manager;
    }

    test('discoverExtensions skips compilation/spawning and normalizes cwd cache keys', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory appA = _seedProjectExtensions(fs, const <String>[
        'diag_ext',
        'build_ext',
      ], appDirName: 'app_a');
      final Directory appB = _seedProjectExtensions(fs, const <String>[
        'win_ext',
      ], appDirName: 'app_b');
      fs.currentDirectory = appA;

      final compiler = _FakeExtensionKernelCompiler();
      final spawnedExtensions = <String>[];
      final ExtensionManager manager = createDiscoveredManager(
        fs: fs,
        logger: logger,
        compiler: compiler,
        capabilitiesByName: sampleCapabilities,
        spawnedExtensions: spawnedExtensions,
      );

      final List<DiscoveredProjectExtension> first = await manager.discoverExtensions();
      expect(first.map((DiscoveredProjectExtension e) => e.name), const <String>[
        'build_ext',
        'diag_ext',
      ]);
      expect(compiler.compiledExtensions, isEmpty);
      expect(spawnedExtensions, isEmpty);

      // Explicit startDir and unnormalized path resolve to the same cache entry as cwd.
      expect(await manager.discoverExtensions(startDir: appA), same(first));
      expect(
        await manager.discoverExtensions(startDir: fs.directory('${appA.path}/.')),
        same(first),
      );

      // Changing currentDirectory invalidates the implicit cwd lookup instead of returning stale results.
      fs.currentDirectory = appB;
      final List<DiscoveredProjectExtension> second = await manager.discoverExtensions();
      expect(second.map((DiscoveredProjectExtension e) => e.name), const <String>['win_ext']);
    });

    test(
      'discoverExtensions caches empty results and invalidates when package_config.json changes',
      () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final Directory projectDir = fs.directory('/workspace/app')..createSync(recursive: true);
        projectDir.childFile('pubspec.yaml').writeAsStringSync('name: app\n');
        fs.currentDirectory = projectDir;

        final finder = _CountingProjectExtensionFinder(fileSystem: fs, logger: logger);
        final ExtensionManager manager = createDiscoveredManager(
          fs: fs,
          logger: logger,
          compiler: _FakeExtensionKernelCompiler(),
          capabilitiesByName: sampleCapabilities,
          extensionFinder: finder,
        );

        // Missing package_config.json is cached as an empty result without rescanning.
        final List<DiscoveredProjectExtension> missingFirst = await manager.discoverExtensions();
        expect(missingFirst, isEmpty);
        expect(finder.findCount, 1);
        expect(await manager.discoverExtensions(), same(missingFirst));
        expect(finder.findCount, 1);

        // Creating an empty package_config.json invalidates the missing-config entry,
        // and the resulting empty list is cached while the file stays unchanged.
        writePackageConfigFiles(directory: projectDir, mainLibName: 'app');
        final List<DiscoveredProjectExtension> emptyFirst = await manager.discoverExtensions();
        expect(emptyFirst, isEmpty);
        expect(finder.findCount, 2);
        expect(await manager.discoverExtensions(), same(emptyFirst));
        expect(finder.findCount, 2);

        // Adding extensions rewrites package_config.json and invalidates the cached list.
        _seedProjectExtensions(fs, const <String>['diag_ext']);
        expect(
          (await manager.discoverExtensions()).map((DiscoveredProjectExtension e) => e.name),
          const <String>['diag_ext'],
        );
        expect(finder.findCount, 3);
        await manager.discoverExtensions();
        expect(finder.findCount, 3);

        _seedProjectExtensions(fs, const <String>['diag_ext', 'build_ext']);
        expect(
          (await manager.discoverExtensions()).map((DiscoveredProjectExtension e) => e.name),
          const <String>['build_ext', 'diag_ext'],
        );
        expect(finder.findCount, 4);
      },
    );

    test(
      'ensureInitialized caches cold .dill capabilities and disposes unsupported hosts',
      () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        fs.currentDirectory = _seedProjectExtensions(fs, const <String>[
          'diag_ext',
          'build_ext',
          'win_ext',
        ]);

        final compiler = _FakeExtensionKernelCompiler();
        final spawnedExtensions = <String>[];
        final spawnedConnections = <String, _FakeExtensionConnection>{};
        final ExtensionManager manager = createDiscoveredManager(
          fs: fs,
          logger: logger,
          compiler: compiler,
          capabilitiesByName: sampleCapabilities,
          spawnedExtensions: spawnedExtensions,
          spawnedConnections: spawnedConnections,
        );

        await manager.ensureInitialized(requiredServices: const <String>{'diagnostics'});
        expect(compiler.compiledExtensions, const <String>['build_ext', 'diag_ext', 'win_ext']);
        expect(spawnedExtensions, const <String>['build_ext', 'diag_ext', 'win_ext']);
        expect(compiler.capabilityWrites, const <String>['build_ext', 'diag_ext', 'win_ext']);
        expect(spawnedConnections['win_ext']!.isDisposed, isTrue);
        expect(spawnedConnections['build_ext']!.isDisposed, isFalse);
        expect(spawnedConnections['diag_ext']!.isDisposed, isFalse);
        expect(manager.connections.map((ExtensionConnection c) => c.extensionName), const <String>[
          'build_ext',
          'diag_ext',
        ]);
        expect(manager.diagnosticsExtensions, hasLength(1));
      },
    );

    test(
      'ensureInitialized reuses already-registered extensions on subsequent service requests',
      () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        fs.currentDirectory = _seedProjectExtensions(fs, const <String>['diag_ext', 'build_ext']);

        final compiler = _FakeExtensionKernelCompiler();
        final spawnedExtensions = <String>[];
        final ExtensionManager manager = createDiscoveredManager(
          fs: fs,
          logger: logger,
          compiler: compiler,
          capabilitiesByName: sampleCapabilities,
          spawnedExtensions: spawnedExtensions,
        );

        await manager.ensureInitialized(requiredServices: const <String>{'diagnostics'});
        await manager.ensureInitialized(requiredServices: const <String>{'config'});
        await manager.ensureInitialized(requiredServices: const <String>{'build'});
        expect(compiler.compiledExtensions, const <String>['build_ext', 'diag_ext']);
        expect(spawnedExtensions, const <String>['build_ext', 'diag_ext']);
      },
    );

    test('ensureInitialized filters warm cached kernels by host and requiredServices without recompiling', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      fs.currentDirectory = _seedProjectExtensions(fs, const <String>[
        'diag_ext',
        'build_ext',
        'win_ext',
      ]);

      final compiler = _FakeExtensionKernelCompiler();
      for (final MapEntry(:key, :value) in sampleCapabilities.entries) {
        compiler.cachedKernels[key] = (
          buildToken: 'warm-$key',
          cachedCapabilities: value,
          dillUri: Uri.file('/cache/$key.dill'),
        );
      }
      final spawnedExtensions = <String>[];
      final ExtensionManager warmManager = createDiscoveredManager(
        fs: fs,
        logger: logger,
        compiler: compiler,
        capabilitiesByName: sampleCapabilities,
        spawnedExtensions: spawnedExtensions,
      );

      await warmManager.ensureInitialized(requiredServices: const <String>{'diagnostics'});
      expect(compiler.compiledExtensions, isEmpty);
      expect(spawnedExtensions, const <String>['diag_ext']);
      expect(compiler.capabilityWrites, isEmpty);

      await warmManager.ensureInitialized(requiredServices: const <String>{'build'});
      expect(compiler.compiledExtensions, isEmpty);
      expect(spawnedExtensions, const <String>['diag_ext', 'build_ext']);
      expect(compiler.capabilityWrites, isEmpty);
    });

    test(
      'ensureInitialized caches capabilities in memory to skip repeated compile calls',
      () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        fs.currentDirectory = _seedProjectExtensions(fs, const <String>[
          'diag_ext',
          'build_ext',
          'win_ext',
          'cold_win_ext',
        ]);

        const capabilities = <String, ToolExtensionCapabilities>{
          ...sampleCapabilities,
          'cold_win_ext': ToolExtensionCapabilities(
            services: <String>['diagnostics'],
            supportedPlatforms: <String>{'windows'},
          ),
        };
        final compiler = _FakeExtensionKernelCompiler();
        for (final MapEntry(:key, :value) in sampleCapabilities.entries) {
          compiler.cachedKernels[key] = (
            buildToken: 'warm-$key',
            cachedCapabilities: value,
            dillUri: Uri.file('/cache/$key.dill'),
          );
        }
        final spawnedExtensions = <String>[];
        final ExtensionManager manager = createDiscoveredManager(
          fs: fs,
          logger: logger,
          compiler: compiler,
          capabilitiesByName: capabilities,
          spawnedExtensions: spawnedExtensions,
        );

        await manager.ensureInitialized(requiredServices: const <String>{'diagnostics'});
        expect(compiler.compileAttempts, const <String>[
          'build_ext',
          'cold_win_ext',
          'diag_ext',
          'win_ext',
        ]);
        expect(spawnedExtensions, const <String>['cold_win_ext', 'diag_ext']);

        // Repeated call with the same requiredServices does not invoke compile() again.
        compiler.compileAttempts.clear();
        await manager.ensureInitialized(requiredServices: const <String>{'diagnostics'});
        expect(compiler.compileAttempts, isEmpty);

        // Requesting a newly matched service only invokes compile() for that extension.
        await manager.ensureInitialized(requiredServices: const <String>{'build'});
        expect(compiler.compileAttempts, const <String>['build_ext']);
        expect(spawnedExtensions, const <String>['cold_win_ext', 'diag_ext', 'build_ext']);
      },
    );

    test('ensureInitialized recompiles and refreshes invalidated cache entries', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      fs.currentDirectory = _seedProjectExtensions(fs, const <String>['diag_ext', 'win_ext']);

      final compiler = _FakeExtensionKernelCompiler();
      for (final key in const <String>['diag_ext', 'win_ext']) {
        compiler.cachedKernels[key] = (
          buildToken: 'warm-$key',
          cachedCapabilities: sampleCapabilities[key],
          dillUri: Uri.file('/cache/$key.dill'),
        );
      }
      final spawnedExtensions = <String>[];
      final spawnedConnections = <String, _FakeExtensionConnection>{};
      final ExtensionManager manager = createDiscoveredManager(
        fs: fs,
        logger: logger,
        compiler: compiler,
        capabilitiesByName: sampleCapabilities,
        spawnedExtensions: spawnedExtensions,
        spawnedConnections: spawnedConnections,
      );

      compiler.invalidate('win_ext');
      await manager.ensureInitialized(requiredServices: const <String>{'diagnostics'});
      expect(compiler.compiledExtensions, const <String>['win_ext']);
      expect(spawnedExtensions, const <String>['diag_ext', 'win_ext']);
      expect(compiler.capabilityWrites, const <String>['win_ext']);
      expect(spawnedConnections['win_ext']!.isDisposed, isTrue);
      expect(manager.connections.map((ExtensionConnection c) => c.extensionName), const <String>[
        'diag_ext',
      ]);
    });

    test('ensureInitialized avoids unsolicited diagnostics/config getTitle RPCs outside requiredServices', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      fs.currentDirectory = _seedProjectExtensions(fs, const <String>['multi_ext']);

      final spawnedConnections = <String, _FakeExtensionConnection>{};
      final ExtensionManager manager = createDiscoveredManager(
        fs: fs,
        logger: logger,
        compiler: _FakeExtensionKernelCompiler(),
        capabilitiesByName: const <String, ToolExtensionCapabilities>{
          'multi_ext': ToolExtensionCapabilities(
            services: <String>['build', 'diagnostics', 'config'],
            supportedPlatforms: <String>{'linux'},
          ),
        },
        spawnedConnections: spawnedConnections,
      );

      await manager.ensureInitialized(requiredServices: const <String>{'build'});
      final _FakeExtensionConnection conn = spawnedConnections['multi_ext']!;
      expect(conn.requestedMethods, isEmpty);
      expect(
        conn.registeredRequestHandlers.containsKey(
          ToolExtensionService.getConfigurationValuesMethod,
        ),
        isTrue,
      );
      expect(() => manager.diagnosticsExtensions, throwsAssertionError);
      expect(() => manager.configurationExtensions, throwsAssertionError);
      expect(() => manager.deviceExtensions, throwsAssertionError);

      await manager.ensureInitialized(requiredServices: const <String>{'diagnostics'});
      expect(conn.requestedMethods, const <String>['diagnostics.getTitle']);
      expect(manager.diagnosticsExtensions, hasLength(1));
      expect(() => manager.configurationExtensions, throwsAssertionError);
      expect(() => manager.deviceExtensions, throwsAssertionError);

      // Second diagnostics request does not re-fetch title; requesting config fetches config.getTitle once.
      await manager.ensureInitialized(requiredServices: const <String>{'diagnostics'});
      await manager.ensureInitialized(requiredServices: const <String>{'config'});
      expect(conn.requestedMethods, const <String>['diagnostics.getTitle', 'config.getTitle']);
      expect(manager.configurationExtensions, hasLength(1));
      expect(() => manager.deviceExtensions, throwsAssertionError);
    });

    test('ensureInitialized suppresses retries after compile and spawn failures while initializing siblings', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      fs.currentDirectory = _seedProjectExtensions(fs, const <String>[
        'compile_fail',
        'spawn_fail',
        'good_ext',
      ]);

      final compiler = _FakeExtensionKernelCompiler()..failingCompiles.add('compile_fail');

      final spawnedExtensions = <String>[];
      final ExtensionManager manager = createDiscoveredManager(
        fs: fs,
        logger: logger,
        compiler: compiler,
        capabilitiesByName: const <String, ToolExtensionCapabilities>{
          'good_ext': ToolExtensionCapabilities(
            services: <String>['build'],
            supportedPlatforms: <String>{'linux'},
          ),
        },
        spawnedExtensions: spawnedExtensions,
        failingExtensions: const <String>{'spawn_fail'},
      );

      await manager.ensureInitialized(requiredServices: const <String>{'build'});
      expect(manager.connections.map((ExtensionConnection c) => c.extensionName), const <String>[
        'good_ext',
      ]);
      expect(logger.warningText, contains('Failed to initialize tool extension "compile_fail"'));
      expect(logger.warningText, contains('Failed to initialize tool extension "spawn_fail"'));

      final int priorCompileAttempts = compiler.compileAttempts.length;
      final int priorCompileCount = compiler.compiledExtensions.length;
      final int priorSpawnCount = spawnedExtensions.length;
      await manager.ensureInitialized(requiredServices: const <String>{'build'});
      expect(compiler.compileAttempts, hasLength(priorCompileAttempts));
      expect(compiler.compiledExtensions, hasLength(priorCompileCount));
      expect(spawnedExtensions, hasLength(priorSpawnCount));
      expect(
        'Failed to initialize tool extension "compile_fail"'.allMatches(logger.warningText),
        hasLength(1),
      );
    });

    test(
      'ensureInitialized disposes spawned connection if writeCachedCapabilities throws',
      () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        fs.currentDirectory = _seedProjectExtensions(fs, const <String>['write_fail']);

        final compiler = _FakeExtensionKernelCompiler()
          ..onWriteCapabilities = (_, _, _) async => throw StateError('Simulated write failure');
        final spawnedConnections = <String, _FakeExtensionConnection>{};
        final ExtensionManager manager = createDiscoveredManager(
          fs: fs,
          logger: logger,
          compiler: compiler,
          capabilitiesByName: const <String, ToolExtensionCapabilities>{
            'write_fail': ToolExtensionCapabilities(
              services: <String>['build'],
              supportedPlatforms: <String>{'linux'},
            ),
          },
          spawnedConnections: spawnedConnections,
        );

        await manager.ensureInitialized(requiredServices: const <String>{'build'});
        expect(spawnedConnections['write_fail']!.isDisposed, isTrue);
        expect(manager.connections, isEmpty);
        expect(logger.warningText, contains('Failed to initialize tool extension "write_fail"'));
      },
    );

    test('dispose called mid-compile aborts without spawning isolate', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      fs.currentDirectory = _seedProjectExtensions(fs, const <String>['ext_a']);

      final compileStarted = Completer<void>();
      final releaseCompile = Completer<void>();
      final spawnedExtensions = <String>[];
      final ExtensionManager manager = createDiscoveredManager(
        fs: fs,
        logger: logger,
        compiler: _FakeExtensionKernelCompiler()
          ..onCompile = (DiscoveredProjectExtension ext) async {
            compileStarted.complete();
            await releaseCompile.future;
            return (
              buildToken: 'token-1',
              cachedCapabilities: null,
              dillUri: Uri.file('/cache/${ext.name}.dill'),
            );
          },
        capabilitiesByName: const <String, ToolExtensionCapabilities>{
          'ext_a': ToolExtensionCapabilities(
            services: <String>['build'],
            supportedPlatforms: <String>{'linux'},
          ),
        },
        spawnedExtensions: spawnedExtensions,
      );

      final Future<void> initFuture = manager.ensureInitialized();
      await compileStarted.future;
      final Future<void> disposeFuture = manager.dispose();
      releaseCompile.complete();
      await Future.wait<void>(<Future<void>>[initFuture, disposeFuture]);
      expect(spawnedExtensions, isEmpty);
      expect(manager.connections, isEmpty);
    });

    test(
      'dispose called mid-capability-write disposes connection without registering it',
      () async {
        final fs = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        fs.currentDirectory = _seedProjectExtensions(fs, const <String>['ext_a']);

        final writeStarted = Completer<void>();
        final releaseWrite = Completer<void>();
        final spawnedConnections = <String, _FakeExtensionConnection>{};
        final ExtensionManager manager = createDiscoveredManager(
          fs: fs,
          logger: logger,
          compiler: _FakeExtensionKernelCompiler()
            ..onWriteCapabilities = (_, _, _) async {
              writeStarted.complete();
              await releaseWrite.future;
            },
          capabilitiesByName: const <String, ToolExtensionCapabilities>{
            'ext_a': ToolExtensionCapabilities(
              services: <String>['build'],
              supportedPlatforms: <String>{'linux'},
            ),
          },
          spawnedConnections: spawnedConnections,
        );

        final Future<void> initFuture = manager.ensureInitialized();
        await writeStarted.future;
        final Future<void> disposeFuture = manager.dispose();
        releaseWrite.complete();
        await Future.wait<void>(<Future<void>>[initFuture, disposeFuture]);
        expect(spawnedConnections['ext_a']!.isDisposed, isTrue);
        expect(manager.connections, isEmpty);
      },
    );

    test('ensureInitialized forwards includeWorkspaceMembers at a Pub workspace root', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory workspaceDir = fs.directory('/workspace')..createSync(recursive: true);
      fs.currentDirectory = workspaceDir;

      workspaceDir.childFile('pubspec.yaml').writeAsStringSync('''
name: workspace_root
workspace:
  - packages/member_app
''');
      final Directory memberDir =
          workspaceDir.childDirectory('packages').childDirectory('member_app')
            ..createSync(recursive: true);
      memberDir.childFile('pubspec.yaml').writeAsStringSync('''
name: member_app
resolution: workspace
dev_dependencies:
  member_ext:
    path: ../../member_ext
''');
      _writeExtensionStub(workspaceDir, 'member_ext');

      writePackageConfigFiles(
        directory: workspaceDir,
        mainLibName: 'workspace_root',
        packages: <String, String>{'member_app': 'packages/member_app', 'member_ext': 'member_ext'},
      );

      final compiler = _FakeExtensionKernelCompiler();
      final manager = ExtensionManager(
        extensionFinder: ProjectExtensionFinder(fileSystem: fs, logger: logger),
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        kernelCompiler: compiler,
        toolContext: FakeToolContext(logger: logger),
        uriSpawner:
            (
              Uri entrypointUri, {
              required Logger logger,
              required Uri packageConfigUri,
              String? extensionName,
            }) async {
              return _FakeExtensionConnection(
                capabilities: const ToolExtensionCapabilities(
                  services: <String>['device'],
                  supportedPlatforms: <String>{'linux'},
                ),
                extensionName: extensionName,
              );
            },
      );

      // Project-targeted initialization at the workspace root does not load member extensions.
      await manager.ensureInitialized(
        requiredServices: const <String>{'device'},
        startDir: workspaceDir,
      );
      expect(manager.connections, isEmpty);
      expect(compiler.compiledExtensions, isEmpty);

      // Workspace/environment initialization unions member direct dependencies.
      await manager.ensureInitialized(
        includeWorkspaceMembers: true,
        requiredServices: const <String>{'device'},
        startDir: workspaceDir,
      );
      expect(manager.connections.map((ExtensionConnection c) => c.extensionName), const <String>[
        'member_ext',
      ]);
      expect(await manager.discoverExtensions(startDir: workspaceDir), isEmpty);

      await manager.dispose();
    });

    test('ensureInitialized skips spawning when tool extensions are disabled', () async {
      final logger = BufferLogger.test();
      var spawned = false;

      final disabledManager = ExtensionManager(
        featureFlags: TestFeatureFlags(),
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[
          (SendPort sendPort) {
            spawned = true;
            _dummyExtensionEntryPoint(sendPort);
          },
        ],
      );

      await disabledManager.ensureInitialized();
      expect(spawned, isFalse);
      expect(disabledManager.connections, isEmpty);
      await disabledManager.dispose();
    });

    test(
      'disable and initialize throw AssertionError when called after initialization has started',
      () async {
        final logger = BufferLogger.test();
        final manager = ExtensionManager(
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          toolContext: FakeToolContext(logger: logger),
        );
        await manager.ensureInitialized();
        expect(() => manager.disable(), throwsA(isA<AssertionError>()));
        await expectLater(
          manager.initialize(entryPoints: <ExtensionEntryPoint>[_dummyExtensionEntryPoint]),
          throwsA(isA<AssertionError>()),
        );
        await manager.dispose();
      },
    );

    test(
      'ToolDependencies.bootstrap registers extensionManager.dispose on shutdownHooks',
      () async {
        final logger = BufferLogger.test();
        final shutdownHooks = ShutdownHooks();
        final fs = MemoryFileSystem.test();
        final ToolDependencies deps = await ToolDependencies.bootstrap(
          analytics: const NoOpAnalytics(),
          botDetector: const FakeBotDetector(true),
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          flutterVersion: FakeFlutterVersion(),
          fs: fs,
          logger: logger,
          platform: FakePlatform(),
          processManager: FakeProcessManager.any(),
          shutdownHooks: shutdownHooks,
          stdio: FakeStdio(),
          templateRenderer: const MustacheTemplateRenderer(),
        );

        final ExtensionManager manager = deps.extensionManager;
        await manager.initialize(entryPoints: <ExtensionEntryPoint>[_shutdownNotifyingEntryPoint]);
        expect(manager.connections, hasLength(1));

        final shutdownEvents = <Map<String, Object?>>[];
        final StreamSubscription<Map<String, Object?>> sub = manager.connections.single
            .onNotification('lifecycle.shutdown')
            .listen(shutdownEvents.add);
        addTearDown(sub.cancel);

        await shutdownHooks.runShutdownHooks(logger);
        expect(manager.connections, isEmpty);
        expect(shutdownEvents, <Map<String, Object?>>[
          const <String, Object?>{'shuttingDown': true},
        ]);
      },
    );

    test('hostPlatformName maps built-in and custom darwin/non-darwin host platforms', () {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      expect(
        ExtensionManager(
          featureFlags: featureFlags,
          toolContext: FakeToolContext(
            logger: logger,
            os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_arm64),
          ),
        ).hostPlatformName,
        'macos',
      );
      expect(
        ExtensionManager(
          featureFlags: featureFlags,
          toolContext: FakeToolContext(
            logger: logger,
            os: FakeOperatingSystemUtils(hostPlatform: HostPlatform('darwin', .riscv64)),
          ),
        ).hostPlatformName,
        'macos',
      );
      expect(
        ExtensionManager(
          featureFlags: featureFlags,
          toolContext: FakeToolContext(
            logger: logger,
            os: FakeOperatingSystemUtils(hostPlatform: HostPlatform('freebsd', .x64)),
          ),
        ).hostPlatformName,
        'freebsd',
      );
    });

    test('dispose awaits in-flight ensureInitialized, shuts down spawned connection, and skips remaining entrypoints', () async {
      final logger = BufferLogger.test();
      final initStartedPort = ReceivePort();
      final shutdownStartedPort = ReceivePort();
      final secondEntryPointSpawnedPort = ReceivePort();
      addTearDown(initStartedPort.close);
      addTearDown(shutdownStartedPort.close);
      addTearDown(secondEntryPointSpawnedPort.close);

      final SendPort initStartedSendPort = initStartedPort.sendPort;
      final SendPort shutdownStartedSendPort = shutdownStartedPort.sendPort;
      final SendPort secondSpawnedSendPort = secondEntryPointSpawnedPort.sendPort;
      var secondEntryPointSpawned = false;
      secondEntryPointSpawnedPort.listen((Object? _) {
        secondEntryPointSpawned = true;
      });

      final manager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[
          (SendPort sendPort) {
            unawaited(
              ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
                _GatedLifecycleService(
                  initStartedPort: initStartedSendPort,
                  shutdownStartedPort: shutdownStartedSendPort,
                ),
              ]),
            );
          },
          (SendPort sendPort) {
            secondSpawnedSendPort.send(null);
            _dummyExtensionEntryPoint(sendPort);
          },
        ],
      );

      final Future<void> initFuture = manager.ensureInitialized();
      final initGateSendPort = await initStartedPort.first as SendPort;

      var disposeCompleted = false;
      final Future<void> disposeFuture = manager.dispose().then((_) {
        disposeCompleted = true;
      });

      expect(disposeCompleted, isFalse);
      expect(manager.diagnosticsExtensions, isEmpty);
      expect(manager.configurationExtensions, isEmpty);
      expect(manager.deviceExtensions, isEmpty);

      // Allow the in-flight entrypoint to finish initializing; dispose() must
      // then run its shutdown() hook before completing.
      initGateSendPort.send(null);
      final shutdownGateSendPort = await shutdownStartedPort.first as SendPort;
      expect(disposeCompleted, isFalse);
      shutdownGateSendPort.send(null);

      await Future.wait<void>(<Future<void>>[initFuture, disposeFuture]);
      expect(disposeCompleted, isTrue);
      expect(secondEntryPointSpawned, isFalse);
      expect(
        'ExtensionConnection spawning extension isolate...'.allMatches(logger.traceText),
        hasLength(1),
      );
      expect(manager.connections, isEmpty);
      expect(manager.isInitialized, isFalse);
    });

    test('ensureInitialized and initialize are no-ops after dispose begins or completes', () async {
      final logger = BufferLogger.test();
      final spawnedPort = ReceivePort();
      final shutdownStartedPort = ReceivePort();
      addTearDown(spawnedPort.close);
      addTearDown(shutdownStartedPort.close);
      final SendPort spawnedSendPort = spawnedPort.sendPort;
      final SendPort shutdownStartedSendPort = shutdownStartedPort.sendPort;
      var spawnCount = 0;
      spawnedPort.listen((Object? _) {
        spawnCount++;
      });
      void countingEntryPoint(SendPort sendPort) {
        spawnedSendPort.send(null);
        unawaited(
          ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
            _GatedLifecycleService(shutdownStartedPort: shutdownStartedSendPort),
          ]),
        );
      }

      final preDisposedManager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[countingEntryPoint],
      );

      await preDisposedManager.dispose();
      await preDisposedManager.ensureInitialized();
      await preDisposedManager.initialize(entryPoints: <ExtensionEntryPoint>[countingEntryPoint]);
      expect(spawnCount, 0);
      expect(preDisposedManager.connections, isEmpty);
      expect(preDisposedManager.isInitialized, isFalse);
      expect(preDisposedManager.deviceExtensions, isEmpty);

      final initializedManager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[countingEntryPoint],
      );

      await initializedManager.ensureInitialized();
      expect(spawnCount, 1);
      expect(initializedManager.connections, hasLength(1));
      expect(initializedManager.isInitialized, isTrue);

      final Future<void> disposeFuture = initializedManager.dispose();
      expect(initializedManager.connections, isEmpty);
      expect(initializedManager.isInitialized, isFalse);
      expect(initializedManager.diagnosticsExtensions, isEmpty);
      expect(initializedManager.configurationExtensions, isEmpty);
      expect(initializedManager.deviceExtensions, isEmpty);
      final shutdownGateSendPort = await shutdownStartedPort.first as SendPort;

      // Calling ensureInitialized() or initialize() while dispose() is in flight is a no-op.
      await initializedManager.ensureInitialized();
      await initializedManager.initialize(entryPoints: <ExtensionEntryPoint>[countingEntryPoint]);
      expect(spawnCount, 1);

      shutdownGateSendPort.send(null);
      await disposeFuture;
      expect(initializedManager.connections, isEmpty);
      expect(initializedManager.isInitialized, isFalse);

      // Calling ensureInitialized() or initialize() after dispose() completes is also a no-op.
      await initializedManager.ensureInitialized();
      await initializedManager.initialize(entryPoints: <ExtensionEntryPoint>[countingEntryPoint]);
      expect(spawnCount, 1);
      expect(initializedManager.connections, isEmpty);
      expect(initializedManager.isInitialized, isFalse);
    });

    test('dispose aborts in-flight service title fetching without leaking clients or skipping shutdown', () async {
      final logger = BufferLogger.test();
      final diagnosticsTitleStartedPort = ReceivePort();
      final configTitleCalledPort = ReceivePort();
      final shutdownStartedPort = ReceivePort();
      addTearDown(diagnosticsTitleStartedPort.close);
      addTearDown(configTitleCalledPort.close);
      addTearDown(shutdownStartedPort.close);

      final SendPort diagnosticsTitleStartedSendPort = diagnosticsTitleStartedPort.sendPort;
      final SendPort configTitleCalledSendPort = configTitleCalledPort.sendPort;
      final SendPort shutdownStartedSendPort = shutdownStartedPort.sendPort;
      var configTitleCalled = false;
      configTitleCalledPort.listen((Object? _) {
        configTitleCalled = true;
      });

      final manager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[
          (SendPort sendPort) {
            unawaited(
              ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
                _GatedLifecycleService(
                  namespace: DiagnosticsExtension.serviceNamespace,
                  handlers: <String, ExtensionRpcHandler>{
                    'getTitle': (Map<String, Object?> _) async {
                      await _GatedLifecycleService._waitForGate(diagnosticsTitleStartedSendPort);
                      return 'Gated Diagnostics';
                    },
                  },
                  shutdownStartedPort: shutdownStartedSendPort,
                ),
                _GatedLifecycleService(
                  namespace: ConfigurationExtension.serviceNamespace,
                  handlers: <String, ExtensionRpcHandler>{
                    'getTitle': (Map<String, Object?> _) async {
                      configTitleCalledSendPort.send(null);
                      return 'Gated Config';
                    },
                  },
                ),
                _GatedLifecycleService(namespace: DeviceService.serviceNamespace),
              ]),
            );
          },
        ],
      );

      final Future<void> initFuture = manager.ensureInitialized();
      final titleGateSendPort = await diagnosticsTitleStartedPort.first as SendPort;

      final Future<void> disposeFuture = manager.dispose();
      expect(manager.connections, isEmpty);
      expect(manager.diagnosticsExtensions, isEmpty);
      expect(manager.configurationExtensions, isEmpty);
      expect(manager.deviceExtensions, isEmpty);

      titleGateSendPort.send(null);
      final shutdownGateSendPort = await shutdownStartedPort.first as SendPort;
      expect(configTitleCalled, isFalse);
      expect(manager.diagnosticsExtensions, isEmpty);
      expect(manager.configurationExtensions, isEmpty);
      expect(manager.deviceExtensions, isEmpty);

      shutdownGateSendPort.send(null);
      await Future.wait<void>(<Future<void>>[initFuture, disposeFuture]);
      expect(configTitleCalled, isFalse);
      expect(manager.connections, isEmpty);
      expect(manager.diagnosticsExtensions, isEmpty);
      expect(manager.configurationExtensions, isEmpty);
      expect(manager.deviceExtensions, isEmpty);
      expect(manager.isInitialized, isFalse);
    });

    test('dispose completes cleanly when in-flight initialize throws and concurrent dispose calls await cleanup', () async {
      final logger = BufferLogger.test();
      final secondInitStartedPort = ReceivePort();
      final firstShutdownStartedPort = ReceivePort();
      addTearDown(secondInitStartedPort.close);
      addTearDown(firstShutdownStartedPort.close);

      final SendPort secondInitStartedSendPort = secondInitStartedPort.sendPort;
      final SendPort firstShutdownStartedSendPort = firstShutdownStartedPort.sendPort;

      final manager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(logger: logger),
      );

      final Future<void> initFuture = manager.initialize(
        entryPoints: <ExtensionEntryPoint>[
          (SendPort sendPort) {
            unawaited(
              ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
                _GatedLifecycleService(shutdownStartedPort: firstShutdownStartedSendPort),
              ]),
            );
          },
          (SendPort _) async {
            await _GatedLifecycleService._waitForGate(secondInitStartedSendPort);
            throw StateError('Simulated extension initialization failure.');
          },
        ],
      );
      final Future<void> initErrorExpectation = expectLater(
        initFuture,
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('Simulated extension initialization failure'),
          ),
        ),
      );

      final secondGateSendPort = await secondInitStartedPort.first as SendPort;
      expect(manager.connections, hasLength(1));

      var firstDisposeCompleted = false;
      var secondDisposeCompleted = false;
      final Future<void> firstDispose = manager.dispose().then((_) {
        firstDisposeCompleted = true;
      });
      final Future<void> secondDispose = manager.dispose().then((_) {
        secondDisposeCompleted = true;
      });

      // Unblock the failing second entrypoint so initialize() throws while dispose() is awaiting it.
      secondGateSendPort.send(null);
      await initErrorExpectation;

      // Both concurrent dispose() calls must still await disposal of the first connection.
      final firstShutdownGateSendPort = await firstShutdownStartedPort.first as SendPort;
      expect(firstDisposeCompleted, isFalse);
      expect(secondDisposeCompleted, isFalse);

      firstShutdownGateSendPort.send(null);
      await Future.wait<void>(<Future<void>>[firstDispose, secondDispose]);

      expect(firstDisposeCompleted, isTrue);
      expect(secondDisposeCompleted, isTrue);
      expect(manager.connections, isEmpty);
      expect(manager.isInitialized, isFalse);
    });
  });
}
