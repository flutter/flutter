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
import 'package:flutter_tools/src/experimental/config.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/experimental/project_extension_finder.dart';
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

const _sampleAotSizeJson = '''
[
  {
    "l": "dart:core",
    "c": "RangeError",
    "n": "[Optimized] new RangeError.range",
    "s": 3920
  }
]
''';

final class _RecordingExtensionBuildManager extends ExtensionBuildManager {
  _RecordingExtensionBuildManager({this.resultToReturn = const ExtensionBuildResult()})
    : super(
        extensionManager: ExtensionManager(
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          toolContext: FakeToolContext(),
        ),
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        logger: BufferLogger.test(),
      );

  final ExtensionBuildResult resultToReturn;
  ExtensionBuildContext? lastBuildContext;
  String? lastTargetName;

  @override
  Future<ExtensionBuildResult> build({
    required ExtensionBuildContext context,
    required String targetName,
  }) async {
    lastBuildContext = context;
    lastTargetName = targetName;
    return resultToReturn;
  }
}

ExtensionBuildContext _testBuildContext({
  BuildMode buildMode = .debug,
  Uri? codeSizeDirectory,
  Uri? flutterRoot,
  String mainPath = '/lib/main.dart',
  Uri? outputDir,
  Uri? projectRoot,
  Uri? splitDebugInfo,
}) => ExtensionBuildContext(
  buildMode: buildMode,
  codeSizeDirectory: codeSizeDirectory,
  flutterRoot: flutterRoot ?? Uri.directory('/flutter'),
  mainPath: mainPath,
  outputDir: outputDir ?? Uri.directory('/out'),
  projectRoot: projectRoot ?? Uri.directory('/'),
  resolvedArtifacts: const <String, String>{},
  splitDebugInfo: splitDebugInfo,
  trackWidgetCreation: buildMode == BuildMode.debug,
  treeShakeIcons: buildMode.isPrecompiled,
);

ExtensionAssembleContext _testAssembleContext({
  Uri? buildDir,
  BuildMode buildMode = .debug,
  Map<String, Object?> configuration = const <String, Object?>{},
  Uri? flutterRoot,
  String mainPath = '/lib/main.dart',
  Uri? outputDir,
  Uri? projectRoot,
}) => ExtensionAssembleContext(
  buildDir: buildDir ?? Uri.directory('/build'),
  buildMode: buildMode,
  configuration: configuration,
  flutterRoot: flutterRoot ?? Uri.directory('/flutter'),
  mainPath: mainPath,
  outputDir: outputDir ?? Uri.directory('/out'),
  projectRoot: projectRoot ?? Uri.directory('/'),
  resolvedArtifacts: const <String, String>{},
  trackWidgetCreation: buildMode == BuildMode.debug,
  treeShakeIcons: buildMode.isPrecompiled,
);

(ExtensionManager, ExtensionBuildManager) _createTestBuildManager({
  required List<ExtensionEntryPoint> entryPoints,
  Config? config,
  TestFeatureFlags? featureFlags,
  BufferLogger? logger,
  Platform? platform,
}) {
  final BufferLogger resolvedLogger = logger ?? BufferLogger.test();
  final TestFeatureFlags resolvedFlags =
      featureFlags ?? TestFeatureFlags(isToolExtensionsEnabled: true);
  final manager = ExtensionManager(
    entryPoints: entryPoints,
    featureFlags: resolvedFlags,
    toolContext: FakeToolContext(config: config, logger: resolvedLogger, platform: platform),
  );
  final buildManager = ExtensionBuildManager(
    extensionManager: manager,
    featureFlags: resolvedFlags,
    logger: resolvedLogger,
  );
  return (manager, buildManager);
}

final class _TestBuildTarget extends BuildTarget {
  const _TestBuildTarget({
    required super.description,
    required this.name,
    this.artifacts = const <ExtensionArtifact>{},
    this.errorMessage,
    super.outputDir = '${BuiltInPlaceholders.outputDir}/custom',
    this.shouldSucceed = true,
    super.targetPlatforms = const <String>{'linux-x64'},
  });

  @override
  final String name;

  @override
  final Set<ExtensionArtifact> artifacts;

  final String? errorMessage;
  final bool shouldSucceed;

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    if (!shouldSucceed) {
      throw ToolExtensionException(errorMessage ?? 'Build failed.');
    }
    return const ExtensionBuildResult();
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
  Future<void> build(ExtensionAssembleContext context) async {
    if (!shouldSucceed) {
      throw ToolExtensionException(errorMessage ?? 'Assemble failed.');
    }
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
      targetPlatforms: <String>{},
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
      targetPlatforms: <String>{'custom-embedder-arm64'},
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
          'supportedBuildModes': const <String>['debug'],
          'targetPlatforms': const <String>['linux-x64'],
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

final class _TestConfigService extends ConfigurationExtension {
  @override
  String get title => 'Test Custom Embedder Configuration';

  @override
  Future<List<FeatureFlag>> getFeatureFlags() async => const <FeatureFlag>[
    FeatureFlag(
      help: 'Enable custom embedder support.',
      enabledByDefault: true,
      environmentOverride: 'CUSTOM_EMBEDDER_ENABLED',
      name: 'enable-custom-embedder',
    ),
  ];

  @override
  Future<List<ConfigOption>> getConfigurations() async => const <ConfigOption>[
    ConfigOption(
      aliases: <String>['legacy-custom-embedder-sdk'],
      help: 'Path to custom embedder SDK.',
      name: 'custom-embedder-sdk',
      value: '/default/sdk',
    ),
    ConfigOption(help: 'Unset optional profile path.', name: 'unset-embedder-profile'),
  ];
}

final class _SecondaryConfigService extends ConfigurationExtension {
  @override
  String get title => 'Secondary Embedder Configuration';

  @override
  Future<List<ConfigOption>> getConfigurations() async => const <ConfigOption>[
    ConfigOption(
      help: 'Path to secondary embedder SDK.',
      name: 'secondary-embedder-sdk',
      value: '/default/secondary-sdk',
    ),
  ];
}

final class _CapturingBuildTarget extends BuildTarget {
  const _CapturingBuildTarget(this._capturePort)
    : super(
        description: 'Capturing build target.',
        outputDir:
            '${BuiltInPlaceholders.outputDir}/captured/${BuiltInPlaceholders.targetPlatform}/${BuiltInPlaceholders.buildMode}',
        targetPlatforms: const <String>{'linux-x64', 'linux-arm64'},
      );

  final SendPort _capturePort;

  @override
  String get name => 'capturing-build';

  @override
  bool get supportsFlavors => true;

  @override
  bool get supportsSizeAnalysis => true;

  @override
  List<ExtensionFlag> get flags => const <ExtensionFlag>[
    ExtensionFlag(help: 'Sign the output bundle.', name: 'sign-bundle'),
    ExtensionFlag(help: 'Hidden internal flag.', hide: true, name: 'hidden-flag'),
    ExtensionFlag(
      deprecated: 'Use --sign-bundle instead.',
      help: 'Legacy signing flag.',
      name: 'legacy-sign',
    ),
    ExtensionFlag(help: 'Collides with built-in --pub.', name: 'pub'),
  ];

  @override
  List<ExtensionOption> get options => const <ExtensionOption>[
    ExtensionOption(
      help: 'Select bundle format.',
      name: 'bundle-format',
      allowed: <String>['ipk', 'tar'],
      defaultsTo: 'ipk',
    ),
    ExtensionOption(help: 'Optional label omitted when unset.', name: 'optional-label'),
    ExtensionOption(help: 'Hidden internal option.', hide: true, name: 'hidden-option'),
    ExtensionOption(
      deprecated: 'Use --bundle-format instead.',
      help: 'Legacy format option.',
      name: 'legacy-format',
    ),
    ExtensionOption(help: 'Collides with built-in --flavor.', name: 'flavor'),
  ];

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    _capturePort.send(context.toMap());
    return const ExtensionBuildResult();
  }
}

final class _CapturingAssembleTarget extends AssembleTarget {
  const _CapturingAssembleTarget(this._capturePort, {this.targetName = 'capturing-assemble'})
    : super(description: 'Capturing assemble target.', targetPlatform: 'linux-x64');

  final SendPort _capturePort;
  final String targetName;

  @override
  String get name => targetName;

  @override
  List<ExtensionSource> get inputs => <ExtensionSource>[
    ExtensionSource.pattern('${BuiltInPlaceholders.projectDir}/pubspec.yaml'),
  ];

  @override
  List<ExtensionSource> get outputs => <ExtensionSource>[
    ExtensionSource.pattern('${BuiltInPlaceholders.outputDir}/captured.out'),
  ];

  @override
  Future<void> build(ExtensionAssembleContext context) async {
    _capturePort.send(context.toMap());
  }
}

final class _CapturingBuildService extends BuildService {
  _CapturingBuildService(
    this._capturePort, {
    this.assembleTargetNames = const <String>['capturing-assemble', 'capturing-assemble-2'],
  });

  final SendPort _capturePort;
  final List<String> assembleTargetNames;

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[_CapturingBuildTarget(_capturePort)];

  @override
  List<AssembleTarget> get assembleTargets => <AssembleTarget>[
    for (final String targetName in assembleTargetNames)
      _CapturingAssembleTarget(_capturePort, targetName: targetName),
  ];
}

ExtensionEntryPoint _createCapturingExtensionEntryPoint(SendPort capturePort) {
  return (SendPort sendPort) {
    ToolExtensionEntryPoint.run(
      sendPort,
      <ToolExtensionService>[_TestConfigService(), _CapturingBuildService(capturePort)],
      extensionName: 'capturing_extension',
      supportedPlatforms: const <String>{'linux'},
    );
  };
}

ExtensionEntryPoint _createSecondaryCapturingExtensionEntryPoint(SendPort capturePort) {
  return (SendPort sendPort) {
    ToolExtensionEntryPoint.run(
      sendPort,
      <ToolExtensionService>[
        _SecondaryConfigService(),
        _CapturingBuildService(
          capturePort,
          assembleTargetNames: const <String>['secondary-capturing-assemble'],
        ),
      ],
      extensionName: 'secondary_extension',
      supportedPlatforms: const <String>{'linux'},
    );
  };
}

final class _DomainErrorBuildService extends BuildService {
  @override
  List<BuildTarget> get buildTargets => const <BuildTarget>[
    _TestBuildTarget(
      description: 'Custom target throwing ToolExtensionException',
      errorMessage: 'Custom compiler missing.',
      name: 'custom-os-bundle',
      outputDir: '${BuiltInPlaceholders.outputDir}/custom_os',
      shouldSucceed: false,
    ),
  ];

  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[
    _TestAssembleTarget(
      description: 'Assemble target with failing config.',
      name: 'config-error-assemble',
    ),
  ];
}

final class _FailingConfigService extends ConfigurationExtension {
  @override
  String get title => 'Failing Configuration';

  @override
  Future<List<FeatureFlag>> getFeatureFlags() async =>
      throw const ToolExtensionException('Config backend unavailable.');
}

void _domainErrorBuildExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_DomainErrorBuildService()],
    extensionName: 'custom_build_ext',
    supportedPlatforms: const <String>{'linux'},
  );
}

void _failingConfigExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_FailingConfigService(), _DomainErrorBuildService()],
    extensionName: 'failing_config_ext',
    supportedPlatforms: const <String>{'linux'},
  );
}

final class _FlakyConfigService extends ConfigurationExtension {
  int _attempts = 0;

  @override
  String get title => 'Flaky Configuration';

  @override
  Future<List<ConfigOption>> getConfigurations() async {
    _attempts += 1;
    if (_attempts == 1) {
      throw StateError('Transient RPC error');
    }
    return const <ConfigOption>[
      ConfigOption(help: 'Flaky SDK path.', name: 'flaky-sdk', value: '/opt/flaky'),
    ];
  }
}

final class _FlakyConfigBuildService extends BuildService {
  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[
    _TestAssembleTarget(
      description: 'Assemble target with flaky config.',
      name: 'flaky-config-assemble',
    ),
  ];
}

void _flakyConfigExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_FlakyConfigService(), _FlakyConfigBuildService()],
    extensionName: 'flaky_config_ext',
    supportedPlatforms: const <String>{'linux'},
  );
}

void main() {
  setUpAll(() {
    Cache.disableLocking();
  });

  group('Tool Extensions Build Integration - Disabled', () {
    test('ExtensionBuildManager.getBuildTargets() and getAssembleTargets() return empty lists when feature flag disabled', () async {
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: TestFeatureFlags(),
      );
      addTearDown(manager.dispose);

      expect(await buildManager.getBuildTargets(), isEmpty);
      expect(await buildManager.getAssembleTargets(), isEmpty);
    });

    test('ExtensionBuildManager.build() and assemble() throw ToolExtensionException when feature flag disabled', () async {
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: TestFeatureFlags(),
      );
      addTearDown(manager.dispose);

      await expectLater(
        () => buildManager.build(context: _testBuildContext(), targetName: 'custom-linux-build'),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            'Tool extensions are disabled.',
          ),
        ),
      );

      await expectLater(
        () => buildManager.assemble(
          context: _testAssembleContext(),
          targetName: 'custom-linux-assemble-only-debug',
        ),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            'Tool extensions are disabled.',
          ),
        ),
      );
    });

    test('BuildCommand does not include custom subcommands when feature flag disabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags();
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
        logger: logger,
      );
      addTearDown(manager.dispose);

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
    });
  });

  group('Tool Extensions Build Integration - Enabled', () {
    late MemoryFileSystem fs;
    late Cache cache;

    setUp(() {
      fs = MemoryFileSystem.test();
      fs.directory('/flutter').createSync(recursive: true);
      fs.file('/pubspec.yaml').writeAsStringSync('name: test_app\nversion: 2.4.6+88\n');
      fs.file('/lib/main.dart').createSync(recursive: true);
      cache = FakeCache(fileSystem: fs, flutterRoot: '/flutter');
    });

    test('ExtensionBuildManager.getBuildTargets() and getAssembleTargets() return custom targets when feature flag enabled', () async {
      final (ExtensionManager manager, ExtensionBuildManager buildManager) =
          _createTestBuildManager(entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint]);
      addTearDown(manager.dispose);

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
    });

    test('ExtensionBuildManager.getBuildTargets() and getAssembleTargets() log warnings when querying targets from extension fails', () async {
      final logger = BufferLogger.test();
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[_throwingQueryExtensionEntryPoint],
        logger: logger,
      );
      addTearDown(manager.dispose);

      expect(await buildManager.getBuildTargets(), isEmpty);
      expect(
        logger.warningText,
        contains('Failed to query build targets from extension "unknown_extension":'),
      );

      expect(await buildManager.getAssembleTargets(), isEmpty);
      expect(
        logger.warningText,
        contains('Failed to query assemble targets from extension "unknown_extension":'),
      );
    });

    test('ExtensionBuildManager.build() and assemble() throw ArgumentError when directories are invalid', () async {
      final (ExtensionManager manager, ExtensionBuildManager buildManager) =
          _createTestBuildManager(entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint]);
      addTearDown(manager.dispose);

      final invalidBuildContexts = <ExtensionBuildContext>[
        _testBuildContext(projectRoot: Uri.parse('relative/path')),
        _testBuildContext(projectRoot: Uri.parse('file:///no_trailing_slash')),
        _testBuildContext(projectRoot: Uri.parse('https://example.com/project/')),
        _testBuildContext(flutterRoot: Uri.parse('relative/flutter')),
        _testBuildContext(outputDir: Uri.parse('relative/out')),
        _testBuildContext(buildMode: .release, codeSizeDirectory: Uri.parse('file:///no_slash')),
        _testBuildContext(buildMode: .release, splitDebugInfo: Uri.parse('file:///no_slash')),
      ];
      for (final context in invalidBuildContexts) {
        await expectLater(
          () => buildManager.build(context: context, targetName: 'custom-linux-build'),
          throwsArgumentError,
        );
      }

      final invalidAssembleContexts = <ExtensionAssembleContext>[
        _testAssembleContext(buildDir: Uri.parse('relative/build')),
        _testAssembleContext(buildDir: Uri.parse('file:///build_no_slash')),
        _testAssembleContext(flutterRoot: Uri.parse('relative/flutter')),
      ];
      for (final context in invalidAssembleContexts) {
        await expectLater(
          () => buildManager.assemble(
            context: context,
            targetName: 'custom-linux-assemble-only-debug',
          ),
          throwsArgumentError,
        );
      }
    });

    test('ExtensionBuildManager.build() and assemble() throw ToolExtensionException for unknown target', () async {
      final (ExtensionManager manager, ExtensionBuildManager buildManager) =
          _createTestBuildManager(entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint]);
      addTearDown(manager.dispose);

      await expectLater(
        () => buildManager.build(context: _testBuildContext(), targetName: 'non-existent-target'),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            'No extension found to handle build target non-existent-target.',
          ),
        ),
      );

      await expectLater(
        () => buildManager.assemble(
          context: _testAssembleContext(),
          targetName: 'non-existent-assemble-target',
        ),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            'No extension found to handle assemble target non-existent-assemble-target.',
          ),
        ),
      );
    });

    test(
      'ExtensionBuildManager deduplicates targets across multiple extension entrypoints in order',
      () async {
        final logger = BufferLogger.test();
        final (
          ExtensionManager manager,
          ExtensionBuildManager buildManager,
        ) = _createTestBuildManager(
          entryPoints: <ExtensionEntryPoint>[
            _firstDuplicateExtensionEntryPoint,
            _secondDuplicateExtensionEntryPoint,
          ],
          logger: logger,
        );
        addTearDown(manager.dispose);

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
          context: _testBuildContext(),
          targetName: 'shared-target',
        );
        expect(buildResult, const ExtensionBuildResult());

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

        await buildManager.assemble(
          context: _testAssembleContext(),
          targetName: 'shared-assemble-target',
        );
      },
    );

    test(
      'ExtensionBuildManager logs warning when extension returns invalid build target name',
      () async {
        final logger = BufferLogger.test();
        final (
          ExtensionManager manager,
          ExtensionBuildManager buildManager,
        ) = _createTestBuildManager(
          entryPoints: <ExtensionEntryPoint>[_invalidTargetBuildExtensionEntryPoint],
          logger: logger,
        );
        addTearDown(manager.dispose);

        expect(await buildManager.getBuildTargets(), isEmpty);
        expect(
          logger.warningText,
          contains(
            'Failed to query build targets from extension "invalid_target_extension": FormatException: Invalid "name" field: "Invalid-Name".',
          ),
        );
      },
    );

    test(
      'BuildCommand includes custom subcommand and can run it when feature flag enabled',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final (
          ExtensionManager manager,
          ExtensionBuildManager buildManager,
        ) = _createTestBuildManager(
          entryPoints: <ExtensionEntryPoint>[_succeedingBuildExtensionEntryPoint],
          featureFlags: featureFlags,
          logger: logger,
        );
        addTearDown(manager.dispose);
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
      },
    );

    test('AssembleCommand lazily queries extensions only for non-default targets and resolves dependencies', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
        logger: logger,
      );
      addTearDown(manager.dispose);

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
    });

    test('AssembleCommand executes extension target through FlutterBuildSystem', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[_succeedingBuildExtensionEntryPoint],
        featureFlags: featureFlags,
        logger: logger,
      );
      addTearDown(manager.dispose);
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
    });

    test('ExtensionBuildSubCommand forwards absolute mainPath, manifest buildName/buildNumber, flutterRoot, outputDir, and resolvedArtifacts', () async {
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
        targetPlatforms: const <String>{'linux-x64'},
      );
      final toolContext = FakeToolContext(cache: cache, fs: fs, logger: BufferLogger.test());
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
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

      await createTestCommandRunner(
        subCommand,
        null,
        toolContext,
        featureFlags,
      ).run(<String>['custom-hermetic-build', '--no-pub']);
      expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isTrue);
      expect(
        fakeArtifactManager.requestedArtifactNames,
        equals(const <String>{'custom-ext-artifact'}),
      );
      expect(fakeArtifactManager.requestedExtensionName, 'unknown_extension');
      expect(fakeArtifactManager.requestedTargetPlatforms, equals(const <String>{'linux-x64'}));

      expect(fakeBuildManager.lastBuildContext, isNotNull);
      expect(fakeBuildManager.lastTargetName, equals('custom-hermetic-build'));
      expect(fakeBuildManager.lastBuildContext!.mainPath, equals('/lib/main.dart'));
      expect(fakeBuildManager.lastBuildContext!.buildName, equals('2.4.6'));
      expect(fakeBuildManager.lastBuildContext!.buildNumber, equals('88'));
      expect(fakeBuildManager.lastBuildContext!.flutterRoot, equals(fs.directory('/flutter').uri));
      expect(
        fakeBuildManager.lastBuildContext!.outputDir,
        equals(fs.directory('/build/custom/linux-x64/release').uri),
      );
      expect(
        fakeBuildManager.lastBuildContext!.resolvedArtifacts,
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
        targetPlatforms: const <String>{'linux-x64'},
      );
      final config = Config.test()..setValue('build-dir', 'custom_build_root');
      final toolContext = FakeToolContext(
        cache: cache,
        config: config,
        fs: fs,
        logger: BufferLogger.test(),
      );
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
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

      await createTestCommandRunner(
        subCommand,
        null,
        toolContext,
        featureFlags,
      ).run(<String>['custom-hermetic-build', '--no-pub']);
      expect(
        buildManager.lastBuildContext!.outputDir,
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
          targetPlatforms: const <String>{'linux-x64'},
        );
        final toolContext = FakeToolContext(cache: cache, fs: fs, logger: BufferLogger.test());
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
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
          () => createTestCommandRunner(
            subCommand,
            null,
            toolContext,
            featureFlags,
          ).run(<String>['custom-hermetic-build', '--no-pub']),
          throwsToolExit(
            message: 'Unsupported placeholder "{BUILD_DIR}" in outputDir "{BUILD_DIR}/custom" for build target "custom-hermetic-build".',
          ),
        );
      },
    );

    test('BuildCommand preserves built-in subcommands on collision and throws ToolExit on failed extension build', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[_failingBuildExtensionEntryPoint],
        featureFlags: featureFlags,
        logger: logger,
      );
      addTearDown(manager.dispose);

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
    });

    test('BuildCommand includes custom subcommand in help when feature flag enabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
        logger: logger,
      );
      addTearDown(manager.dispose);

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

    test('ExtensionBuildSubCommand wires --target-platform, capabilities, custom flags/options, and forwards full ExtensionBuildContext', () async {
      final captureReceivePort = ReceivePort();
      addTearDown(captureReceivePort.close);
      final capturedContexts = <ExtensionBuildContext>[];
      captureReceivePort.listen((Object? message) {
        if (message case final Map<String, Object?> map) {
          capturedContexts.add(ExtensionBuildContext.fromJson(map));
        }
      });

      final logger = BufferLogger.test();
      final config = Config.test()..setValue('legacy-custom-embedder-sdk', '/opt/legacy-sdk');
      ExtensionConfiguration.setSettingValue(
        config,
        'enable-custom-embedder',
        true,
        extensionName: 'capturing_extension',
      );
      final platform = FakePlatform(
        environment: const <String, String>{'CUSTOM_EMBEDDER_ENABLED': 'false'},
      );
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        config: config,
        entryPoints: <ExtensionEntryPoint>[
          _createCapturingExtensionEntryPoint(captureReceivePort.sendPort),
        ],
        featureFlags: featureFlags,
        logger: logger,
        platform: platform,
      );
      addTearDown(manager.dispose);
      final toolContext = FakeToolContext(
        artifacts: Artifacts.test(fileSystem: fs),
        cache: Cache.test(processManager: FakeProcessManager.any()),
        config: config,
        fs: fs,
        logger: logger,
        processManager: FakeProcessManager.any(),
      );

      final ExtensionBuildTarget target = (await buildManager.getBuildTargets()).singleWhere(
        (ExtensionBuildTarget t) => t.name == 'capturing-build',
      );
      final subCommand = ExtensionBuildSubCommand(
        context: TestBuildCommandContext(
          extensionBuildManager: buildManager,
          toolContext: toolContext,
        ),
        target: target,
        verboseHelp: false,
      );

      // Standard --help hides flags and options with hide: true or deprecated != null.
      final String standardUsage = subCommand.argParser.usage;
      expect(standardUsage, contains('--[no-]sign-bundle'));
      expect(standardUsage, contains('--bundle-format'));
      expect(standardUsage, isNot(contains('--[no-]hidden-flag')));
      expect(standardUsage, isNot(contains('--[no-]legacy-sign')));
      expect(standardUsage, isNot(contains('--hidden-option')));
      expect(standardUsage, isNot(contains('--legacy-format')));

      // --help --verbose shows hidden and deprecated flags/options.
      final verboseSubCommand = ExtensionBuildSubCommand(
        context: TestBuildCommandContext(
          extensionBuildManager: buildManager,
          toolContext: toolContext,
        ),
        target: target,
        verboseHelp: true,
      );
      final String verboseUsage = verboseSubCommand.argParser.usage;
      expect(verboseUsage, contains('--[no-]hidden-flag'));
      expect(verboseUsage, contains('--[no-]legacy-sign'));
      expect(verboseUsage, contains('--hidden-option'));
      expect(verboseUsage, contains('--legacy-format'));

      final CommandRunner<void> commandRunner = createTestCommandRunner(
        subCommand,
        null,
        toolContext,
        featureFlags,
      );
      await commandRunner.run(<String>[
        'capturing-build',
        '--no-pub',
        '--release',
        '--target-platform=linux-arm64',
        '--sign-bundle',
        '--bundle-format=tar',
        '--flavor=production',
        '--build-name=3.4.5',
        '--build-number=12',
        '--dart-define=ENV=prod',
        '--obfuscate',
        '--split-debug-info=rel_symbols',
        '--extra-front-end-options=--fe1,--fe2',
        '--extra-gen-snapshot-options=--gs1',
        '--no-tree-shake-icons',
        '--no-track-widget-creation',
      ]);

      expect(
        logger.warningText,
        allOf(
          contains('Skipping custom build flag "--pub" on build target "capturing-build"'),
          contains('Skipping custom build option "--flavor" on build target "capturing-build"'),
          isNot(contains('is deprecated')),
        ),
      );

      expect(capturedContexts, hasLength(1));
      final ExtensionBuildContext captured = capturedContexts.single;
      expect(captured.buildMode, BuildMode.release);
      expect(captured.mainPath, '/lib/main.dart');
      expect(captured.targetPlatform, 'linux-arm64');
      expect(captured.outputDir, fs.directory('/build/captured/linux-arm64/release').uri);
      expect(
        captured.buildFlags,
        equals(const <String, bool>{
          'sign-bundle': true,
          'hidden-flag': false,
          'legacy-sign': false,
        }),
      );
      // Unset options without defaults ('optional-label', 'hidden-option', 'legacy-format') are omitted.
      expect(captured.buildOptions, equals(const <String, String>{'bundle-format': 'tar'}));
      expect(captured.flavor, 'production');
      expect(captured.buildName, '3.4.5');
      expect(captured.buildNumber, '12');
      expect(captured.dartDefines, containsPair('ENV', 'prod'));
      expect(captured.dartDefines, containsPair('FLUTTER_APP_FLAVOR', 'production'));
      expect(captured.dartObfuscation, isTrue);
      expect(captured.splitDebugInfo, Uri.parse('file:///rel_symbols/'));
      expect(captured.codeSizeDirectory, isNull);
      expect(captured.extraFrontEndOptions, equals(const <String>['--fe1', '--fe2']));
      expect(captured.extraGenSnapshotOptions, equals(const <String>['--gs1']));
      expect(captured.treeShakeIcons, isFalse);
      expect(captured.trackWidgetCreation, isFalse);
      expect(captured.targetDeviceId, isNull);
      // FeatureFlag honors environmentOverride over namespaced config;
      // ConfigOption falls back to legacy top-level alias and omits unset keys.
      expect(
        captured.configuration,
        equals(const <String, Object?>{
          'enable-custom-embedder': false,
          'custom-embedder-sdk': '/opt/legacy-sdk',
        }),
      );

      // Namespaced extension setting overrides legacy alias.
      ExtensionConfiguration.setSettingValue(
        config,
        'custom-embedder-sdk',
        '/opt/custom-sdk',
        extensionName: 'capturing_extension',
        aliases: const <String>['legacy-custom-embedder-sdk'],
      );

      // Explicitly passing deprecated flag/option emits deprecation warnings,
      // omitting --target-platform defaults to targetPlatforms.first, and omitting
      // --build-name/--build-number falls back to pubspec.yaml manifest.
      logger.clear();
      await commandRunner.run(<String>[
        'capturing-build',
        '--no-pub',
        '--release',
        '--legacy-sign',
        '--legacy-format=tar',
      ]);
      expect(
        logger.warningText,
        allOf(
          contains('Warning: "--legacy-sign" is deprecated: Use --sign-bundle instead.'),
          contains('Warning: "--legacy-format" is deprecated: Use --bundle-format instead.'),
        ),
      );
      expect(capturedContexts, hasLength(2));
      expect(capturedContexts[1].targetPlatform, 'linux-x64');
      expect(capturedContexts[1].buildName, '2.4.6');
      expect(capturedContexts[1].buildNumber, '88');
      expect(capturedContexts[1].codeSizeDirectory, isNull);
      expect(capturedContexts[1].trackWidgetCreation, isFalse);
      expect(capturedContexts[1].treeShakeIcons, isTrue);
      expect(capturedContexts[1].configuration['custom-embedder-sdk'], '/opt/custom-sdk');

      await commandRunner.run(<String>[
        '-d',
        'custom-device-1',
        'capturing-build',
        '--no-pub',
        '--debug',
      ]);
      expect(capturedContexts, hasLength(3));
      expect(capturedContexts[2].targetDeviceId, 'custom-device-1');
      expect(capturedContexts[2].trackWidgetCreation, isTrue);
      expect(capturedContexts[2].treeShakeIcons, isFalse);

      // Profile mode tracks widget creation (matching KernelSnapshot) and tree-shakes icons.
      await commandRunner.run(<String>['capturing-build', '--no-pub', '--profile']);
      expect(capturedContexts, hasLength(4));
      expect(capturedContexts[3].trackWidgetCreation, isTrue);
      expect(capturedContexts[3].treeShakeIcons, isTrue);
    });

    CommandRunner<void> createBuildSubCommandRunner({
      required ExtensionBuildManager buildManager,
      required ExtensionBuildTarget target,
      FakeToolContext? toolContext,
    }) {
      final FakeToolContext context =
          toolContext ?? FakeToolContext(cache: cache, fs: fs, logger: BufferLogger.test());
      return createTestCommandRunner(
        ExtensionBuildSubCommand(
          context: TestBuildCommandContext(
            extensionBuildManager: buildManager,
            toolContext: context,
          ),
          target: target,
          verboseHelp: false,
        ),
        null,
        context,
        TestFeatureFlags(isToolExtensionsEnabled: true),
      );
    }

    test('ExtensionBuildSubCommand gates unsupported build modes and falls back to supported defaultBuildMode', () async {
      final buildManager = _RecordingExtensionBuildManager();
      final debugOnlyTarget = ExtensionBuildTarget(
        description: 'Debug-only restricted target.',
        name: 'restricted-target',
        outputDir: '{OUTPUT_DIR}/restricted/{BUILD_MODE}',
        supportedBuildModes: const <BuildMode>{.debug},
        targetPlatforms: const <String>{'linux-x64'},
      );
      CommandRunner<void> createRunner() =>
          createBuildSubCommandRunner(buildManager: buildManager, target: debugOnlyTarget);

      for (final modeFlag in const <String>['--release', '--profile']) {
        await expectLater(
          () => createRunner().run(<String>['restricted-target', '--no-pub', modeFlag]),
          throwsA(isA<UsageException>()),
        );
      }

      await createRunner().run(<String>['restricted-target', '--no-pub']);
      expect(buildManager.lastBuildContext!.buildMode, BuildMode.debug);
    });

    test('ExtensionBuildSubCommand omits --target-platform for single-platform targets', () async {
      final buildManager = _RecordingExtensionBuildManager();
      final singlePlatformTarget = ExtensionBuildTarget(
        description: 'Single-platform target.',
        name: 'single-platform-target',
        outputDir: '{OUTPUT_DIR}/single/{BUILD_MODE}',
        targetPlatforms: const <String>{'linux-x64'},
      );
      CommandRunner<void> createRunner() =>
          createBuildSubCommandRunner(buildManager: buildManager, target: singlePlatformTarget);

      await expectLater(
        () => createRunner().run(<String>[
          'single-platform-target',
          '--no-pub',
          '--target-platform=linux-x64',
        ]),
        throwsA(isA<UsageException>()),
      );

      await createRunner().run(<String>['single-platform-target', '--no-pub']);
      expect(buildManager.lastBuildContext!.targetPlatform, 'linux-x64');
    });

    test('ExtensionBuildSubCommand gates --flavor and suppresses manifest default-flavor when supportsFlavors is false', () async {
      fs
          .file('/pubspec.yaml')
          .writeAsStringSync('name: test_app\nflutter:\n  default-flavor: staging\n');
      final buildManager = _RecordingExtensionBuildManager();
      final noFlavorTarget = ExtensionBuildTarget(
        description: 'Target without flavor support.',
        name: 'no-flavor-target',
        outputDir: '{OUTPUT_DIR}/no_flavor/{BUILD_MODE}',
        targetPlatforms: const <String>{'linux-x64'},
      );
      CommandRunner<void> createRunner() =>
          createBuildSubCommandRunner(buildManager: buildManager, target: noFlavorTarget);

      await expectLater(
        () => createRunner().run(<String>['no-flavor-target', '--no-pub', '--flavor=dev']),
        throwsA(isA<UsageException>()),
      );

      await createRunner().run(<String>['no-flavor-target', '--no-pub']);
      expect(buildManager.lastBuildContext!.flavor, isNull);
      expect(buildManager.lastBuildContext!.dartDefines.containsKey('FLUTTER_APP_FLAVOR'), isFalse);
    });

    test(
      'ExtensionBuildSubCommand rejects --analyze-size when supportsSizeAnalysis is false',
      () async {
        final noSizeTarget = ExtensionBuildTarget(
          description: 'Target without size analysis support.',
          name: 'no-size-target',
          outputDir: '{OUTPUT_DIR}/no_size/{BUILD_MODE}',
          targetPlatforms: const <String>{'linux-x64'},
        );

        await expectLater(
          () => createBuildSubCommandRunner(
            buildManager: _RecordingExtensionBuildManager(),
            target: noSizeTarget,
          ).run(<String>['no-size-target', '--no-pub', '--analyze-size']),
          throwsA(isA<UsageException>()),
        );
      },
    );

    test('ExtensionBuildSubCommand enforces mandatory custom options and allows --help', () async {
      final buildManager = _RecordingExtensionBuildManager();
      final mandatoryTarget = ExtensionBuildTarget(
        description: 'Target with mandatory option.',
        name: 'mandatory-target',
        options: const <ExtensionOption>[
          ExtensionOption(help: 'Required signing identity.', mandatory: true, name: 'sign-id'),
        ],
        outputDir: '{OUTPUT_DIR}/mandatory/{BUILD_MODE}',
        targetPlatforms: const <String>{'linux-x64'},
      );
      CommandRunner<void> createRunner() =>
          createBuildSubCommandRunner(buildManager: buildManager, target: mandatoryTarget);

      await expectLater(
        () => createRunner().run(<String>['mandatory-target', '--no-pub']),
        throwsA(
          isA<UsageException>().having(
            (UsageException e) => e.message,
            'message',
            contains('Option "--sign-id" is mandatory.'),
          ),
        ),
      );
      await createRunner().run(<String>['mandatory-target', '--help']);
      await createRunner().run(<String>['mandatory-target', '--no-pub', '--sign-id=abc']);
      expect(
        buildManager.lastBuildContext!.buildOptions,
        equals(const <String, String>{'sign-id': 'abc'}),
      );
    });

    test(
      'ExtensionBuildSubCommand skips colliding, reserved, and invalid custom flags and options',
      () async {
        final buildManager = _RecordingExtensionBuildManager();
        final collisionLogger = BufferLogger.test();
        final collisionCtx = FakeToolContext(cache: cache, fs: fs, logger: collisionLogger);
        final collisionTarget = ExtensionBuildTarget(
          description: 'Target with colliding and invalid CLI flags and options.',
          flags: const <ExtensionFlag>[
            ExtensionFlag(help: 'Collides with omitted flavor', name: 'flavor'),
            ExtensionFlag(help: 'Collides with omitted analyze-size', name: 'analyze-size'),
            ExtensionFlag(help: 'Hijacks --no-pub', name: 'no-pub'),
            ExtensionFlag(help: 'Registers no-custom first', name: 'no-custom'),
            ExtensionFlag(help: 'Negatable custom collides with no-custom', name: 'custom'),
            ExtensionFlag(help: 'Bad flag', name: '-bad-flag'),
          ],
          name: 'collision-cli-target',
          options: const <ExtensionOption>[
            ExtensionOption(help: 'Collides with omitted profile', name: 'profile'),
            ExtensionOption(help: 'Collides with enable-impeller', name: 'enable-impeller'),
            ExtensionOption(help: 'Collides with filesystem-root', name: 'filesystem-root'),
            ExtensionOption(help: 'Collides with filesystem-scheme', name: 'filesystem-scheme'),
            ExtensionOption(help: 'Collides with built-in alias', name: 'DartDefines'),
            ExtensionOption(help: 'Bad option', name: '-bad-option'),
          ],
          outputDir: '{OUTPUT_DIR}/collision/{BUILD_MODE}',
          supportedBuildModes: const <BuildMode>{.debug},
          targetPlatforms: const <String>{'linux-x64'},
        );

        await createBuildSubCommandRunner(
          buildManager: buildManager,
          target: collisionTarget,
          toolContext: collisionCtx,
        ).run(<String>['collision-cli-target', '--no-pub']);

        expect(
          collisionLogger.warningText,
          allOf(<Matcher>[
            contains('Skipping custom build flag "--flavor"'),
            contains('Skipping custom build flag "--analyze-size"'),
            contains('Skipping custom build flag "--no-pub"'),
            contains('Skipping custom build flag "--custom"'),
            contains('Skipping custom build option "--profile"'),
            contains('Skipping custom build option "--enable-impeller"'),
            contains('Skipping custom build option "--filesystem-root"'),
            contains('Skipping custom build option "--filesystem-scheme"'),
            contains('Skipping custom build option "--DartDefines"'),
            contains('Skipping invalid custom build flag "---bad-flag"'),
            contains('Skipping invalid custom build option "---bad-option"'),
          ]),
        );
        expect(
          buildManager.lastBuildContext!.buildFlags,
          equals(const <String, bool>{'no-custom': false}),
        );
      },
    );

    group('ExtensionBuildSubCommand code size analysis', () {
      late Directory bundleDir;
      late Directory codeSizeDir;
      late BufferLogger logger;
      late ExtensionBuildTarget sizeTarget;
      late FakeToolContext toolContext;

      setUp(() {
        logger = BufferLogger.test();
        final platform = FakePlatform(environment: const <String, String>{'HOME': '/home/tester'});
        fs.directory('/home/tester').createSync(recursive: true);
        bundleDir = fs.directory('/build/size_target/release/bundle')..createSync(recursive: true);
        bundleDir.childDirectory('lib').childFile('custom_app.so')
          ..createSync(recursive: true)
          ..writeAsBytesSync(List<int>.filled(2048, 1));
        codeSizeDir = fs.directory('/code_size')..createSync(recursive: true);
        codeSizeDir.childFile('snapshot.linux-x64.json').writeAsStringSync(_sampleAotSizeJson);
        codeSizeDir.childFile('trace.linux-x64.json').writeAsStringSync('{}');
        sizeTarget = ExtensionBuildTarget(
          description: 'Target supporting code size analysis.',
          name: 'size-target',
          outputDir: '{OUTPUT_DIR}/size_target/{BUILD_MODE}',
          supportsSizeAnalysis: true,
          targetPlatforms: const <String>{'linux-x64'},
        );
        toolContext = FakeToolContext(cache: cache, fs: fs, logger: logger, platform: platform);
      });

      Future<void> runSizeBuild(ExtensionBuildManager manager, String codeSizePath) {
        return createBuildSubCommandRunner(
          buildManager: manager,
          target: sizeTarget,
          toolContext: toolContext,
        ).run(<String>[
          'size-target',
          '--no-pub',
          '--release',
          '--analyze-size',
          '--code-size-directory=$codeSizePath',
        ]);
      }

      test(
        'runs SizeAnalyzer when supportsSizeAnalysis and bundleDirectoryUri are active',
        () async {
          final buildManager = _RecordingExtensionBuildManager(
            resultToReturn: ExtensionBuildResult(
              aotSnapshotFileName: 'custom_app.so',
              bundleDirectoryUri: bundleDir.uri,
            ),
          );
          await runSizeBuild(buildManager, codeSizeDir.path);

          expect(
            buildManager.lastBuildContext!.codeSizeDirectory,
            equals(Uri.parse('file:///code_size/')),
          );
          final File analysisJson = fs.file(
            '/home/tester/.flutter-devtools/linux-x64-code-size-analysis_01.json',
          );
          expect(analysisJson.existsSync(), isTrue);
          expect(
            logger.statusText,
            contains('A summary of your size-target bundle analysis can be found at:'),
          );
        },
      );

      test('throws ToolExit when code size snapshot or trace files are missing', () async {
        final buildManager = _RecordingExtensionBuildManager(
          resultToReturn: ExtensionBuildResult(
            aotSnapshotFileName: 'custom_app.so',
            bundleDirectoryUri: bundleDir.uri,
          ),
        );
        final Directory emptyCodeSizeDir = fs.directory('/empty_code_size')..createSync();
        await expectLater(
          () => runSizeBuild(buildManager, emptyCodeSizeDir.path),
          throwsToolExit(
            message:
                'Code size analysis failed for "size-target": expected '
                '"snapshot.linux-x64.json" and "trace.linux-x64.json"',
          ),
        );
      });

      test('throws ToolExit when build does not return bundleDirectoryUri', () async {
        final buildManager = _RecordingExtensionBuildManager();
        await expectLater(
          () => runSizeBuild(buildManager, 'rel_code_size'),
          throwsToolExit(
            message:
                'Code size analysis failed for "size-target": build did not return a '
                'bundleDirectoryUri.',
          ),
        );
        expect(
          buildManager.lastBuildContext!.codeSizeDirectory,
          equals(Uri.parse('file:///rel_code_size/')),
        );
      });

      test('throws ToolExit when AOT snapshot file is missing from bundleDirectoryUri', () async {
        final missingAotBuildManager = _RecordingExtensionBuildManager(
          resultToReturn: ExtensionBuildResult(
            aotSnapshotFileName: 'missing_snapshot.so',
            bundleDirectoryUri: bundleDir.uri,
          ),
        );
        await expectLater(
          () => runSizeBuild(missingAotBuildManager, codeSizeDir.path),
          throwsToolExit(
            message:
                'Code size analysis failed for "size-target": could not find AOT snapshot '
                '"missing_snapshot.so"',
          ),
        );
      });
    });

    test('AssembleCommand hashes extension configuration into Environment.defines and isolates configurations across multiple extensions', () async {
      final captureReceivePort = ReceivePort();
      addTearDown(captureReceivePort.close);
      final capturedAssembleContexts = <ExtensionAssembleContext>[];
      captureReceivePort.listen((Object? message) {
        if (message case final Map<String, Object?> map) {
          capturedAssembleContexts.add(ExtensionAssembleContext.fromJson(map));
        }
      });

      final logger = BufferLogger.test();
      final config = Config.test();
      ExtensionConfiguration.setSettingValue(
        config,
        'custom-embedder-sdk',
        '/sdk/v1',
        extensionName: 'capturing_extension',
      );
      ExtensionConfiguration.setSettingValue(
        config,
        'secondary-embedder-sdk',
        '/secondary/v1',
        extensionName: 'secondary_extension',
      );
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        config: config,
        entryPoints: <ExtensionEntryPoint>[
          _createCapturingExtensionEntryPoint(captureReceivePort.sendPort),
          _createSecondaryCapturingExtensionEntryPoint(captureReceivePort.sendPort),
        ],
        featureFlags: featureFlags,
        logger: logger,
      );
      addTearDown(manager.dispose);

      final recordedBuildDirs = <String>[];
      final pendingTargetBuilds = <Future<void>>[];
      Future<void> runAssemble(
        List<String> targetNames, {
        List<String> extraArgs = const <String>[],
      }) async {
        final command = AssembleCommand(
          context: TestAssembleCommandContext(
            buildSystem: TestBuildSystem.all(BuildResult(success: true), (
              Target target,
              Environment environment,
            ) {
              recordedBuildDirs.add(environment.buildDir.path);
              if (target is CompositeTarget) {
                for (final Target dep in target.dependencies) {
                  pendingTargetBuilds.add(dep.build(environment));
                }
              } else {
                pendingTargetBuilds.add(target.build(environment));
              }
            }),
            extensionBuildManager: buildManager,
            featureFlags: featureFlags,
            toolContext: FakeToolContext(
              artifacts: Artifacts.test(fileSystem: fs),
              cache: Cache.test(processManager: FakeProcessManager.any()),
              config: config,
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
          '-d',
          'CustomKey=CustomVal',
          ...extraArgs,
          ...targetNames,
        ]);
        await Future.wait(pendingTargetBuilds);
        pendingTargetBuilds.clear();
        await pumpEventQueue();
      }

      await runAssemble(<String>['capturing-assemble']);
      ExtensionConfiguration.setSettingValue(
        config,
        'custom-embedder-sdk',
        '/sdk/v2',
        extensionName: 'capturing_extension',
      );
      await runAssemble(<String>['capturing-assemble']);

      expect(recordedBuildDirs, hasLength(2));
      expect(recordedBuildDirs[0], isNot(equals(recordedBuildDirs[1])));
      expect(capturedAssembleContexts, hasLength(2));
      expect(capturedAssembleContexts[0].configuration['custom-embedder-sdk'], equals('/sdk/v1'));
      expect(capturedAssembleContexts[1].configuration['custom-embedder-sdk'], equals('/sdk/v2'));
      expect(
        capturedAssembleContexts[0].extraDefines,
        equals(const <String, String>{'CustomKey': 'CustomVal'}),
      );

      // Multiple assemble targets from the same extension hash to the same buildDir
      // because kExtensionConfigDefines is keyed by extension name.
      await runAssemble(<String>['capturing-assemble', 'capturing-assemble-2']);
      expect(recordedBuildDirs, hasLength(3));
      expect(recordedBuildDirs[2], equals(recordedBuildDirs[1]));

      // Multi-extension assemble run: CompositeTarget wraps both ExtensionTargets,
      // and each extension receives only its own ConfigurationExtension keys.
      capturedAssembleContexts.clear();
      await runAssemble(<String>['capturing-assemble', 'secondary-capturing-assemble']);
      expect(capturedAssembleContexts, hasLength(2));
      expect(
        capturedAssembleContexts.map((ExtensionAssembleContext c) => c.configuration),
        unorderedEquals(<Map<String, Object?>>[
          const <String, Object?>{'enable-custom-embedder': true, 'custom-embedder-sdk': '/sdk/v2'},
          const <String, Object?>{'secondary-embedder-sdk': '/secondary/v1'},
        ]),
      );

      // User-supplied -dExtensionConfigDefines=... is rejected as reserved.
      await expectLater(
        () => runAssemble(
          <String>['capturing-assemble'],
          extraArgs: const <String>[
            '-d',
            'ExtensionConfigDefines={"capturing_extension":{"custom-embedder-sdk":"/spoofed"}}',
          ],
        ),
        throwsToolExit(message: '"ExtensionConfigDefines" is reserved by the Flutter tool'),
      );

      // Assemble RPC preserves the hashed Environment configuration (or empty map
      // when omitted) instead of overwriting it with a live unhashed Config lookup,
      // whereas BuildTarget.build still resolves live ConfigurationExtension values.
      ExtensionConfiguration.setSettingValue(
        config,
        'custom-embedder-sdk',
        '/live-unhashed-sdk',
        extensionName: 'capturing_extension',
      );
      capturedAssembleContexts.clear();
      await buildManager.assemble(
        context: _testAssembleContext(
          buildDir: Uri.directory('/project/.dart_tool/flutter_build/hash1'),
          configuration: const <String, Object?>{'custom-embedder-sdk': '/hashed-env-sdk'},
        ),
        targetName: 'capturing-assemble',
      );
      await buildManager.assemble(
        context: _testAssembleContext(
          buildDir: Uri.directory('/project/.dart_tool/flutter_build/hash2'),
        ),
        targetName: 'capturing-assemble',
      );
      await pumpEventQueue();
      expect(capturedAssembleContexts, hasLength(2));
      expect(
        capturedAssembleContexts[0].configuration,
        equals(const <String, Object?>{'custom-embedder-sdk': '/hashed-env-sdk'}),
      );
      expect(capturedAssembleContexts[1].configuration, isEmpty);
    });

    test('ExtensionBuildManager.build rethrows ToolExtensionException and AssembleCommand converts config ToolExtensionException to ToolExit', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final (
        ExtensionManager manager,
        ExtensionBuildManager buildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[_domainErrorBuildExtensionEntryPoint],
        featureFlags: featureFlags,
        logger: logger,
      );
      addTearDown(manager.dispose);

      await expectLater(
        () => buildManager.build(context: _testBuildContext(), targetName: 'custom-os-bundle'),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            'Custom compiler missing.',
          ),
        ),
      );

      final (
        ExtensionManager configManager,
        ExtensionBuildManager configBuildManager,
      ) = _createTestBuildManager(
        entryPoints: <ExtensionEntryPoint>[_failingConfigExtensionEntryPoint],
        featureFlags: featureFlags,
        logger: logger,
      );
      addTearDown(configManager.dispose);

      final assembleCommand = AssembleCommand(
        context: TestAssembleCommandContext(
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          extensionBuildManager: configBuildManager,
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
      await expectLater(
        () => createTestCommandRunner(
          assembleCommand,
        ).run(<String>['assemble', '-o', '/out', '-d', 'BuildMode=debug', 'config-error-assemble']),
        throwsToolExit(
          message: 'Failed to resolve extension configuration: Config backend unavailable.',
        ),
      );
    });

    test(
      'ExtensionBuildManager fails on transient config schema RPC errors without caching them',
      () async {
        final (
          ExtensionManager manager,
          ExtensionBuildManager buildManager,
        ) = _createTestBuildManager(
          entryPoints: <ExtensionEntryPoint>[_flakyConfigExtensionEntryPoint],
        );
        addTearDown(manager.dispose);

        await expectLater(
          () => buildManager.getAssembleConfigurations(const <String>['flaky-config-assemble']),
          throwsA(
            isA<ToolExtensionException>().having(
              (ToolExtensionException e) => e.message,
              'message',
              contains('Failed to fetch config option(s)'),
            ),
          ),
        );
        expect(
          await buildManager.getAssembleConfigurations(const <String>['flaky-config-assemble']),
          equals(const <String, Map<String, Object?>>{
            'flaky_config_ext': <String, Object?>{'flaky-sdk': '/opt/flaky'},
          }),
        );
      },
    );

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
        context: _testBuildContext(projectRoot: Uri.directory('/workspace/app')),
        targetName: 'custom-hermetic-build',
      );
      expect(buildResult, const ExtensionBuildResult());

      await buildManager.assemble(
        context: _testAssembleContext(projectRoot: Uri.directory('/workspace/app')),
        targetName: 'custom-hermetic-assemble-only',
      );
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

    test(
      'AssembleCommand prefetches custom extension artifacts using -dTargetPlatform override',
      () async {
        final resolvedArtifactsPort = ReceivePort();
        addTearDown(resolvedArtifactsPort.close);
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final (
          ExtensionManager manager,
          ExtensionBuildManager buildManager,
        ) = _createTestBuildManager(
          entryPoints: <ExtensionEntryPoint>[
            _createAssembleArtifactEntryPoint(
              localSdkUri: Uri.directory('/local/custom_sdk'),
              resolvedArtifactsPort: resolvedArtifactsPort.sendPort,
              stampUri: Uri.file('/local/custom_sdk/.stamp'),
            ),
          ],
          featureFlags: featureFlags,
        );
        addTearDown(manager.dispose);

        final fakeArtifactManager = FakeExtensionArtifactManager();
        final command = AssembleCommand(
          context: TestAssembleCommandContext(
            buildSystem: TestBuildSystem.all(BuildResult(success: true)),
            extensionArtifactManager: fakeArtifactManager,
            extensionBuildManager: buildManager,
            featureFlags: featureFlags,
            toolContext: FakeToolContext(cache: cache, fs: fs, logger: BufferLogger.test()),
          ),
        );
        await createTestCommandRunner(command).run(<String>[
          'assemble',
          '-o',
          '/out',
          '-d',
          'BuildMode=release',
          '-d',
          'TargetPlatform=custom-embedder-x64',
          'custom_artifact_assemble_target',
        ]);

        expect(await command.requiredArtifacts, isEmpty);
        expect(
          fakeArtifactManager.requestedTargetPlatforms,
          equals(const <String>{'custom-embedder-x64'}),
        );

        final disabledCommand = AssembleCommand(
          context: TestAssembleCommandContext(
            buildSystem: TestBuildSystem.all(BuildResult(success: true)),
            featureFlags: TestFeatureFlags(),
            toolContext: FakeToolContext(cache: cache, fs: fs, logger: BufferLogger.test()),
          ),
        );
        await expectLater(
          () => createTestCommandRunner(disabledCommand).run(<String>[
            'assemble',
            '-o',
            '/out',
            '-d',
            'TargetPlatform=custom-embedder-x64',
            'debug_macos_bundle_flutter_assets',
          ]),
          throwsA(
            isA<Exception>().having(
              (Exception e) => e.toString(),
              'toString',
              contains('Unsupported platform name "custom-embedder-x64"'),
            ),
          ),
        );
      },
    );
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
  Future<void> build(ExtensionAssembleContext context) async {
    _resolvedArtifactsPort.send(context.resolvedArtifacts);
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
  Future<void> build(ExtensionAssembleContext context) async {}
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
