// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/exceptions.dart';
import 'package:flutter_tools/src/build_system/targets/assets.dart';
import 'package:flutter_tools/src/build_system/targets/common.dart';
import 'package:flutter_tools/src/build_system/targets/extension.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart' hide BuildMode;
import 'package:test/fake.dart';

import '../../../src/common.dart';
import '../../../src/fake_process_manager.dart';
import '../../../src/fakes.dart';

final class FakeExtensionManager extends Fake implements ExtensionManager {}

final class FakeExtensionBuildManager extends ExtensionBuildManager {
  FakeExtensionBuildManager({this.buildResult, this.onAssemble})
    : super(
        extensionManager: FakeExtensionManager(),
        featureFlags: TestFeatureFlags(),
        logger: BufferLogger.test(),
      );

  final ExtensionBuildResult? buildResult;
  final void Function(Uri buildDir)? onAssemble;

  int assembleCount = 0;
  Uri? invokedBuildDir;
  BuildMode? invokedBuildMode;
  Uri? invokedFlutterRoot;
  String? invokedMainPath;
  Uri? invokedOutputDir;
  Uri? invokedProjectRoot;
  Map<String, String>? invokedResolvedArtifacts;
  String? invokedTargetName;

  @override
  Future<ExtensionBuildResult> assemble({
    required Uri buildDir,
    required BuildMode buildMode,
    required Uri flutterRoot,
    required String mainPath,
    required Uri outputDir,
    required Uri projectRoot,
    required Map<String, String> resolvedArtifacts,
    required String targetName,
  }) async {
    assembleCount += 1;
    invokedBuildDir = buildDir;
    invokedBuildMode = buildMode;
    invokedFlutterRoot = flutterRoot;
    invokedMainPath = mainPath;
    invokedOutputDir = outputDir;
    invokedProjectRoot = projectRoot;
    invokedResolvedArtifacts = resolvedArtifacts;
    invokedTargetName = targetName;
    onAssemble?.call(buildDir);
    return buildResult ?? const ExtensionBuildResult(success: true);
  }
}

final class FakeTarget extends Fake implements Target {
  @override
  String get name => 'fake-target';
}

final class ModeAssertingArtifacts extends Fake implements Artifacts {
  ModeAssertingArtifacts(this.fileSystem);

  final FileSystem fileSystem;

  @override
  String getArtifactPath(
    Artifact artifact, {
    TargetPlatform? platform,
    BuildMode? mode,
    EnvironmentType? environmentType,
  }) {
    if (artifact == Artifact.genSnapshot && mode == null) {
      throw ArgumentError('mode is required for genSnapshot');
    }
    return fileSystem.path.join(
      fileSystem.currentDirectory.path,
      'artifacts',
      '${artifact.name}_${platform?.toString() ?? 'no_platform'}_${mode?.cliName ?? 'no_mode'}',
    );
  }

  @override
  FileSystemEntity getHostArtifact(HostArtifact artifact) => fileSystem.file(
    fileSystem.path.join(fileSystem.currentDirectory.path, 'artifacts', artifact.name),
  );
}

ExtensionTarget _createTarget({
  FakeExtensionBuildManager? buildManager,
  List<String> dependencies = const <String>[],
  DependencyResolverCallback? dependencyResolver,
  List<String> depfiles = const <String>[],
  Map<String, ResolvedExtensionArtifact> extensionArtifacts =
      const <String, ResolvedExtensionArtifact>{},
  List<ExtensionSource> inputs = const <ExtensionSource>[],
  String name = 'custom-target',
  List<ExtensionSource> outputs = const <ExtensionSource>[],
  String targetPlatform = 'linux-x64',
}) {
  return ExtensionTarget(
    assembleTarget: ExtensionAssembleTarget(
      description: 'description',
      name: name,
      targetPlatform: targetPlatform,
      dependencies: dependencies,
      depfiles: depfiles,
      inputs: inputs,
      outputs: outputs,
    ),
    buildManager: buildManager ?? FakeExtensionBuildManager(),
    dependencyResolver:
        dependencyResolver ?? (String dep) => fail('Unexpected dependency lookup: $dep'),
    extensionArtifacts: extensionArtifacts,
  );
}

void main() {
  late FileSystem fileSystem;
  late Artifacts artifacts;
  late Environment environment;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    artifacts = Artifacts.test(fileSystem: fileSystem);
    environment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kBuildMode: BuildMode.debug.cliName},
      inputs: <String, String>{},
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      processManager: FakeProcessManager.any(),
    );
  });

  test('ExtensionTarget delegates assemble to ExtensionBuildManager', () async {
    final buildManager = FakeExtensionBuildManager();
    final ExtensionTarget target = _createTarget(buildManager: buildManager);

    expect(target.name, equals('custom-target'));
    expect(target.dependencies, isEmpty);
    expect(target.inputs, isEmpty);
    expect(target.outputs, isEmpty);

    await target.build(environment);

    expect(buildManager.invokedTargetName, equals('custom-target'));
    expect(buildManager.invokedProjectRoot, equals(environment.projectDir.uri));
    expect(buildManager.invokedMainPath, equals('lib/main.dart'));
    expect(buildManager.invokedBuildMode, equals(BuildMode.debug));
    expect(buildManager.invokedOutputDir, equals(environment.outputDir.uri));
    expect(buildManager.invokedBuildDir, equals(environment.buildDir.uri));
    expect(buildManager.invokedFlutterRoot, equals(environment.flutterRootDir.uri));
    expect(buildManager.invokedResolvedArtifacts, isEmpty);
  });

  test('ExtensionTarget resolves and passes artifacts', () async {
    final buildManager = FakeExtensionBuildManager();
    final ExtensionTarget target = _createTarget(
      buildManager: buildManager,
      inputs: const <ExtensionSource>[
        ExtensionSource.artifact(BuiltInArtifacts.icuData),
        ExtensionSource.artifact(
          BuiltInArtifacts.genSnapshot,
          platform: 'linux-arm64',
          mode: .release,
        ),
        ExtensionSource.hostArtifact(BuiltInHostArtifacts.impellerc),
      ],
    );

    await target.build(environment);

    expect(
      buildManager.invokedResolvedArtifacts,
      equals(<String, String>{
        'icuData': 'Artifact.icuData.TargetPlatform.linux_x64.debug',
        'genSnapshot': 'Artifact.genSnapshot.TargetPlatform.linux_arm64.release',
        'impellerc': 'HostArtifact.impellerc',
      }),
    );
  });

  test('ExtensionTarget throws MissingDefineException if BuildMode is missing', () async {
    environment.defines.remove(kBuildMode);
    final ExtensionTarget target = _createTarget();

    await expectLater(
      () => target.build(environment),
      throwsA(
        isA<MissingDefineException>()
            .having((MissingDefineException e) => e.define, 'define', kBuildMode)
            .having((MissingDefineException e) => e.target, 'target', 'custom-target'),
      ),
    );
  });

  test('ExtensionTarget throws ExtensionAssembleException if assemble fails', () async {
    final buildManager = FakeExtensionBuildManager(
      buildResult: const ExtensionBuildResult(success: false, errorMessage: 'Build failed error'),
    );
    final ExtensionTarget target = _createTarget(buildManager: buildManager);

    await expectLater(
      () => target.build(environment),
      throwsA(
        isA<ExtensionAssembleException>()
            .having((ExtensionAssembleException e) => e.target, 'target', 'custom-target')
            .having(
              (ExtensionAssembleException e) => e.errorMessage,
              'errorMessage',
              'Build failed error',
            )
            .having(
              (ExtensionAssembleException e) => e.toString(),
              'toString',
              equals('Extension assemble target "custom-target" failed: Build failed error'),
            ),
      ),
    );

    final ExtensionTarget emptyMessageTarget = _createTarget(
      buildManager: FakeExtensionBuildManager(
        buildResult: const ExtensionBuildResult(success: false, errorMessage: ''),
      ),
    );
    await expectLater(
      () => emptyMessageTarget.build(environment),
      throwsA(
        isA<ExtensionAssembleException>()
            .having((ExtensionAssembleException e) => e.target, 'target', 'custom-target')
            .having(
              (ExtensionAssembleException e) => e.toString(),
              'toString',
              equals('Extension assemble target "custom-target" failed.'),
            ),
      ),
    );

    final ExtensionTarget nullMessageTarget = _createTarget(
      buildManager: FakeExtensionBuildManager(
        buildResult: const ExtensionBuildResult(success: false),
      ),
    );
    await expectLater(
      () => nullMessageTarget.build(environment),
      throwsA(
        isA<ExtensionAssembleException>()
            .having((ExtensionAssembleException e) => e.target, 'target', 'custom-target')
            .having(
              (ExtensionAssembleException e) => e.toString(),
              'toString',
              equals('Extension assemble target "custom-target" failed.'),
            ),
      ),
    );
  });

  test('ExtensionTarget maps pattern, artifact, and hostArtifact sources', () {
    final ExtensionTarget target = _createTarget(
      inputs: <ExtensionSource>[
        ExtensionSource.pattern('{PROJECT_DIR}/foo.dart'),
        const ExtensionSource.artifact(BuiltInArtifacts.icuData, mode: .debug),
        const ExtensionSource.artifact(
          BuiltInArtifacts.genSnapshot,
          platform: 'linux-arm64',
          mode: .release,
        ),
        const ExtensionSource.hostArtifact(BuiltInHostArtifacts.impellerc),
      ],
      outputs: <ExtensionSource>[ExtensionSource.pattern('{BUILD_DIR}/bar.dart')],
    );

    environment.buildDir.createSync(recursive: true);
    environment.outputDir.createSync(recursive: true);

    final ResolvedFiles resolvedInputs = target.resolveInputs(environment);
    expect(
      resolvedInputs.sources.map((File f) => f.path),
      equals(<String>[
        '/foo.dart',
        'Artifact.icuData.TargetPlatform.linux_x64.debug',
        'Artifact.genSnapshot.TargetPlatform.linux_arm64.release',
        'HostArtifact.impellerc',
      ]),
    );

    final ResolvedFiles resolvedOutputs = target.resolveOutputs(environment);
    expect(resolvedOutputs.sources, hasLength(1));
    expect(resolvedOutputs.sources.single.path, endsWith('bar.dart'));
  });

  test('ExtensionTarget.resolveInputs and resolveOutputs inherit BuildMode from environment when artifact mode is omitted', () {
    environment.defines[kBuildMode] = BuildMode.release.cliName;
    final ExtensionTarget target = _createTarget(
      inputs: const <ExtensionSource>[
        ExtensionSource.artifact(BuiltInArtifacts.genSnapshot),
        ExtensionSource.artifact(BuiltInArtifacts.icuData, mode: .debug),
      ],
      outputs: const <ExtensionSource>[ExtensionSource.artifact(BuiltInArtifacts.genSnapshot)],
    );

    final ResolvedFiles resolvedInputs = target.resolveInputs(environment);
    expect(
      resolvedInputs.sources.map((File f) => f.path),
      equals(<String>[
        'Artifact.genSnapshot.TargetPlatform.linux_x64.release',
        'Artifact.icuData.TargetPlatform.linux_x64.debug',
      ]),
    );

    final ResolvedFiles resolvedOutputs = target.resolveOutputs(environment);
    expect(
      resolvedOutputs.sources.map((File f) => f.path),
      equals(<String>['Artifact.genSnapshot.TargetPlatform.linux_x64.release']),
    );
  });

  test(
    'ExtensionTarget with mode-less genSnapshot artifact builds cleanly through FlutterBuildSystem',
    () async {
      final logger = BufferLogger.test();
      final platform = FakePlatform();
      final modeAssertingArtifacts = ModeAssertingArtifacts(fileSystem);
      final modeAssertingEnvironment = Environment.test(
        fileSystem.currentDirectory,
        artifacts: modeAssertingArtifacts,
        defines: <String, String>{kBuildMode: BuildMode.release.cliName},
        featureFlags: TestFeatureFlags(),
        fileSystem: fileSystem,
        logger: logger,
        platform: platform,
        processManager: FakeProcessManager.any(),
      );

      final String expectedGenSnapshotPath = modeAssertingArtifacts.getArtifactPath(
        Artifact.genSnapshot,
        mode: .release,
        platform: .android_arm64,
      );
      fileSystem.file(expectedGenSnapshotPath).createSync(recursive: true);

      final buildManager = FakeExtensionBuildManager();
      final ExtensionTarget target = _createTarget(
        buildManager: buildManager,
        inputs: const <ExtensionSource>[ExtensionSource.artifact(BuiltInArtifacts.genSnapshot)],
        targetPlatform: 'android-arm64',
      );

      final buildSystem = FlutterBuildSystem(
        fileSystem: fileSystem,
        logger: logger,
        platform: platform,
      );
      final BuildResult result = await buildSystem.build(target, modeAssertingEnvironment);

      expect(result.success, isTrue);
      expect(
        buildManager.invokedResolvedArtifacts,
        equals(<String, String>{'genSnapshot': expectedGenSnapshotPath}),
      );
      expect(result.inputFiles.map((File f) => f.path), contains(expectedGenSnapshotPath));
    },
  );

  test('ExtensionTarget resolves dependencies', () {
    final depTarget = FakeTarget();
    final ExtensionTarget target = _createTarget(
      dependencies: const <String>['dep-target'],
      dependencyResolver: (String name) {
        if (name == 'dep-target') {
          return depTarget;
        }
        fail('Unexpected dependency lookup: $name');
      },
    );

    expect(target.dependencies, equals(<Target>[depTarget]));
  });

  test('ExtensionTarget normalizes declared depfiles', () async {
    final buildManager = FakeExtensionBuildManager(
      onAssemble: (Uri buildDir) {
        fileSystem
            .directory(buildDir)
            .childFile('custom_target.d')
            .writeAsStringSync(
              const Depfile(
                inputs: <String>['lib/extra_input.dart'],
                outputs: <String>['build/extra_output.txt'],
              ).format(),
            );
      },
    );
    final ExtensionTarget target = _createTarget(
      buildManager: buildManager,
      depfiles: const <String>['custom_target.d'],
    );
    expect(target.depfiles, equals(const <String>['custom_target.d']));

    environment.buildDir.createSync(recursive: true);

    await target.build(environment);

    final ResolvedFiles resolvedInputs = target.resolveInputs(environment);
    expect(resolvedInputs.sources.map((File f) => f.path), contains('/lib/extra_input.dart'));
    final ResolvedFiles resolvedOutputs = target.resolveOutputs(environment);
    expect(resolvedOutputs.sources.map((File f) => f.path), contains('/build/extra_output.txt'));
  });

  test('ExtensionTarget logs error and disables incremental caching when declared depfile is missing or omitted on rebuild', () async {
    final logger = BufferLogger.test();
    final buildSystem = FlutterBuildSystem(
      fileSystem: fileSystem,
      platform: FakePlatform(),
      logger: logger,
    );
    final File trackedInput = fileSystem.file('/lib/tracked.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('v1');
    final testEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kBuildMode: BuildMode.debug.cliName},
      inputs: <String, String>{},
      fileSystem: fileSystem,
      logger: logger,
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      processManager: FakeProcessManager.any(),
    );
    var writeDepfile = true;
    final buildManager = FakeExtensionBuildManager(
      onAssemble: (Uri buildDir) {
        if (writeDepfile) {
          fileSystem
              .directory(buildDir)
              .childFile('missing.d')
              .writeAsStringSync(const Depfile(inputs: <String>['lib/tracked.dart']).format());
        }
      },
    );
    final ExtensionTarget missingDepfileTarget = _createTarget(
      buildManager: buildManager,
      depfiles: const <String>['missing.d'],
    );

    // Run 1 writes missing.d; an unchanged incremental build skips cleanly.
    final BuildResult firstResult = await buildSystem.build(missingDepfileTarget, testEnvironment);
    expect(firstResult.success, isTrue);
    expect(buildManager.assembleCount, 1);
    expect(logger.errorText, isEmpty);

    final BuildResult cachedResult = await buildSystem.build(missingDepfileTarget, testEnvironment);
    expect(cachedResult.success, isTrue);
    expect(buildManager.assembleCount, 1);

    // Run 2 omits missing.d after trackedInput changes: stale missing.d is cleared,
    // an error is logged, and the subsequent build does not skip.
    writeDepfile = false;
    trackedInput.writeAsStringSync('v2');
    final BuildResult rebuildWithoutDepfile = await buildSystem.build(
      missingDepfileTarget,
      testEnvironment,
    );
    expect(rebuildWithoutDepfile.success, isTrue);
    expect(buildManager.assembleCount, 2);
    expect(
      logger.errorText,
      contains(
        'Extension assemble target "custom-target" declared depfile "missing.d", '
        'but it was not written to the build directory.',
      ),
    );
    expect(logger.errorText, contains('Try upgrading the extension or running "flutter clean".'));

    final BuildResult thirdResult = await buildSystem.build(missingDepfileTarget, testEnvironment);
    expect(thirdResult.success, isTrue);
    expect(buildManager.assembleCount, 3);
  });

  test(
    'ExtensionTarget logs error, deletes malformed depfile, and disables incremental caching',
    () async {
      final logger = BufferLogger.test();
      final buildSystem = FlutterBuildSystem(
        fileSystem: fileSystem,
        platform: FakePlatform(),
        logger: logger,
      );
      final testEnvironment = Environment.test(
        fileSystem.currentDirectory,
        defines: <String, String>{kBuildMode: BuildMode.debug.cliName},
        inputs: <String, String>{},
        fileSystem: fileSystem,
        logger: logger,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        processManager: FakeProcessManager.any(),
      );
      final buildManager = FakeExtensionBuildManager(
        onAssemble: (Uri buildDir) {
          fileSystem
              .directory(buildDir)
              .childFile('malformed.d')
              .writeAsStringSync('not a valid depfile');
        },
      );
      final ExtensionTarget malformedDepfileTarget = _createTarget(
        buildManager: buildManager,
        depfiles: const <String>['malformed.d'],
      );

      final BuildResult firstResult = await buildSystem.build(
        malformedDepfileTarget,
        testEnvironment,
      );
      expect(firstResult.success, isTrue);
      expect(buildManager.assembleCount, 1);
      expect(
        logger.errorText,
        contains(
          'Invalid depfile "malformed.d" produced by extension assemble target "custom-target":',
        ),
      );
      expect(logger.errorText, isNot(contains('Invalid depfile: ')));
      expect(testEnvironment.buildDir.childFile('malformed.d').existsSync(), isFalse);

      final BuildResult secondResult = await buildSystem.build(
        malformedDepfileTarget,
        testEnvironment,
      );
      expect(secondResult.success, isTrue);
      expect(buildManager.assembleCount, 2);
    },
  );

  test('ExtensionTarget throws ToolExit for unsupported artifact or hostArtifact', () async {
    final ExtensionTarget unknownArtifactTarget = _createTarget(
      inputs: const <ExtensionSource>[
        ExtensionSource.artifact(ExtensionArtifact('unknownArtifact')),
      ],
    );

    await expectLater(
      () => unknownArtifactTarget.build(environment),
      throwsToolExit(
        message:
            'Requested artifact "unknownArtifact" is not a built-in artifact and was not provided '
            "by the extension's ArtifactService for this host and target platform.",
      ),
    );

    final ExtensionTarget unknownHostArtifactTarget = _createTarget(
      inputs: const <ExtensionSource>[
        ExtensionSource.hostArtifact(ExtensionHostArtifact('unknownHostArtifact')),
      ],
    );

    await expectLater(
      () => unknownHostArtifactTarget.build(environment),
      throwsToolExit(
        message:
            'Requested host artifact "unknownHostArtifact" is not a built-in host artifact and was '
            "not provided by the extension's ArtifactService for this host and target platform.",
      ),
    );
  });

  test(
    'ExtensionTarget throws ToolExit when same artifact is requested for multiple platforms',
    () async {
      final ExtensionTarget conflictingPlatformTarget = _createTarget(
        inputs: const <ExtensionSource>[
          ExtensionSource.artifact(BuiltInArtifacts.genSnapshot),
          ExtensionSource.artifact(BuiltInArtifacts.genSnapshot, platform: 'linux-arm64'),
        ],
      );

      await expectLater(
        () => conflictingPlatformTarget.build(environment),
        throwsToolExit(
          message:
              'Assemble target "custom-target" requested artifact "genSnapshot" '
              'for multiple target platforms or build modes.',
        ),
      );
    },
  );

  test(
    'ExtensionTarget throws ToolExit when same artifact is requested for multiple modes',
    () async {
      final ExtensionTarget conflictingModeTarget = _createTarget(
        inputs: const <ExtensionSource>[
          ExtensionSource.artifact(BuiltInArtifacts.genSnapshot),
          ExtensionSource.artifact(BuiltInArtifacts.genSnapshot, mode: .release),
        ],
      );

      await expectLater(
        () => conflictingModeTarget.build(environment),
        throwsToolExit(
          message:
              'Assemble target "custom-target" requested artifact "genSnapshot" '
              'for multiple target platforms or build modes.',
        ),
      );
    },
  );

  test('ExtensionTarget allows duplicate artifact sources that resolve to the same path', () async {
    final buildManager = FakeExtensionBuildManager();
    final ExtensionTarget matchingDuplicateArtifactTarget = _createTarget(
      buildManager: buildManager,
      inputs: const <ExtensionSource>[
        ExtensionSource.artifact(BuiltInArtifacts.genSnapshot),
        ExtensionSource.artifact(BuiltInArtifacts.genSnapshot, platform: 'linux-x64', mode: .debug),
      ],
    );

    await matchingDuplicateArtifactTarget.build(environment);
    expect(
      buildManager.invokedResolvedArtifacts,
      equals(<String, String>{
        'genSnapshot': 'Artifact.genSnapshot.TargetPlatform.linux_x64.debug',
      }),
    );
  });

  test('ExtensionTarget supports custom targetPlatform on target with built-in platform override on genSnapshot', () async {
    final buildManager = FakeExtensionBuildManager();
    final ExtensionTarget customTargetPlatformTarget = _createTarget(
      buildManager: buildManager,
      targetPlatform: 'custom-embedder-arm64',
      inputs: const <ExtensionSource>[
        ExtensionSource.artifact(BuiltInArtifacts.icuData),
        ExtensionSource.artifact(BuiltInArtifacts.flutterPatchedSdkPath),
        ExtensionSource.artifact(
          BuiltInArtifacts.genSnapshot,
          platform: 'linux-arm64',
          mode: .release,
        ),
      ],
    );

    final ResolvedFiles resolvedInputs = customTargetPlatformTarget.resolveInputs(environment);
    expect(
      resolvedInputs.sources.map((File file) => file.path),
      containsAll(<String>[
        'Artifact.icuData.debug',
        'Artifact.flutterPatchedSdkPath.debug',
        'Artifact.genSnapshot.TargetPlatform.linux_arm64.release',
      ]),
    );

    await customTargetPlatformTarget.build(environment);

    expect(
      buildManager.invokedResolvedArtifacts,
      equals(<String, String>{
        'icuData': 'Artifact.icuData.debug',
        'flutterPatchedSdkPath': 'Artifact.flutterPatchedSdkPath.debug',
        'genSnapshot': 'Artifact.genSnapshot.TargetPlatform.linux_arm64.release',
      }),
    );
  });

  test(
    'ExtensionTarget throws ToolExit when artifact source specifies unsupported target platform',
    () async {
      const expectedMessage =
          'Unsupported target platform "custom-artifact-platform" '
          'for artifact "flutterPatchedSdkPath".';
      final ExtensionTarget targetWithUnsupportedSourcePlatform = _createTarget(
        inputs: const <ExtensionSource>[
          ExtensionSource.artifact(
            BuiltInArtifacts.flutterPatchedSdkPath,
            platform: 'custom-artifact-platform',
          ),
        ],
      );

      expect(
        () => targetWithUnsupportedSourcePlatform.resolveInputs(environment),
        throwsToolExit(message: expectedMessage),
      );

      await expectLater(
        () => targetWithUnsupportedSourcePlatform.build(environment),
        throwsToolExit(message: expectedMessage),
      );
    },
  );

  test('ExtensionTarget throws ToolExit when target-specific artifact resolves to null target platform', () async {
    const expectedGenSnapshotMessage =
        'Artifact "genSnapshot" requires a built-in target platform; specify a built-in '
        '"platform" on the artifact source when targeting out-of-tree platform '
        '"custom-embedder-arm64".';
    final ExtensionTarget outOfTreeGenSnapshotTarget = _createTarget(
      targetPlatform: 'custom-embedder-arm64',
      inputs: const <ExtensionSource>[ExtensionSource.artifact(BuiltInArtifacts.genSnapshot)],
    );

    expect(
      () => outOfTreeGenSnapshotTarget.resolveInputs(environment),
      throwsToolExit(message: expectedGenSnapshotMessage),
    );

    await expectLater(
      () => outOfTreeGenSnapshotTarget.build(environment),
      throwsToolExit(message: expectedGenSnapshotMessage),
    );

    const expectedLinuxDesktopMessage =
        'Artifact "linuxDesktopPath" requires a built-in target platform; specify a built-in '
        '"platform" on the artifact source when targeting out-of-tree platform '
        '"custom-embedder-arm64".';
    final ExtensionTarget outOfTreeLinuxDesktopTarget = _createTarget(
      targetPlatform: 'custom-embedder-arm64',
      inputs: const <ExtensionSource>[
        ExtensionSource.artifact(ExtensionArtifact('linuxDesktopPath')),
      ],
    );

    expect(
      () => outOfTreeLinuxDesktopTarget.resolveInputs(environment),
      throwsToolExit(message: expectedLinuxDesktopMessage),
    );

    await expectLater(
      () => outOfTreeLinuxDesktopTarget.build(environment),
      throwsToolExit(message: expectedLinuxDesktopMessage),
    );
  });

  test('resolveExtensionBuildTargetArtifacts resolves target-independent artifacts and throws ToolExit when target-specific artifact is requested for out-of-tree platform', () {
    final Map<String, String> resolvedIndependent = resolveExtensionBuildTargetArtifacts(
      artifacts: artifacts,
      buildMode: .release,
      target: ExtensionBuildTarget(
        description: 'Out-of-tree build target with target-independent artifacts',
        name: 'custom-target',
        outputDir: '{OUTPUT_DIR}/custom',
        targetPlatform: 'custom-embedder-arm64',
        artifacts: const <ExtensionArtifact>{
          BuiltInArtifacts.flutterPatchedSdkPath,
          BuiltInArtifacts.icuData,
        },
      ),
    );
    expect(
      resolvedIndependent,
      equals(<String, String>{
        'flutterPatchedSdkPath': 'Artifact.flutterPatchedSdkPath.release',
        'icuData': 'Artifact.icuData.release',
      }),
    );

    expect(
      () => resolveExtensionBuildTargetArtifacts(
        artifacts: artifacts,
        buildMode: .release,
        target: ExtensionBuildTarget(
          description: 'Out-of-tree build target with genSnapshot',
          name: 'custom-target',
          outputDir: '{OUTPUT_DIR}/custom',
          targetPlatform: 'custom-embedder-arm64',
          artifacts: const <ExtensionArtifact>{BuiltInArtifacts.genSnapshot},
        ),
      ),
      throwsToolExit(
        message:
            'Artifact "genSnapshot" requires a built-in target platform, '
            'but build target "custom-target" targets out-of-tree platform "custom-embedder-arm64".',
      ),
    );

    expect(
      () => resolveExtensionBuildTargetArtifacts(
        artifacts: artifacts,
        buildMode: .release,
        target: ExtensionBuildTarget(
          description: 'Platform-agnostic build target with genSnapshot',
          name: 'agnostic-target',
          outputDir: '{OUTPUT_DIR}/agnostic',
          artifacts: const <ExtensionArtifact>{BuiltInArtifacts.genSnapshot},
        ),
      ),
      throwsToolExit(
        message:
            'Artifact "genSnapshot" requires a built-in target platform, '
            'but build target "agnostic-target" does not specify a targetPlatform.',
      ),
    );

    final Map<String, String> resolvedCustomOnly = resolveExtensionBuildTargetArtifacts(
      artifacts: artifacts,
      buildMode: .release,
      extensionArtifacts: const <String, ResolvedExtensionArtifact>{
        'declared_sdk': ResolvedExtensionArtifact(path: '/cache/declared_sdk'),
        'undeclared_sdk': ResolvedExtensionArtifact(path: '/cache/undeclared_sdk'),
        'icuData': ResolvedExtensionArtifact(path: '/cache/shadowed_icu'),
      },
      target: ExtensionBuildTarget(
        description: 'Out-of-tree build target with custom and built-in artifacts',
        name: 'custom-target',
        outputDir: '{OUTPUT_DIR}/custom',
        targetPlatform: 'custom-embedder-arm64',
        artifacts: const <ExtensionArtifact>{
          BuiltInArtifacts.icuData,
          ExtensionArtifact('declared_sdk'),
        },
      ),
    );
    expect(
      resolvedCustomOnly,
      equals(<String, String>{
        'icuData': 'Artifact.icuData.release',
        'declared_sdk': '/cache/declared_sdk',
      }),
    );
  });

  test('ExtensionTarget tracks stampFile for directory overrides and re-runs on stamp update without walking directory', () async {
    final logger = BufferLogger.test();
    final platform = FakePlatform();
    final Directory localEngineDir = fileSystem.directory('/local/engine/out')
      ..createSync(recursive: true);
    final File untrackedEngineFile = localEngineDir.childFile('libflutter_engine.so')
      ..writeAsStringSync('engine_v1');
    final File stampFile = localEngineDir.childFile('.stamp')..writeAsStringSync('stamp_v1');
    final File singleToolFile = fileSystem.file('/cache/custom_host_tool')
      ..createSync(recursive: true)
      ..writeAsStringSync('tool_v1');

    var buildInvocations = 0;
    final buildManager = FakeExtensionBuildManager();
    final File generatedOutput = environment.outputDir.childFile('bundle.bin');
    final target = _StampTrackingExtensionTarget(
      assembleTarget: ExtensionAssembleTarget(
        description: 'Custom assemble target with local stamp-tracked engine',
        name: 'custom-stamp-target',
        targetPlatform: 'custom-embedder-arm64',
        inputs: const <ExtensionSource>[
          ExtensionSource.artifact(ExtensionArtifact('local_engine_dir')),
          ExtensionSource.artifact(BuiltInArtifacts.icuData),
          ExtensionSource.hostArtifact(ExtensionHostArtifact('custom_host_tool')),
        ],
        outputs: <ExtensionSource>[ExtensionSource.pattern('{OUTPUT_DIR}/bundle.bin')],
      ),
      buildManager: buildManager,
      extensionArtifacts: <String, ResolvedExtensionArtifact>{
        'local_engine_dir': ResolvedExtensionArtifact(
          path: localEngineDir.path,
          stampFile: stampFile,
        ),
        'custom_host_tool': ResolvedExtensionArtifact(path: singleToolFile.path),
        'icuData': const ResolvedExtensionArtifact(path: '/cache/shadowed_icu'),
      },
      onBuild: () {
        buildInvocations++;
        generatedOutput
          ..createSync(recursive: true)
          ..writeAsStringSync('built_$buildInvocations');
      },
    );

    fileSystem.file('Artifact.icuData.debug')
      ..createSync(recursive: true)
      ..writeAsStringSync('icu');

    final ResolvedFiles resolvedInputs = target.resolveInputs(environment);
    expect(
      resolvedInputs.sources.map((File f) => f.path),
      equals(<String>[stampFile.path, 'Artifact.icuData.debug', singleToolFile.path]),
    );
    expect(
      resolvedInputs.sources.map((File f) => f.path),
      isNot(contains(untrackedEngineFile.path)),
    );

    final buildSystem = FlutterBuildSystem(
      fileSystem: fileSystem,
      logger: logger,
      platform: platform,
    );

    final BuildResult firstRun = await buildSystem.build(target, environment);
    expect(firstRun.success, isTrue);
    expect(buildInvocations, 1);
    expect(
      buildManager.invokedResolvedArtifacts,
      equals(<String, String>{
        'local_engine_dir': localEngineDir.path,
        'icuData': 'Artifact.icuData.debug',
        'custom_host_tool': singleToolFile.path,
      }),
    );

    // Mutating a file inside localEngineDir without touching stampFile skips rebuild.
    untrackedEngineFile.writeAsStringSync('engine_v2');
    final BuildResult cachedRun = await buildSystem.build(target, environment);
    expect(cachedRun.success, isTrue);
    expect(buildInvocations, 1);

    // Updating stampFile invalidates the target and triggers a rebuild.
    stampFile.writeAsStringSync('stamp_v2');
    final BuildResult rebuiltRun = await buildSystem.build(target, environment);
    expect(rebuiltRun.success, isTrue);
    expect(buildInvocations, 2);
  });

  group('resolveExtensionOutputDir', () {
    final cases = <({String description, String pattern, String expectedPath})>[
      (
        description: 'substitutes {PROJECT_DIR}, {BUILD_MODE}, and {TARGET_PLATFORM}',
        pattern: '{PROJECT_DIR}/custom/{TARGET_PLATFORM}/{BUILD_MODE}',
        expectedPath: '/project/custom/linux-x64/profile',
      ),
      (
        description: 'substitutes {OUTPUT_DIR}',
        pattern: '{OUTPUT_DIR}/custom-out',
        expectedPath: '/project/build/custom-out',
      ),
      (
        description: 'resolves relative outputDir against projectDir',
        pattern: 'custom_out/{BUILD_MODE}',
        expectedPath: '/project/custom_out/profile',
      ),
    ];

    for (final (:String description, :String pattern, :String expectedPath) in cases) {
      test(description, () {
        final Directory projectDir = fileSystem.directory('/project');
        final Directory buildOutputDir = projectDir.childDirectory('build');
        final Directory resolved = resolveExtensionOutputDir(
          buildMode: .profile,
          buildOutputDir: buildOutputDir,
          fileSystem: fileSystem,
          projectDir: projectDir,
          target: ExtensionBuildTarget(
            description: 'description',
            name: 'custom-target',
            outputDir: pattern,
            targetPlatform: 'linux-x64',
          ),
        );
        expect(resolved.path, equals(expectedPath));
      });
    }

    test('allows projectDir and buildOutputDir paths containing braces', () {
      final Directory projectDir = fileSystem.directory('/home/user/{client}/project');
      final Directory buildOutputDir = projectDir.childDirectory('build');
      final Directory resolved = resolveExtensionOutputDir(
        buildMode: .profile,
        buildOutputDir: buildOutputDir,
        fileSystem: fileSystem,
        projectDir: projectDir,
        target: ExtensionBuildTarget(
          description: 'description',
          name: 'custom-target',
          outputDir: '{OUTPUT_DIR}/custom/{BUILD_MODE}',
          targetPlatform: 'linux-x64',
        ),
      );
      expect(resolved.path, equals('/home/user/{client}/project/build/custom/profile'));
    });

    test('throws ToolExit when outputDir contains unsupported placeholder like {BUILD_DIR}', () {
      final Directory projectDir = fileSystem.directory('/project');
      final Directory buildOutputDir = projectDir.childDirectory('build');
      expect(
        () => resolveExtensionOutputDir(
          buildMode: .profile,
          buildOutputDir: buildOutputDir,
          fileSystem: fileSystem,
          projectDir: projectDir,
          target: ExtensionBuildTarget(
            description: 'description',
            name: 'custom-target',
            outputDir: '{BUILD_DIR}/custom-out',
            targetPlatform: 'linux-x64',
          ),
        ),
        throwsToolExit(
          message: 'Unsupported placeholder "{BUILD_DIR}" in outputDir "{BUILD_DIR}/custom-out" for build target "custom-target".',
        ),
      );
    });

    test('resolves outputDir without {TARGET_PLATFORM} when targetPlatform is null and throws ToolExit if {TARGET_PLATFORM} is used', () {
      final Directory projectDir = fileSystem.directory('/project');
      final Directory buildOutputDir = projectDir.childDirectory('build');
      final Directory resolved = resolveExtensionOutputDir(
        buildMode: .release,
        buildOutputDir: buildOutputDir,
        fileSystem: fileSystem,
        projectDir: projectDir,
        target: ExtensionBuildTarget(
          description: 'Platform-agnostic target',
          name: 'agnostic-target',
          outputDir: '{OUTPUT_DIR}/agnostic/{BUILD_MODE}',
        ),
      );
      expect(resolved.path, equals('/project/build/agnostic/release'));

      expect(
        () => resolveExtensionOutputDir(
          buildMode: .release,
          buildOutputDir: buildOutputDir,
          fileSystem: fileSystem,
          projectDir: projectDir,
          target: ExtensionBuildTarget(
            description: 'Platform-agnostic target with invalid placeholder',
            name: 'agnostic-target',
            outputDir: '{OUTPUT_DIR}/{TARGET_PLATFORM}/{BUILD_MODE}',
          ),
        ),
        throwsToolExit(
          message:
              'Placeholder "{TARGET_PLATFORM}" in outputDir "{OUTPUT_DIR}/{TARGET_PLATFORM}/{BUILD_MODE}" '
              'requires targetPlatform to be set on build target "agnostic-target".',
        ),
      );
    });
  });

  test('BuiltInArtifacts, BuiltInHostArtifacts, Linux artifacts, and BuiltInTargets match host definitions', () {
    final buildTarget = ExtensionBuildTarget(
      description: 'Contract check build target',
      name: 'contract-build-target',
      outputDir: '{OUTPUT_DIR}/contract-build',
      targetPlatform: 'linux-x64',
      artifacts: const <ExtensionArtifact>{
        BuiltInArtifacts.flutterPatchedSdkPath,
        BuiltInArtifacts.genSnapshot,
        BuiltInArtifacts.icuData,
        ExtensionArtifact('linuxDesktopPath'),
        ExtensionArtifact('linuxHeaders'),
      },
      hostArtifacts: const <ExtensionHostArtifact>{
        BuiltInHostArtifacts.impellerc,
        BuiltInHostArtifacts.libtessellator,
      },
    );

    final Map<String, String> resolvedBuild = resolveExtensionBuildTargetArtifacts(
      artifacts: artifacts,
      buildMode: .debug,
      target: buildTarget,
    );
    expect(
      resolvedBuild.keys,
      unorderedEquals(<String>[
        BuiltInArtifacts.flutterPatchedSdkPath.name,
        BuiltInArtifacts.genSnapshot.name,
        BuiltInArtifacts.icuData.name,
        'linuxDesktopPath',
        'linuxHeaders',
        BuiltInHostArtifacts.impellerc.name,
        BuiltInHostArtifacts.libtessellator.name,
      ]),
    );

    final assembleTarget = ExtensionAssembleTarget(
      description: 'Contract check assemble target',
      name: 'contract-assemble-target',
      targetPlatform: 'linux-x64',
      inputs: const <ExtensionSource>[
        ExtensionSource.artifact(BuiltInArtifacts.flutterPatchedSdkPath),
        ExtensionSource.artifact(BuiltInArtifacts.genSnapshot),
        ExtensionSource.artifact(BuiltInArtifacts.icuData),
        ExtensionSource.artifact(ExtensionArtifact('linuxDesktopPath')),
        ExtensionSource.artifact(ExtensionArtifact('linuxHeaders')),
        ExtensionSource.hostArtifact(BuiltInHostArtifacts.impellerc),
        ExtensionSource.hostArtifact(BuiltInHostArtifacts.libtessellator),
      ],
    );

    final Map<String, String> resolvedAssemble = resolveExtensionAssembleTargetArtifacts(
      artifacts: artifacts,
      buildMode: .debug,
      target: assembleTarget,
    );
    expect(resolvedAssemble, equals(resolvedBuild));

    expect(BuiltInTargets.copyAssets, equals(const CopyAssets().name));
    expect(BuiltInTargets.kernelSnapshot, equals(const KernelSnapshot().name));
  });

  test('customArtifactRequestsForAssembleTarget returns null targetPlatforms when empty and filters all built-in names', () {
    final emptyPlatformTarget = ExtensionAssembleTarget(
      description: 'Platform-agnostic assemble target',
      name: 'agnostic-assemble',
      targetPlatform: '',
      inputs: const <ExtensionSource>[
        ExtensionSource.artifact(ExtensionArtifact('custom_sdk')),
        ExtensionSource.artifact(ExtensionArtifact('impellerc')),
        ExtensionSource.hostArtifact(ExtensionHostArtifact('icuData')),
        ExtensionSource.hostArtifact(ExtensionHostArtifact('custom_host_tool')),
      ],
    );
    final (:Set<String> artifactNames, :Set<String>? targetPlatforms) =
        customArtifactRequestsForAssembleTarget(emptyPlatformTarget);
    expect(artifactNames, equals(const <String>{'custom_sdk', 'custom_host_tool'}));
    expect(targetPlatforms, isNull);

    final buildTarget = ExtensionBuildTarget(
      description: 'Build target with misplaced built-in names',
      name: 'misplaced-builtins',
      outputDir: '{OUTPUT_DIR}/out',
      artifacts: const <ExtensionArtifact>{
        ExtensionArtifact('impellerc'),
        ExtensionArtifact('custom_engine_bin'),
      },
      hostArtifacts: const <ExtensionHostArtifact>{
        ExtensionHostArtifact('icuData'),
        ExtensionHostArtifact('custom_host_bin'),
      },
    );
    expect(
      customArtifactNamesForBuildTarget(buildTarget),
      equals(const <String>{'custom_engine_bin', 'custom_host_bin'}),
    );
  });

  test('rejects platform override on custom ExtensionArtifactSource', () async {
    final targetWithCustomPlatform = ExtensionAssembleTarget(
      description: 'Custom artifact with platform override',
      name: 'custom-platform-override',
      targetPlatform: 'custom-x64',
      inputs: const <ExtensionSource>[
        ExtensionSource.artifact(ExtensionArtifact('custom_sdk'), platform: 'custom-arm64'),
      ],
    );
    const expectedMessage =
        'Custom artifact "custom_sdk" does not support a "platform" override; '
        'use distinct artifact names per target platform.';

    expect(
      () => customArtifactRequestsForAssembleTarget(targetWithCustomPlatform),
      throwsToolExit(message: expectedMessage),
    );
    expect(
      () => resolveExtensionAssembleTargetArtifacts(
        artifacts: artifacts,
        buildMode: .debug,
        extensionArtifacts: const <String, ResolvedExtensionArtifact>{
          'custom_sdk': ResolvedExtensionArtifact(path: '/cache/custom_sdk'),
        },
        target: targetWithCustomPlatform,
      ),
      throwsToolExit(message: expectedMessage),
    );
    final ExtensionTarget target = _createTarget(
      inputs: targetWithCustomPlatform.inputs,
      targetPlatform: targetWithCustomPlatform.targetPlatform,
    );
    expect(() => target.resolveInputs(environment), throwsToolExit(message: expectedMessage));
  });
}

final class _StampTrackingExtensionTarget extends ExtensionTarget {
  _StampTrackingExtensionTarget({
    required super.assembleTarget,
    required super.buildManager,
    required super.extensionArtifacts,
    required this.onBuild,
  }) : super(dependencyResolver: (String dep) => fail('Unexpected dependency lookup: $dep'));

  final void Function() onBuild;

  @override
  Future<void> build(Environment environment) async {
    await super.build(environment);
    onBuild();
  }
}
