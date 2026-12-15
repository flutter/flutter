// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:isolate';

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/assemble.dart';
import 'package:flutter_tools/src/commands/build.dart';
import 'package:flutter_tools/src/commands/build_bundle.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/experimental/project_extension_finder.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

final class _RecordingExtensionBuildManager extends ExtensionBuildManager {
  _RecordingExtensionBuildManager()
    : super(
        extensionManager: ExtensionManager(
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          toolContext: FakeToolContext(),
        ),
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        logger: BufferLogger.test(),
      );

  Map<String, Object?>? lastBuildArgs;

  @override
  Future<ExtensionBuildResult> build({
    required BuildMode buildMode,
    required Uri flutterRoot,
    required String mainPath,
    required Uri outputDir,
    required Uri projectRoot,
    required Map<String, String> resolvedArtifacts,
    required String targetName,
  }) async {
    lastBuildArgs = <String, Object?>{
      'buildMode': buildMode,
      'flutterRoot': flutterRoot,
      'mainPath': mainPath,
      'outputDir': outputDir,
      'projectRoot': projectRoot,
      'resolvedArtifacts': resolvedArtifacts,
      'targetName': targetName,
    };
    return const ExtensionBuildResult(success: true);
  }
}

final class _TestBuildTarget extends BuildTarget {
  const _TestBuildTarget({
    required super.description,
    required this.name,
    this.artifacts = const <ExtensionArtifact>{},
    this.errorMessage,
    super.outputDir = '${BuiltInPlaceholders.outputDir}/custom',
    this.shouldSucceed = true,
    super.targetPlatform = 'linux-x64',
  });

  @override
  final String name;

  @override
  final Set<ExtensionArtifact> artifacts;

  final String? errorMessage;
  final bool shouldSucceed;

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    return shouldSucceed
        ? const ExtensionBuildResult(success: true)
        : ExtensionBuildResult(success: false, errorMessage: errorMessage ?? 'Build failed.');
  }
}

final class _TestAssembleTarget extends AssembleTarget {
  const _TestAssembleTarget({
    required super.description,
    required this.name,
    this.dependencies = const <String>[],
    this.depfiles = const <String>[],
    this.errorMessage,
    this.shouldSucceed = true,
    super.targetPlatform = 'linux-x64',
  });

  @override
  final String name;

  @override
  final List<String> dependencies;

  @override
  final List<String> depfiles;

  final String? errorMessage;
  final bool shouldSucceed;

  @override
  Future<ExtensionBuildResult> build(ExtensionAssembleContext context) async {
    return shouldSucceed
        ? const ExtensionBuildResult(success: true)
        : ExtensionBuildResult(success: false, errorMessage: errorMessage ?? 'Assemble failed.');
  }
}

final class _SucceedingBuildService extends BuildService {
  @override
  List<BuildTarget> get buildTargets => const <BuildTarget>[
    _TestBuildTarget(
      description: 'Hermetic custom build target.',
      name: 'custom-hermetic-build',
      outputDir: '${BuiltInPlaceholders.outputDir}/hermetic/${BuiltInPlaceholders.buildMode}',
    ),
    _TestBuildTarget(
      description: 'Hermetic platform-agnostic build target.',
      name: 'custom-agnostic-build',
      outputDir: '${BuiltInPlaceholders.outputDir}/agnostic/${BuiltInPlaceholders.buildMode}',
      targetPlatform: null,
    ),
  ];

  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[
    _TestAssembleTarget(
      description: 'Hermetic assemble-only target.',
      name: 'custom-hermetic-assemble-only',
    ),
  ];
}

void _succeedingBuildExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_SucceedingBuildService()],
    extensionName: 'hermetic_build_ext',
    supportedPlatforms: const <String>{'linux'},
  );
}

final class _FailingAndConflictingBuildService extends BuildService {
  @override
  List<BuildTarget> get buildTargets => const <BuildTarget>[
    _TestBuildTarget(
      description: 'Failing custom build target.',
      name: 'failing-build',
      shouldSucceed: false,
      errorMessage: 'Custom build compilation error.',
    ),
    _TestBuildTarget(
      description: 'Custom build target with custom embedder platform.',
      name: 'custom-platform-build',
      targetPlatform: 'custom-embedder-arm64',
      artifacts: <ExtensionArtifact>{BuiltInArtifacts.icuData},
    ),
    _TestBuildTarget(
      description: 'Custom build target with unsupported artifact.',
      name: 'unsupported-artifact-build',
      artifacts: <ExtensionArtifact>{ExtensionArtifact('unsupported-artifact')},
    ),
    _TestBuildTarget(description: 'Conflicting bundle target.', name: 'bundle'),
  ];

  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[
    _TestAssembleTarget(description: 'Conflicting copy_assets target.', name: 'copy_assets'),
    _TestAssembleTarget(
      description: 'Succeeding custom assemble target.',
      name: 'custom-assemble-target',
      depfiles: <String>['custom_assemble.d'],
    ),
    _TestAssembleTarget(
      description: 'Assemble target with unknown dependency.',
      name: 'unknown-dep-assemble-target',
      dependencies: <String>['non-existent-dep'],
    ),
    _TestAssembleTarget(
      description: 'Empty assemble target name that should be skipped.',
      name: '',
    ),
  ];
}

void _failingBuildExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_FailingAndConflictingBuildService()],
    extensionName: 'failing_extension',
    supportedPlatforms: const <String>{'linux'},
  );
}

final class _InvalidTargetBuildService extends ToolExtensionService {
  @override
  String get namespace => BuildService.serviceNamespace;

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      'getBuildTargets': (_) async => <Map<String, Object?>>[
        <String, Object?>{
          'description': 'Target with invalid name',
          'name': 'Invalid-Name',
          'outputDir': '{OUTPUT_DIR}',
          'targetPlatform': 'linux-x64',
        },
      ],
    };
  }
}

void _invalidTargetBuildExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_InvalidTargetBuildService()],
    extensionName: 'invalid_target_extension',
    supportedPlatforms: const <String>{'linux'},
  );
}

final class _FirstDuplicateBuildService extends BuildService {
  @override
  List<BuildTarget> get buildTargets => const <BuildTarget>[
    _TestBuildTarget(description: 'First extension shared target.', name: 'shared-target'),
  ];

  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[
    _TestAssembleTarget(
      description: 'First extension shared assemble target.',
      name: 'shared-assemble-target',
    ),
  ];
}

void _firstDuplicateExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_FirstDuplicateBuildService()],
    extensionName: 'first_extension',
    supportedPlatforms: const <String>{'linux'},
  );
}

final class _SecondDuplicateBuildService extends BuildService {
  @override
  List<BuildTarget> get buildTargets => const <BuildTarget>[
    _TestBuildTarget(
      description: 'Second extension shared target.',
      name: 'shared-target',
      shouldSucceed: false,
      errorMessage: 'Second connection should have been skipped.',
    ),
  ];

  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[
    _TestAssembleTarget(
      description: 'Second extension shared assemble target.',
      name: 'shared-assemble-target',
      shouldSucceed: false,
      errorMessage: 'Second connection should have been skipped.',
    ),
  ];
}

void _secondDuplicateExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_SecondDuplicateBuildService()],
    extensionName: 'second_extension',
    supportedPlatforms: const <String>{'linux'},
  );
}

final class _ThrowingQueryBuildService extends BuildService {
  @override
  List<BuildTarget> get buildTargets => throw StateError('Simulated getBuildTargets failure');

  @override
  List<AssembleTarget> get assembleTargets =>
      throw StateError('Simulated getAssembleTargets failure');
}

void _throwingQueryExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_ThrowingQueryBuildService()],
    supportedPlatforms: const <String>{'linux'},
  );
}

final class _DomainErrorBuildTarget extends BuildTarget {
  const _DomainErrorBuildTarget()
    : super(
        description: 'Custom target throwing ToolExtensionException',
        outputDir: '${BuiltInPlaceholders.outputDir}/custom_os',
        targetPlatform: 'linux-x64',
      );

  @override
  String get name => 'custom-os-bundle';

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    throw const ToolExtensionException('Custom compiler missing.');
  }
}

final class _DomainErrorBuildService extends BuildService {
  @override
  List<BuildTarget> get buildTargets => const <BuildTarget>[_DomainErrorBuildTarget()];
}

void _domainErrorBuildExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_DomainErrorBuildService()],
    extensionName: 'custom_build_ext',
    supportedPlatforms: const <String>{'linux'},
  );
}

void main() {
  setUpAll(() {
    Cache.disableLocking();
  });

  group('Tool Extensions Build Integration - Disabled', () {
    test('ExtensionBuildManager.getBuildTargets() and getAssembleTargets() return empty lists when feature flag disabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags();
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      final List<ExtensionBuildTarget> buildTargets = await buildManager.getBuildTargets();
      expect(buildTargets, isEmpty);
      final List<ExtensionAssembleTarget> assembleTargets = await buildManager.getAssembleTargets();
      expect(assembleTargets, isEmpty);

      await manager.dispose();
    });

    test(
      'ExtensionBuildManager.build() and assemble() return failure when feature flag disabled',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags();
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
          featureFlags: featureFlags,
        );
        final buildManager = ExtensionBuildManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          logger: logger,
        );

        final ExtensionBuildResult buildResult = await buildManager.build(
          buildMode: .debug,
          flutterRoot: Uri.parse('/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/build'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'custom-linux-build',
        );
        expect(buildResult.success, isFalse);
        expect(buildResult.errorMessage, 'Tool extensions are disabled.');

        final ExtensionBuildResult assembleResult = await buildManager.assemble(
          buildDir: Uri.parse('/.dart_tool/flutter_build'),
          buildMode: .debug,
          flutterRoot: Uri.parse('/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/build'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'custom-linux-assemble-only-debug',
        );
        expect(assembleResult.success, isFalse);
        expect(assembleResult.errorMessage, 'Tool extensions are disabled.');

        await manager.dispose();
      },
    );

    test('BuildCommand does not include custom subcommands when feature flag disabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags();
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      final command = BuildCommand(
        context: TestBuildCommandContext(
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          extensionBuildManager: buildManager,
          featureFlags: featureFlags,
          fs: MemoryFileSystem.test(),
          logger: logger,
          templateLocator: const TemplateLocator(flutterRoot: ''),
          templateRenderer: FakeTemplateRenderer(),
        ),
      );

      final CommandRunner<void> commandRunner = createTestCommandRunner(
        command,
        null,
        null,
        featureFlags,
      );
      try {
        await commandRunner.run(<String>['build', '-h']);
      } on ToolExit {
        // Expected to exit or print help.
      }

      expect(command.subcommands.containsKey('custom-linux-build'), isFalse);

      await manager.dispose();
    });
  });

  group('Tool Extensions Build Integration - Enabled', () {
    late MemoryFileSystem fs;
    late Cache cache;

    setUp(() {
      fs = MemoryFileSystem.test();
      fs.directory('/flutter').createSync(recursive: true);
      fs.file('/pubspec.yaml').createSync();
      fs.file('/lib/main.dart').createSync(recursive: true);
      cache = FakeCache(fileSystem: fs, flutterRoot: '/flutter');
    });

    test('ExtensionBuildManager.getBuildTargets() and getAssembleTargets() return custom targets when feature flag enabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      final List<ExtensionBuildTarget> buildTargets = await buildManager.getBuildTargets();
      expect(
        buildTargets.map((ExtensionBuildTarget t) => t.name),
        equals(<String>['custom-linux-build']),
      );
      expect(buildManager.cachedTargets, equals(buildTargets));

      final List<ExtensionAssembleTarget> assembleTargets = await buildManager.getAssembleTargets();
      expect(
        assembleTargets.map((ExtensionAssembleTarget t) => t.name),
        equals(<String>['custom-linux-assemble-only-debug']),
      );
      expect(buildManager.cachedAssembleTargets, equals(assembleTargets));
      expect(
        assembleTargets.single.dependencies,
        equals(<String>['copy_assets', 'kernel_snapshot_program']),
      );

      await manager.dispose();
    });

    test('ExtensionBuildManager.getBuildTargets() and getAssembleTargets() log warnings when querying targets from extension fails', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[_throwingQueryExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      final List<ExtensionBuildTarget> buildTargets = await buildManager.getBuildTargets();
      expect(buildTargets, isEmpty);
      expect(
        logger.warningText,
        contains('Failed to query build targets from extension "unknown_extension":'),
      );

      final List<ExtensionAssembleTarget> assembleTargets = await buildManager.getAssembleTargets();
      expect(assembleTargets, isEmpty);
      expect(
        logger.warningText,
        contains('Failed to query assemble targets from extension "unknown_extension":'),
      );

      await manager.dispose();
    });

    test('ExtensionBuildManager.build() and assemble() throw ArgumentError when directories are relative', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      await expectLater(
        () => buildManager.build(
          buildMode: .debug,
          flutterRoot: Uri.parse('/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/out'),
          projectRoot: Uri.parse('relative/path'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'custom-linux-build',
        ),
        throwsArgumentError,
      );

      await expectLater(
        () => buildManager.build(
          buildMode: .debug,
          flutterRoot: Uri.parse('relative/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/out'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'custom-linux-build',
        ),
        throwsArgumentError,
      );

      await expectLater(
        () => buildManager.build(
          buildMode: .debug,
          flutterRoot: Uri.parse('/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('relative/out'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'custom-linux-build',
        ),
        throwsArgumentError,
      );

      await expectLater(
        () => buildManager.assemble(
          buildDir: Uri.parse('relative/build'),
          buildMode: .debug,
          flutterRoot: Uri.parse('/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/out'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'custom-linux-assemble-only-debug',
        ),
        throwsArgumentError,
      );

      await expectLater(
        () => buildManager.assemble(
          buildDir: Uri.parse('/build'),
          buildMode: .debug,
          flutterRoot: Uri.parse('relative/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/out'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'custom-linux-assemble-only-debug',
        ),
        throwsArgumentError,
      );

      await manager.dispose();
    });

    test(
      'ExtensionBuildManager.build() and assemble() return failure for unknown target',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
          featureFlags: featureFlags,
        );
        final buildManager = ExtensionBuildManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          logger: logger,
        );

        final ExtensionBuildResult buildResult = await buildManager.build(
          buildMode: .debug,
          flutterRoot: Uri.parse('/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/out'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'non-existent-target',
        );
        expect(buildResult.success, isFalse);
        expect(
          buildResult.errorMessage,
          'No extension found to handle build target non-existent-target.',
        );

        final ExtensionBuildResult assembleResult = await buildManager.assemble(
          buildDir: Uri.parse('/build'),
          buildMode: .debug,
          flutterRoot: Uri.parse('/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/out'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'non-existent-assemble-target',
        );
        expect(assembleResult.success, isFalse);
        expect(
          assembleResult.errorMessage,
          'No extension found to handle assemble target non-existent-assemble-target.',
        );

        await manager.dispose();
      },
    );

    test(
      'ExtensionBuildManager deduplicates targets across multiple extension entrypoints in order',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[
            _firstDuplicateExtensionEntryPoint,
            _secondDuplicateExtensionEntryPoint,
          ],
          featureFlags: featureFlags,
        );
        final buildManager = ExtensionBuildManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          logger: logger,
        );

        final List<ExtensionBuildTarget> buildTargets = await buildManager.getBuildTargets();
        expect(buildTargets, hasLength(1));
        expect(buildTargets.first.name, 'shared-target');
        expect(buildTargets.first.description, 'First extension shared target.');
        expect(
          logger.warningText,
          contains(
            'Skipping duplicate build target "shared-target" from extension "second_extension" '
            '(already registered by extension "first_extension").',
          ),
        );

        final ExtensionBuildResult buildResult = await buildManager.build(
          buildMode: .debug,
          flutterRoot: Uri.parse('/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/out'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'shared-target',
        );
        expect(buildResult.success, isTrue);

        final List<ExtensionAssembleTarget> assembleTargets = await buildManager
            .getAssembleTargets();
        expect(assembleTargets, hasLength(1));
        expect(assembleTargets.first.name, 'shared-assemble-target');
        expect(assembleTargets.first.description, 'First extension shared assemble target.');
        expect(
          logger.warningText,
          contains(
            'Skipping duplicate assemble target "shared-assemble-target" from extension "second_extension" '
            '(already registered by extension "first_extension").',
          ),
        );

        final ExtensionBuildResult assembleResult = await buildManager.assemble(
          buildDir: Uri.parse('/build'),
          buildMode: .debug,
          flutterRoot: Uri.parse('/flutter'),
          mainPath: 'lib/main.dart',
          outputDir: Uri.parse('/out'),
          projectRoot: Uri.parse('/'),
          resolvedArtifacts: const <String, String>{},
          targetName: 'shared-assemble-target',
        );
        expect(assembleResult.success, isTrue);

        await manager.dispose();
      },
    );

    test(
      'ExtensionBuildManager logs warning when extension returns invalid build target name',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[_invalidTargetBuildExtensionEntryPoint],
          featureFlags: featureFlags,
        );
        final buildManager = ExtensionBuildManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          logger: logger,
        );

        final List<ExtensionBuildTarget> targets = await buildManager.getBuildTargets();
        expect(targets, isEmpty);
        expect(
          logger.warningText,
          contains(
            'Failed to query build targets from extension "invalid_target_extension": FormatException: Invalid "name" field: "Invalid-Name".',
          ),
        );

        await manager.dispose();
      },
    );

    test(
      'BuildCommand includes custom subcommand and can run it when feature flag enabled',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[_succeedingBuildExtensionEntryPoint],
          featureFlags: featureFlags,
        );
        final buildManager = ExtensionBuildManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          logger: logger,
        );
        final fakeArtifactManager = FakeExtensionArtifactManager();

        final command = BuildCommand(
          context: TestBuildCommandContext(
            artifacts: Artifacts.test(fileSystem: fs),
            buildSystem: TestBuildSystem.all(BuildResult(success: true)),
            cache: cache,
            extensionArtifactManager: fakeArtifactManager,
            extensionBuildManager: buildManager,
            featureFlags: featureFlags,
            fs: fs,
            logger: logger,
            processManager: FakeProcessManager.any(),
            templateLocator: const TemplateLocator(flutterRoot: ''),
            templateRenderer: FakeTemplateRenderer(),
          ),
        );

        final CommandRunner<void> commandRunner = createTestCommandRunner(
          command,
          null,
          null,
          featureFlags,
        );

        await commandRunner.run(<String>['build', 'custom-hermetic-build', '--no-pub']);
        await commandRunner.run(<String>['build', 'custom-agnostic-build', '--no-pub']);

        expect(command.subcommands.containsKey('custom-hermetic-build'), isTrue);
        expect(command.subcommands.containsKey('custom-agnostic-build'), isTrue);
        expect(command.subcommands.containsKey('custom-hermetic-assemble-only'), isFalse);
        expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isTrue);
        expect(fakeArtifactManager.requestedArtifactNames, isEmpty);
        expect(fakeArtifactManager.requestedExtensionName, 'hermetic_build_ext');

        await manager.dispose();
      },
    );

    test('AssembleCommand lazily queries extensions only for non-default targets and resolves dependencies', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      Target? builtTarget;
      final toolContext = FakeToolContext(
        artifacts: Artifacts.test(fileSystem: fs),
        cache: Cache.test(processManager: FakeProcessManager.any()),
        fs: fs,
        logger: logger,
        processManager: FakeProcessManager.any(),
      );

      final defaultCommand = AssembleCommand(
        context: TestAssembleCommandContext(
          buildSystem: TestBuildSystem.all(BuildResult(success: true), (
            Target target,
            Environment environment,
          ) {
            builtTarget = target;
          }),
          extensionBuildManager: buildManager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        ),
      );
      final CommandRunner<void> defaultRunner = createTestCommandRunner(defaultCommand);
      await defaultRunner.run(<String>[
        'assemble',
        '-o',
        '/out',
        '-d',
        'BuildMode=debug',
        'copy_assets',
      ]);
      expect(builtTarget?.name, equals('copy_assets'));
      // Built-in targets should not trigger extension isolate initialization.
      expect(buildManager.cachedTargets, isEmpty);
      expect(buildManager.cachedAssembleTargets, isEmpty);

      final customCommand = AssembleCommand(
        context: TestAssembleCommandContext(
          buildSystem: TestBuildSystem.all(BuildResult(success: true), (
            Target target,
            Environment environment,
          ) {
            builtTarget = target;
          }),
          extensionBuildManager: buildManager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        ),
      );
      final CommandRunner<void> customRunner = createTestCommandRunner(customCommand);
      await customRunner.run(<String>[
        'assemble',
        '-o',
        '/out',
        '-d',
        'BuildMode=debug',
        'custom-linux-assemble-only-debug',
      ]);

      expect(builtTarget, isNotNull);
      expect(builtTarget!.name, equals('custom-linux-assemble-only-debug'));
      expect(
        builtTarget!.dependencies.map((Target t) => t.name),
        equals(<String>['copy_assets', 'kernel_snapshot_program']),
      );

      await manager.dispose();
    });

    test('AssembleCommand executes extension target through FlutterBuildSystem', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[_succeedingBuildExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );
      final buildSystem = FlutterBuildSystem(
        fileSystem: fs,
        logger: logger,
        platform: FakePlatform(),
      );
      final command = AssembleCommand(
        context: TestAssembleCommandContext(
          buildSystem: buildSystem,
          extensionBuildManager: buildManager,
          featureFlags: featureFlags,
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(fileSystem: fs),
            cache: Cache.test(processManager: FakeProcessManager.any()),
            fs: fs,
            logger: logger,
            processManager: FakeProcessManager.any(),
          ),
        ),
      );
      final CommandRunner<void> runner = createTestCommandRunner(command);

      await runner.run(<String>[
        'assemble',
        '-o',
        '/out',
        '-d',
        'BuildMode=debug',
        'custom-hermetic-assemble-only',
      ]);

      expect(logger.traceText, contains('build succeeded.'));
      expect(fs.directory('/out').existsSync(), isTrue);

      await manager.dispose();
    });

    test('ExtensionBuildSubCommand forwards flutterRoot, outputDir, and resolvedArtifacts in build parameters', () async {
      final fakeBuildManager = _RecordingExtensionBuildManager();
      final fakeArtifactManager = FakeExtensionArtifactManager(
        downloadedArtifacts: const <String, ResolvedExtensionArtifact>{
          'custom-ext-artifact': ResolvedExtensionArtifact(path: '/cache/custom-ext-artifact'),
          'genSnapshot': ResolvedExtensionArtifact(path: '/cache/shadowed-gen-snapshot'),
          'undeclared-artifact': ResolvedExtensionArtifact(path: '/cache/undeclared'),
        },
      );
      final target = ExtensionBuildTarget(
        artifacts: const <ExtensionArtifact>{
          BuiltInArtifacts.genSnapshot,
          ExtensionArtifact('custom-ext-artifact'),
        },
        description: 'Custom hermetic build target.',
        name: 'custom-hermetic-build',
        outputDir:
            '${BuiltInPlaceholders.outputDir}/custom/${BuiltInPlaceholders.targetPlatform}/${BuiltInPlaceholders.buildMode}',
        targetPlatform: 'linux-x64',
      );

      final subCommand = ExtensionBuildSubCommand(
        target: target,
        context: TestBuildCommandContext(
          cache: cache,
          extensionArtifactManager: fakeArtifactManager,
          extensionBuildManager: fakeBuildManager,
          fs: fs,
          logger: BufferLogger.test(),
        ),
        verboseHelp: false,
      );

      final FlutterCommandResult result = await subCommand.runCommand();
      expect(result.exitStatus, ExitStatus.success);
      expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isTrue);
      expect(
        fakeArtifactManager.requestedArtifactNames,
        equals(const <String>{'custom-ext-artifact'}),
      );
      expect(fakeArtifactManager.requestedExtensionName, 'unknown_extension');
      expect(fakeArtifactManager.requestedTargetPlatforms, equals(const <String>{'linux-x64'}));

      expect(fakeBuildManager.lastBuildArgs, isNotNull);
      expect(fakeBuildManager.lastBuildArgs!['targetName'], equals('custom-hermetic-build'));
      expect(fakeBuildManager.lastBuildArgs!['flutterRoot'], equals(fs.directory('/flutter').uri));
      expect(
        fakeBuildManager.lastBuildArgs!['outputDir'],
        equals(fs.directory('/build/custom/linux-x64/release').uri),
      );
      expect(
        fakeBuildManager.lastBuildArgs!['resolvedArtifacts'],
        equals(const <String, String>{
          'custom-ext-artifact': '/cache/custom-ext-artifact',
          'genSnapshot': 'Artifact.genSnapshot.TargetPlatform.linux_x64.release',
        }),
      );
    });

    test('ExtensionBuildSubCommand resolves {OUTPUT_DIR} using custom build-dir from Config', () async {
      final buildManager = _RecordingExtensionBuildManager();
      final target = ExtensionBuildTarget(
        description: 'Custom hermetic build target.',
        name: 'custom-hermetic-build',
        outputDir:
            '${BuiltInPlaceholders.outputDir}/custom/${BuiltInPlaceholders.targetPlatform}/${BuiltInPlaceholders.buildMode}',
        targetPlatform: 'linux-x64',
      );
      final config = Config.test()..setValue('build-dir', 'custom_build_root');
      final subCommand = ExtensionBuildSubCommand(
        target: target,
        context: TestBuildCommandContext(
          cache: cache,
          config: config,
          extensionBuildManager: buildManager,
          fs: fs,
          logger: BufferLogger.test(),
        ),
        verboseHelp: false,
      );

      final FlutterCommandResult result = await subCommand.runCommand();
      expect(result.exitStatus, ExitStatus.success);
      expect(
        buildManager.lastBuildArgs!['outputDir'],
        equals(fs.directory('/custom_build_root/custom/linux-x64/release').uri),
      );
    });

    test(
      'ExtensionBuildSubCommand throws ToolExit when outputDir contains unsupported placeholder',
      () async {
        final buildManager = _RecordingExtensionBuildManager();
        final target = ExtensionBuildTarget(
          description: 'Custom hermetic build target.',
          name: 'custom-hermetic-build',
          outputDir: '${BuiltInPlaceholders.buildDir}/custom',
          targetPlatform: 'linux-x64',
        );
        final subCommand = ExtensionBuildSubCommand(
          target: target,
          context: TestBuildCommandContext(
            cache: cache,
            extensionBuildManager: buildManager,
            fs: fs,
            logger: BufferLogger.test(),
          ),
          verboseHelp: false,
        );

        await expectLater(
          subCommand.runCommand(),
          throwsToolExit(
            message: 'Unsupported placeholder "{BUILD_DIR}" in outputDir "{BUILD_DIR}/custom" for build target "custom-hermetic-build".',
          ),
        );
      },
    );

    test('BuildCommand preserves built-in subcommands on collision and throws ToolExit on failed extension build', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[_failingBuildExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      final command = BuildCommand(
        context: TestBuildCommandContext(
          artifacts: Artifacts.test(fileSystem: fs),
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          cache: cache,
          extensionBuildManager: buildManager,
          featureFlags: featureFlags,
          fs: fs,
          logger: logger,
          processManager: FakeProcessManager.any(),
          templateLocator: const TemplateLocator(flutterRoot: ''),
          templateRenderer: FakeTemplateRenderer(),
        ),
      );

      final CommandRunner<void> commandRunner = createTestCommandRunner(
        command,
        null,
        null,
        featureFlags,
      );

      await expectLater(
        () => commandRunner.run(<String>['build', 'failing-build', '--no-pub']),
        throwsToolExit(message: 'Build failed: Custom build compilation error.'),
      );

      await commandRunner.run(<String>['build', 'custom-platform-build', '--no-pub']);

      await expectLater(
        () => commandRunner.run(<String>['build', 'unsupported-artifact-build', '--no-pub']),
        throwsToolExit(
          message:
              'Requested artifact "unsupported-artifact" is not a built-in artifact and was not '
              "provided by the extension's ArtifactService for this host and target platform.",
        ),
      );

      expect(
        logger.warningText,
        contains(
          'Skipping custom build target "bundle" from extension "failing_extension" because a subcommand with that name already exists.',
        ),
      );
      expect(command.subcommands['bundle'], isA<BuildBundleCommand>());

      final assembleCommand = AssembleCommand(
        context: TestAssembleCommandContext(
          buildSystem: TestBuildSystem.all(BuildResult(success: true), (
            Target target,
            Environment environment,
          ) {
            target.dependencies;
            if (target is CompositeTarget) {
              final Target customTarget = target.dependencies.firstWhere(
                (Target t) => t.name == 'custom-assemble-target',
              );
              expect(customTarget.depfiles, equals(<String>['custom_assemble.d']));
            }
          }),
          extensionBuildManager: buildManager,
          featureFlags: featureFlags,
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(fileSystem: fs),
            cache: Cache.test(processManager: FakeProcessManager.any()),
            fs: fs,
            logger: logger,
            processManager: FakeProcessManager.any(),
          ),
        ),
      );
      final CommandRunner<void> assembleRunner = createTestCommandRunner(
        assembleCommand,
        null,
        null,
        featureFlags,
      );
      await assembleRunner.run(<String>[
        'assemble',
        '-o',
        '/out',
        '-d',
        'BuildMode=debug',
        'copy_assets',
        'custom-assemble-target',
      ]);
      expect(
        logger.warningText,
        contains(
          'Skipping custom assemble target "copy_assets" from extension "failing_extension" because a target with that name already exists.',
        ),
      );

      await expectLater(
        () => assembleRunner.run(<String>[
          'assemble',
          '-o',
          '/out',
          '-d',
          'BuildMode=debug',
          'unknown-dep-assemble-target',
        ]),
        throwsToolExit(
          message:
              'Target "non-existent-dep" required by "unknown-dep-assemble-target" from extension "failing_extension" not found. '
              'It might not be registered.',
        ),
      );

      await manager.dispose();
    });

    test('BuildCommand includes custom subcommand in help when feature flag enabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      final command = BuildCommand(
        context: TestBuildCommandContext(
          artifacts: Artifacts.test(fileSystem: fs),
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          cache: cache,
          extensionBuildManager: buildManager,
          featureFlags: featureFlags,
          fs: fs,
          logger: logger,
          processManager: FakeProcessManager.any(),
          templateLocator: const TemplateLocator(flutterRoot: ''),
          templateRenderer: FakeTemplateRenderer(),
        ),
      );

      final CommandRunner<void> commandRunner = createTestCommandRunner(
        command,
        null,
        null,
        featureFlags,
      );

      await commandRunner.run(<String>['build', '-h']);

      expect(command.subcommands.containsKey('custom-linux-build'), isTrue);

      await manager.dispose();
    });

    test(
      'BuildCommand registers and runs extension subcommand when extensionArtifactManager is null',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final manager = ExtensionManager(
          entryPoints: <ExtensionEntryPoint>[_succeedingBuildExtensionEntryPoint],
          featureFlags: featureFlags,
          toolContext: FakeToolContext(logger: logger),
        );
        addTearDown(manager.dispose);
        final buildManager = ExtensionBuildManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          logger: logger,
        );

        final command = BuildCommand(
          context: TestBuildCommandContext(
            artifacts: Artifacts.test(fileSystem: fs),
            buildSystem: TestBuildSystem.all(BuildResult(success: true)),
            cache: cache,
            extensionBuildManager: buildManager,
            featureFlags: featureFlags,
            fs: fs,
            logger: logger,
            processManager: FakeProcessManager.any(),
            templateLocator: const TemplateLocator(flutterRoot: ''),
            templateRenderer: FakeTemplateRenderer(),
          ),
        );

        final CommandRunner<void> commandRunner = createTestCommandRunner(
          command,
          null,
          null,
          featureFlags,
        );

        await commandRunner.run(<String>['build', 'custom-hermetic-build', '--no-pub']);
        expect(command.subcommands.containsKey('custom-hermetic-build'), isTrue);
      },
    );

    test('ExtensionBuildManager.build returns failed ExtensionBuildResult when build target throws ToolExtensionException', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[_domainErrorBuildExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      addTearDown(manager.dispose);

      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      final ExtensionBuildResult result = await buildManager.build(
        buildMode: .debug,
        flutterRoot: Uri.directory('/flutter'),
        mainPath: 'lib/main.dart',
        outputDir: Uri.directory('/project/build/custom_os'),
        projectRoot: Uri.directory('/project'),
        resolvedArtifacts: const <String, String>{},
        targetName: 'custom-os-bundle',
      );
      expect(result.success, isFalse);
      expect(result.errorMessage, 'Custom compiler missing.');
    });

    test('ExtensionBuildManager.build() and assemble() refresh cached targets when connectionGeneration advances', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final Directory projectDir = fs.directory('/workspace/app')..createSync(recursive: true);
      fs.currentDirectory = projectDir;
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: app
dev_dependencies:
  late_build_ext:
    path: ../late_build_ext
''');
      fs.directory('/workspace/late_build_ext/extension/flutter_tools').childFile('extension.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('Future<void> main(List<String> args, Object? message) async {}');

      final manager = ExtensionManager(
        extensionFinder: ProjectExtensionFinder(fileSystem: fs, logger: logger),
        featureFlags: featureFlags,
        toolContext: FakeToolContext(logger: logger),
        uriSpawner:
            (
              Uri entrypointUri, {
              required Logger logger,
              required Uri packageConfigUri,
              String? extensionName,
            }) => ExtensionConnection.spawn(
              _succeedingBuildExtensionEntryPoint,
              extensionName: extensionName,
              logger: logger,
            ),
      );
      addTearDown(manager.dispose);
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );

      // Prime empty caches at generation 0 before package_config.json exists.
      expect(await buildManager.getBuildTargets(), isEmpty);
      expect(await buildManager.getAssembleTargets(), isEmpty);

      // After pub get writes package_config.json, build() and assemble() must detect the
      // incremented connectionGeneration and reload targets instead of serving stale empty caches.
      writePackageConfigFiles(
        directory: projectDir,
        mainLibName: 'app',
        packages: const <String, String>{'late_build_ext': '../late_build_ext'},
        devDependencies: const <String>['late_build_ext'],
      );

      final ExtensionBuildResult buildResult = await buildManager.build(
        buildMode: .debug,
        flutterRoot: Uri.directory('/flutter'),
        mainPath: 'lib/main.dart',
        outputDir: Uri.directory('/out'),
        projectRoot: Uri.directory('/workspace/app'),
        resolvedArtifacts: const <String, String>{},
        targetName: 'custom-hermetic-build',
      );
      expect(buildResult.success, isTrue);

      final ExtensionBuildResult assembleResult = await buildManager.assemble(
        buildDir: Uri.directory('/build'),
        buildMode: .debug,
        flutterRoot: Uri.directory('/flutter'),
        mainPath: 'lib/main.dart',
        outputDir: Uri.directory('/out'),
        projectRoot: Uri.directory('/workspace/app'),
        resolvedArtifacts: const <String, String>{},
        targetName: 'custom-hermetic-assemble-only',
      );
      expect(assembleResult.success, isTrue);
    });

    test('AssembleCommand resolves custom extension artifacts and stampUri inputs for reachable assemble targets', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final Directory localSdkDir = fs.directory('/local/custom_sdk')..createSync(recursive: true);
      localSdkDir.childFile('libcustom.so').writeAsStringSync('sdk_binary');
      final File localSdkStamp = localSdkDir.childFile('.stamp')..writeAsStringSync('stamp_1');

      final resolvedArtifactsPort = ReceivePort();
      addTearDown(resolvedArtifactsPort.close);

      final manager = ExtensionManager(
        entryPoints: <ExtensionEntryPoint>[
          _createAssembleArtifactEntryPoint(
            localSdkUri: localSdkDir.uri,
            resolvedArtifactsPort: resolvedArtifactsPort.sendPort,
            stampUri: localSdkStamp.uri,
          ),
        ],
        featureFlags: featureFlags,
        toolContext: FakeToolContext(logger: logger),
      );
      addTearDown(manager.dispose);

      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );
      final toolContext = FakeToolContext(
        artifacts: Artifacts.test(fileSystem: fs),
        cache: cache,
        fs: fs,
        logger: logger,
        os: FakeOperatingSystemUtils(),
        platform: FakePlatform(),
        processManager: FakeProcessManager.any(),
      );
      final artifactManager = ExtensionArtifactManager(
        cacheDir: fs.directory('/assemble_cache'),
        extensionManager: manager,
        featureFlags: featureFlags,
        toolContext: toolContext,
      );
      final buildSystem = FlutterBuildSystem(
        fileSystem: fs,
        logger: logger,
        platform: FakePlatform(),
      );
      final command = AssembleCommand(
        context: TestAssembleCommandContext(
          buildSystem: buildSystem,
          extensionArtifactManager: artifactManager,
          extensionBuildManager: buildManager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        ),
      );
      final CommandRunner<void> runner = createTestCommandRunner(command);

      await runner.run(<String>[
        'assemble',
        '-o',
        '/out',
        '-d',
        'BuildMode=release',
        '--build-inputs',
        '/build_inputs.txt',
        'custom_artifact_assemble_target',
      ]);

      final Object? capturedArtifacts = await resolvedArtifactsPort.first;
      expect(capturedArtifacts, <String, Object?>{'custom_local_sdk': localSdkDir.path});
      final List<String> recordedInputs = fs
          .file('/build_inputs.txt')
          .readAsStringSync()
          .trim()
          .split('\n');
      expect(recordedInputs, contains(localSdkStamp.path));
      expect(recordedInputs, isNot(contains('/local/custom_sdk/libcustom.so')));
    });
  });
}

final class _AssembleCustomArtifactService extends ArtifactService {
  _AssembleCustomArtifactService(this._localSdkUri, this._stampUri);

  final Uri _localSdkUri;
  final Uri _stampUri;

  @override
  Future<List<ArtifactDependency>> listRequiredArtifacts({
    required String engineVersion,
    required HostPlatform hostPlatform,
    Set<String>? targetPlatforms,
  }) async {
    return <ArtifactDependency>[
      ArtifactDependency.local(
        localUri: _localSdkUri,
        name: 'custom_local_sdk',
        stampUri: _stampUri,
        hostPlatform: HostPlatform.linux_x64,
        targetPlatform: 'custom-embedder-arm64',
      ),
      ArtifactDependency.remote(
        name: 'unrequested_other_target_bin',
        sha256: 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
        url: Uri.parse('https://127.0.0.1:1/unreachable.zip'),
        hostPlatform: HostPlatform.linux_x64,
        targetPlatform: 'custom-embedder-arm64',
      ),
    ];
  }
}

final class _AssembleCustomArtifactTarget extends AssembleTarget {
  const _AssembleCustomArtifactTarget(this._resolvedArtifactsPort)
    : super(
        description: 'Assemble target consuming custom local SDK artifact',
        targetPlatform: 'custom-embedder-arm64',
      );

  final SendPort _resolvedArtifactsPort;

  @override
  String get name => 'custom_artifact_assemble_target';

  @override
  List<ExtensionSource> get inputs => const <ExtensionSource>[
    ExtensionSource.artifact(ExtensionArtifact('custom_local_sdk')),
  ];

  @override
  Future<ExtensionBuildResult> build(ExtensionAssembleContext context) async {
    _resolvedArtifactsPort.send(context.resolvedArtifacts);
    return const ExtensionBuildResult(success: true);
  }
}

final class _UnreachableAssembleTarget extends AssembleTarget {
  const _UnreachableAssembleTarget()
    : super(
        description: 'Unrequested assemble target referencing unreachable remote artifact',
        targetPlatform: 'custom-embedder-arm64',
      );

  @override
  String get name => 'unreachable_assemble_target';

  @override
  List<ExtensionSource> get inputs => const <ExtensionSource>[
    ExtensionSource.artifact(ExtensionArtifact('unrequested_other_target_bin')),
  ];

  @override
  Future<ExtensionBuildResult> build(ExtensionAssembleContext context) async {
    return const ExtensionBuildResult(success: true);
  }
}

final class _AssembleCustomBuildService extends BuildService {
  _AssembleCustomBuildService(this._resolvedArtifactsPort);

  final SendPort _resolvedArtifactsPort;

  @override
  List<AssembleTarget> get assembleTargets => <AssembleTarget>[
    _AssembleCustomArtifactTarget(_resolvedArtifactsPort),
    const _UnreachableAssembleTarget(),
  ];
}

ExtensionEntryPoint _createAssembleArtifactEntryPoint({
  required Uri localSdkUri,
  required SendPort resolvedArtifactsPort,
  required Uri stampUri,
}) {
  return (SendPort sendPort) {
    ToolExtensionEntryPoint.run(
      sendPort,
      <ToolExtensionService>[
        _AssembleCustomArtifactService(localSdkUri, stampUri),
        _AssembleCustomBuildService(resolvedArtifactsPort),
      ],
      extensionName: 'assemble_artifact_ext',
      supportedPlatforms: const <String>{'linux'},
    );
  };
}
