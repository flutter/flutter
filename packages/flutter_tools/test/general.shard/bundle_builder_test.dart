// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/exceptions.dart';
import 'package:flutter_tools/src/bundle.dart' hide defaultManifestPath;
import 'package:flutter_tools/src/bundle_builder.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/flutter_manifest.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../bin/fuchsia_asset_builder.dart' as fuchsia_asset_builder;
import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';
import '../src/test_build_system.dart';

BundleBuilder createBundleBuilder({
  required BuildSystem buildSystem,
  required FileSystem fileSystem,
  AndroidSdk? Function()? androidSdkBuilder,
  Artifacts? artifacts,
  Logger? logger,
}) {
  final processManager = FakeProcessManager.any();
  final Logger resolvedLogger = logger ?? BufferLogger.test();
  final platform = FakePlatform();
  return BundleBuilder(
    analytics: const NoOpAnalytics(),
    androidSdkBuilder: androidSdkBuilder,
    buildSystem: buildSystem,
    buildTargets: const BuildTargetsImpl(),
    featureFlags: TestFeatureFlags(),
    toolContext: FakeToolContext(
      artifacts: artifacts ?? Artifacts.test(fileSystem: fileSystem),
      cache: Cache.test(
        fileSystem: fileSystem,
        logger: resolvedLogger,
        platform: platform,
        processManager: processManager,
      ),
      config: Config.test(),
      flutterVersion: FakeFlutterVersion(),
      fs: fileSystem,
      logger: resolvedLogger,
      platform: platform,
      processManager: processManager,
    ),
  );
}

// Tests for BundleBuilder.
void main() {
  test('Copies assets to expected directory after building', () async {
    final fileSystem = MemoryFileSystem.test();
    final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true), (
      Target target,
      Environment environment,
    ) {
      environment.outputDir.childFile('kernel_blob.bin').createSync(recursive: true);
      environment.outputDir.childFile('isolate_snapshot_data').createSync();
      environment.outputDir.childFile('vm_snapshot_data').createSync();
      environment.outputDir.childFile('LICENSE').createSync(recursive: true);
    });

    await createBundleBuilder(buildSystem: buildSystem, fileSystem: fileSystem).build(
      platform: TargetPlatform.ios,
      buildInfo: BuildInfo.debug,
      project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      mainPath: fileSystem.path.join('lib', 'main.dart'),
      assetDirPath: 'example',
      depfilePath: 'example.d',
      buildSystem: buildSystem,
    );
    expect(fileSystem.file(fileSystem.path.join('example', 'kernel_blob.bin')).existsSync(), true);
    expect(fileSystem.file(fileSystem.path.join('example', 'LICENSE')).existsSync(), true);
    expect(fileSystem.file(fileSystem.path.join('example.d')).existsSync(), false);
  });

  test('BundleBuilder propagates local engine options to build system Environment', () async {
    final fileSystem = MemoryFileSystem.test();
    late Environment capturedEnvironment;
    final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true), (
      Target target,
      Environment environment,
    ) {
      capturedEnvironment = environment;
      environment.outputDir.childFile('kernel_blob.bin').createSync(recursive: true);
      environment.outputDir.childFile('isolate_snapshot_data').createSync();
      environment.outputDir.childFile('vm_snapshot_data').createSync();
      environment.outputDir.childFile('LICENSE').createSync(recursive: true);
    });

    await createBundleBuilder(
      buildSystem: buildSystem,
      fileSystem: fileSystem,
      artifacts: Artifacts.testLocalEngine(
        localEngine: 'engine/src/out/ios_debug',
        localEngineHost: 'engine/src/out/host_debug',
        fileSystem: fileSystem,
      ),
    ).build(
      platform: TargetPlatform.ios,
      buildInfo: BuildInfo.debug,
      project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      mainPath: fileSystem.path.join('lib', 'main.dart'),
      assetDirPath: 'example',
      depfilePath: 'example.d',
      buildSystem: buildSystem,
    );

    expect(capturedEnvironment.artifacts.usesLocalArtifacts, isTrue);
    expect(capturedEnvironment.artifacts.localEngineInfo, isNotNull);
    expect(
      capturedEnvironment.artifacts.localEngineInfo?.targetOutPath,
      'engine/src/out/ios_debug',
    );
    expect(capturedEnvironment.artifacts.localEngineInfo?.hostOutPath, 'engine/src/out/host_debug');
    expect(capturedEnvironment.engineVersion, isNull);
    expect(capturedEnvironment.visualStudio, isNotNull);
  });

  test('writeBundle applies transformations to any assets that have them defined', () async {
    final fileSystem = MemoryFileSystem.test();
    final File asset = fileSystem.file('my-asset.txt')
      ..createSync()
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final artifacts = Artifacts.test();

    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <Pattern>[
          artifacts.getArtifactPath(Artifact.engineDartBinary),
          'run',
          'increment',
          '--input=/.tmp_rand0/rand0/my-asset.txt-transformOutput0.txt',
          '--output=/.tmp_rand0/rand0/my-asset.txt-transformOutput1.txt',
        ],
        onRun: (List<String> command) {
          final ArgResults argParseResults =
              (ArgParser()
                    ..addOption('input', mandatory: true)
                    ..addOption('output', mandatory: true))
                  .parse(command);

          final File inputFile = fileSystem.file(argParseResults['input']);
          final File outputFile = fileSystem.file(argParseResults['output']);

          expect(inputFile, exists);
          outputFile
            ..createSync()
            ..writeAsBytesSync(
              Uint8List.fromList(inputFile.readAsBytesSync().map((int b) => b + 1).toList()),
            );
        },
      ),
    ]);

    final bundle = FakeAssetBundle()
      ..entries['my-asset.txt'] = AssetBundleEntry(
        DevFSFileContent(asset),
        kind: AssetKind.regular,
        transformers: const <AssetTransformerEntry>[
          AssetTransformerEntry(package: 'increment', args: <String>[]),
        ],
      );

    final Directory bundleDir = fileSystem.directory(
      getAssetBuildDirectory(Config.test(), fileSystem),
    );

    await writeBundle(
      bundleDir,
      bundle.entries,
      buildMode: BuildMode.debug,
      impellerStatus: ImpellerStatus.platformDefault,
      projectDir: fileSystem.currentDirectory,
      targetPlatform: TargetPlatform.tester,
      toolContext: FakeToolContext(
        artifacts: artifacts,
        fs: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(),
        processManager: processManager,
      ),
    );

    final File outputAssetFile = fileSystem.file('build/flutter_assets/my-asset.txt');
    expect(outputAssetFile, exists);
    expect(outputAssetFile.readAsBytesSync(), orderedEquals(<int>[2, 3, 4]));
  });

  test('Handles build system failure', () {
    final fileSystem = MemoryFileSystem.test();
    final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: false));
    expect(
      () => createBundleBuilder(buildSystem: buildSystem, fileSystem: fileSystem).build(
        platform: TargetPlatform.ios,
        buildInfo: BuildInfo.debug,
        project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
        mainPath: 'lib/main.dart',
        assetDirPath: 'example',
        depfilePath: 'example.d',
        buildSystem: buildSystem,
      ),
      throwsToolExit(),
    );
  });

  for (final verbose in <bool>[false, true]) {
    test(
      'BundleBuilder ${verbose ? 'logs' : 'omits'} non-fatal target exception when verbose is $verbose',
      () async {
        final fileSystem = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final stackTrace = StackTrace.fromString('fake stack trace');
        final BuildSystem buildSystem = TestBuildSystem.all(
          BuildResult(
            success: false,
            exceptions: <String, ExceptionMeasurement>{
              'kernel_snapshot_program': ExceptionMeasurement(
                'kernel_snapshot_program',
                const DartCompilationException(),
                stackTrace,
              ),
            },
          ),
        );
        await expectLater(
          () =>
              createBundleBuilder(
                buildSystem: buildSystem,
                fileSystem: fileSystem,
                logger: verbose ? VerboseLogger(logger) : logger,
              ).build(
                platform: TargetPlatform.ios,
                buildInfo: BuildInfo.debug,
                project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
                mainPath: 'lib/main.dart',
                assetDirPath: 'example',
                depfilePath: 'example.d',
                buildSystem: buildSystem,
              ),
          throwsToolExit(message: 'Failed to build bundle.'),
        );
        expect(
          logger.errorText,
          verbose
              ? contains('Target kernel_snapshot_program failed: Dart compilation failed.')
              : isEmpty,
        );
      },
    );
  }

  test('Passes correct defines to build system', () async {
    final fileSystem = MemoryFileSystem.test();
    final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
    final String mainPath = fileSystem.path.join('lib', 'main.dart');
    const assetDirPath = 'example';
    const depfilePath = 'example.d';
    Environment? env;
    final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true), (
      Target target,
      Environment environment,
    ) {
      env = environment;
      environment.outputDir.childFile('kernel_blob.bin').createSync(recursive: true);
      environment.outputDir.childFile('isolate_snapshot_data').createSync();
      environment.outputDir.childFile('vm_snapshot_data').createSync();
      environment.outputDir.childFile('LICENSE').createSync(recursive: true);
    });

    await createBundleBuilder(buildSystem: buildSystem, fileSystem: fileSystem).build(
      platform: TargetPlatform.ios,
      buildInfo: const BuildInfo(
        BuildMode.debug,
        null,
        trackWidgetCreation: true,
        frontendServerStarterPath: 'path/to/frontend_server_starter.dart',
        extraFrontEndOptions: <String>['test1', 'test2'],
        extraGenSnapshotOptions: <String>['test3', 'test4'],
        fileSystemRoots: <String>['test5', 'test6'],
        fileSystemScheme: 'test7',
        dartDefines: <String>['test8', 'test9'],
        treeShakeIcons: true,
        packageConfigPath: '.dart_tool/package_config.json',
      ),
      project: project,
      mainPath: mainPath,
      assetDirPath: assetDirPath,
      depfilePath: depfilePath,
      buildSystem: buildSystem,
    );

    expect(env, isNotNull);
    expect(env!.defines[kBuildMode], 'debug');
    expect(env!.defines[kTargetPlatform], 'ios');
    expect(env!.defines[kTargetFile], mainPath);
    expect(env!.defines[kTrackWidgetCreation], 'true');
    expect(env!.defines[kFrontendServerStarterPath], 'path/to/frontend_server_starter.dart');
    expect(env!.defines[kExtraFrontEndOptions], 'test1,test2');
    expect(env!.defines[kExtraGenSnapshotOptions], 'test3,test4');
    expect(env!.defines[kFileSystemRoots], 'test5,test6');
    expect(env!.defines[kFileSystemScheme], 'test7');
    expect(env!.defines[kDartDefines], encodeDartDefines(<String>['test8', 'test9']));
    expect(env!.defines[kIconTreeShakerFlag], 'true');
    expect(env!.defines[kDeferredComponents], 'false');
  });

  test('--enable-experiment is removed from getDefaultCachedKernelPath hash', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final config = Config.test();

    expect(
      getDefaultCachedKernelPath(
        trackWidgetCreation: true,
        dartDefines: <String>[],
        extraFrontEndOptions: <String>['--enable-experiment=foo'],
        fileSystem: fileSystem,
        config: config,
      ),
      'build/cache.dill.track.dill',
    );

    expect(
      getDefaultCachedKernelPath(
        trackWidgetCreation: true,
        dartDefines: <String>['foo=bar'],
        extraFrontEndOptions: <String>['--enable-experiment=foo'],
        fileSystem: fileSystem,
        config: config,
      ),
      'build/06ad47d8e64bd28de537b62ff85357c4.cache.dill.track.dill',
    );

    expect(
      getDefaultCachedKernelPath(
        trackWidgetCreation: false,
        dartDefines: <String>[],
        extraFrontEndOptions: <String>['--enable-experiment=foo'],
        fileSystem: fileSystem,
        config: config,
      ),
      'build/cache.dill',
    );

    expect(
      getDefaultCachedKernelPath(
        trackWidgetCreation: true,
        dartDefines: <String>[],
        extraFrontEndOptions: <String>['--enable-experiment=foo', '--foo=bar'],
        fileSystem: fileSystem,
        config: config,
      ),
      'build/95b595cca01caa5f0ca0a690339dd7f6.cache.dill.track.dill',
    );
  });

  test('TargetModel isolates getDefaultCachedKernelPath hash', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final config = Config.test();

    final String pathWithFlutter = getDefaultCachedKernelPath(
      trackWidgetCreation: true,
      dartDefines: <String>[],
      fileSystem: fileSystem,
      config: config,
      targetModel: TargetModel.flutter,
    );

    final String pathWithDartdevc = getDefaultCachedKernelPath(
      trackWidgetCreation: true,
      dartDefines: <String>[],
      fileSystem: fileSystem,
      config: config,
      targetModel: TargetModel.dartdevc,
    );

    final String pathWithoutTarget = getDefaultCachedKernelPath(
      trackWidgetCreation: true,
      dartDefines: <String>[],
      fileSystem: fileSystem,
      config: config,
    );

    expect(pathWithFlutter, isNot(pathWithDartdevc));
    expect(pathWithFlutter, isNot(pathWithoutTarget));
    expect(pathWithDartdevc, isNot(pathWithoutTarget));
  });

  test('Release bundle includes native assets', () async {
    final fileSystem = MemoryFileSystem.test();
    final dependencies = <String>[];
    final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true), (
      Target target,
      Environment environment,
    ) {
      for (final Target dep in target.dependencies) {
        dependencies.add(dep.name);
      }
    });
    await createBundleBuilder(buildSystem: buildSystem, fileSystem: fileSystem).build(
      platform: TargetPlatform.ios,
      buildInfo: BuildInfo.release,
      project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      mainPath: fileSystem.path.join('lib', 'main.dart'),
      assetDirPath: 'example',
      depfilePath: 'example.d',
      buildSystem: buildSystem,
    );
    expect(dependencies, contains('install_code_assets'));
  });

  test(
    'fuchsia_asset_builder.run writes assets, manifest, and depfile without AppContext',
    () async {
      final fileSystem = MemoryFileSystem.test();
      fileSystem.file('pubspec.yaml')
        ..createSync()
        ..writeAsStringSync('''
name: my_project
flutter:
  assets:
    - assets/foo.txt
''');
      fileSystem.file('assets/foo.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('hello fuchsia');
      fileSystem.file('.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"configVersion": 2, "packages": [{"name": "my_project", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.0"}]}',
        );
      fileSystem.file('.dart_tool/package_graph.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"configVersion": 1, "packages": [{"name": "my_project", "dependencies": [], "devDependencies": []}], "roots": ["my_project"]}',
        );

      final logger = BufferLogger.test();
      final toolContext = FakeToolContext(
        fs: fileSystem,
        logger: logger,
        cache: Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.empty()),
      );

      await fuchsia_asset_builder.run(
        <String>[
          '--packages=.dart_tool/package_config.json',
          '--asset-dir=out/assets',
          '--manifest=pubspec.yaml',
          '--asset-manifest-out=out/fuchsia.manifest',
          '--component-name=my_component',
          '--depfile=out/assets.d',
        ],
        context: _TestFuchsiaAssetBuilderContext(
          fs: fileSystem,
          logger: logger,
          toolContext: toolContext,
        ),
      );

      expect(logger.errorText, isEmpty);
      expect(fileSystem.file('out/assets/assets/foo.txt'), exists);
      expect(fileSystem.file('out/assets/assets/foo.txt').readAsStringSync(), 'hello fuchsia');
      expect(fileSystem.file('out/fuchsia.manifest'), exists);
      expect(
        fileSystem.file('out/fuchsia.manifest').readAsStringSync(),
        contains('data/my_component/assets/foo.txt=out/assets/assets/foo.txt\n'),
      );
      expect(fileSystem.file('out/assets.d'), exists);
      expect(
        fileSystem.file('out/assets.d').readAsStringSync(),
        allOf(contains('out/fuchsia.manifest:'), contains('assets/foo.txt')),
      );
    },
  );

  test('forwards androidSdkBuilder lazily to Environment', () async {
    final fileSystem = MemoryFileSystem.test();
    final fakeAndroidSdk = FakeAndroidSdk();
    var sdkEvaluations = 0;
    var evaluatedBeforeAccess = true;
    AndroidSdk? capturedAndroidSdk;
    final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true), (
      Target target,
      Environment environment,
    ) {
      evaluatedBeforeAccess = sdkEvaluations > 0;
      capturedAndroidSdk = environment.androidSdk;
    });
    await createBundleBuilder(
      androidSdkBuilder: () {
        sdkEvaluations++;
        return fakeAndroidSdk;
      },
      buildSystem: buildSystem,
      fileSystem: fileSystem,
    ).build(
      platform: TargetPlatform.android_arm64,
      buildInfo: BuildInfo.debug,
      project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      mainPath: fileSystem.path.join('lib', 'main.dart'),
      assetDirPath: 'example',
      depfilePath: 'example.d',
    );

    expect(evaluatedBeforeAccess, isFalse);
    expect(sdkEvaluations, 1);
    expect(capturedAndroidSdk, same(fakeAndroidSdk));
  });

  test(
    'writeBundle converts ShaderCompilerException into ToolExit when shader compilation fails',
    () async {
      final fileSystem = MemoryFileSystem.test();
      final String shaderRelativePath = fileSystem.path.join('shaders', 'my_shader.frag');
      final File shaderAsset = fileSystem.file(shaderRelativePath)
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}');
      final artifacts = Artifacts.test();
      final String impellerc = artifacts.getHostArtifact(HostArtifact.impellerc).path;
      fileSystem.file(impellerc).createSync(recursive: true);

      final String inputShaderPath = shaderAsset.path;
      final String outputShaderPath = fileSystem.path.join(
        'build',
        'unit_test_assets',
        'shaders',
        'my_shader.frag',
      );
      final outputSpirvPath = '$outputShaderPath.spirv';
      final String shaderLibPath = fileSystem.path.join(
        fileSystem.file(impellerc).parent.absolute.path,
        'shader_lib',
      );

      final processManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: <String>[
            impellerc,
            '--sksl',
            '--runtime-stage-vulkan',
            '--iplr',
            '--sl=$outputShaderPath',
            '--spirv=$outputSpirvPath',
            '--input=$inputShaderPath',
            '--input-type=frag',
            '--include=${shaderAsset.parent.path}',
            '--include=$shaderLibPath',
          ],
          exitCode: 1,
          stderr: 'Could not write file to "$outputShaderPath"',
        ),
        FakeCommand(
          command: <String>[
            impellerc,
            '--runtime-stage-vulkan',
            '--iplr',
            '--sl=$outputShaderPath',
            '--spirv=$outputSpirvPath',
            '--input=$inputShaderPath',
            '--input-type=frag',
            '--include=${shaderAsset.parent.path}',
            '--include=$shaderLibPath',
          ],
          exitCode: 1,
          stderr: 'Could not write file to "$outputShaderPath"',
        ),
      ]);

      final bundle = FakeAssetBundle()
        ..entries[shaderRelativePath] = AssetBundleEntry(
          DevFSFileContent(shaderAsset),
          kind: AssetKind.shader,
          transformers: const <AssetTransformerEntry>[],
        );

      final Directory bundleDir = fileSystem.directory(
        fileSystem.path.join('build', 'unit_test_assets'),
      );
      final logger = BufferLogger.test();

      await expectLater(
        () => writeBundle(
          bundleDir,
          bundle.entries,
          targetPlatform: TargetPlatform.tester,
          impellerStatus: ImpellerStatus.platformDefault,
          projectDir: fileSystem.currentDirectory,
          buildMode: BuildMode.debug,
          toolContext: FakeToolContext(
            artifacts: artifacts,
            fs: fileSystem,
            logger: logger,
            platform: FakePlatform(),
            processManager: processManager,
          ),
        ),
        throwsToolExit(
          message:
              'Shader compilation of "$inputShaderPath" to "$outputShaderPath" '
              'failed with exit code 1.\n'
              'The shader compiler (impellerc) failed to write the output file.\n'
              'Ensure the build/ directory is writable and concurrent flutter test '
              'runs are not racing on it.\n'
              'Could not write file to "$outputShaderPath"',
        ),
      );
      expect(logger.errorText, contains('Could not write file to "$outputShaderPath"'));
      expect(processManager, hasNoRemainingExpectations);
    },
  );
}

class _TestFuchsiaAssetBuilderContext implements fuchsia_asset_builder.FuchsiaAssetBuilderContext {
  const _TestFuchsiaAssetBuilderContext({
    required this.fs,
    required this.logger,
    required this.toolContext,
  });

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final ToolContext toolContext;
}

class FakeAssetBundle extends Fake implements AssetBundle {
  @override
  final entries = <String, AssetBundleEntry>{};
}
