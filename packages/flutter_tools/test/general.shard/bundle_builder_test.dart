// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/bundle.dart' hide defaultManifestPath;
import 'package:flutter_tools/src/bundle_builder.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/flutter_manifest.dart';
import 'package:flutter_tools/src/globals.dart' as globals;
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';

import '../src/common.dart';
import '../src/context.dart';
import '../src/fake_process_manager.dart';
import '../src/test_build_system.dart';

// Tests for BundleBuilder.
void main() {
  testUsingContext(
    'Copies assets to expected directory after building',
    () async {
      final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        environment.outputDir.childFile('kernel_blob.bin').createSync(recursive: true);
        environment.outputDir.childFile('isolate_snapshot_data').createSync();
        environment.outputDir.childFile('vm_snapshot_data').createSync();
        environment.outputDir.childFile('LICENSE').createSync(recursive: true);
      });

      await BundleBuilder().build(
        platform: TargetPlatform.ios,
        buildInfo: BuildInfo.debug,
        project: FlutterProject.fromDirectoryTest(globals.fs.currentDirectory),
        mainPath: globals.fs.path.join('lib', 'main.dart'),
        assetDirPath: 'example',
        depfilePath: 'example.d',
        buildSystem: buildSystem,
      );
      expect(
        globals.fs.file(globals.fs.path.join('example', 'kernel_blob.bin')).existsSync(),
        true,
      );
      expect(globals.fs.file(globals.fs.path.join('example', 'LICENSE')).existsSync(), true);
      expect(globals.fs.file(globals.fs.path.join('example.d')).existsSync(), false);
    },
    overrides: <Type, Generator>{
      FileSystem: () => MemoryFileSystem.test(),
      ProcessManager: () => FakeProcessManager.any(),
    },
  );

  testUsingContext(
    'BundleBuilder propagates local engine options to build system Environment',
    () async {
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

      await BundleBuilder().build(
        platform: TargetPlatform.ios,
        buildInfo: BuildInfo.debug,
        project: FlutterProject.fromDirectoryTest(globals.fs.currentDirectory),
        mainPath: globals.fs.path.join('lib', 'main.dart'),
        assetDirPath: 'example',
        depfilePath: 'example.d',
        buildSystem: buildSystem,
      );

      expect(capturedEnvironment.artifacts.usesLocalArtifacts, isTrue);
      expect(capturedEnvironment.artifacts.localEngineInfo, isNotNull);
      expect(capturedEnvironment.artifacts.localEngineInfo?.localTargetName, 'ios_debug');
      expect(capturedEnvironment.artifacts.localEngineInfo?.localHostName, 'host_debug');
      expect(capturedEnvironment.engineVersion, isNull);
    },
    overrides: <Type, Generator>{
      FileSystem: () => MemoryFileSystem.test(),
      ProcessManager: () => FakeProcessManager.any(),
      Artifacts: () => Artifacts.testLocalEngine(
        localEngine: 'engine/src/out/ios_debug',
        localEngineHost: 'engine/src/out/host_debug',
      ),
    },
  );

  testWithoutContext(
    'writeBundle applies transformations to any assets that have them defined',
    () async {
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
        targetPlatform: TargetPlatform.tester,
        impellerStatus: ImpellerStatus.platformDefault,
        processManager: processManager,
        fileSystem: fileSystem,
        artifacts: artifacts,
        logger: BufferLogger.test(),
        projectDir: fileSystem.currentDirectory,
        buildMode: BuildMode.debug,
        platform: FakePlatform(),
      );

      final File outputAssetFile = fileSystem.file('build/flutter_assets/my-asset.txt');
      expect(outputAssetFile, exists);
      expect(outputAssetFile.readAsBytesSync(), orderedEquals(<int>[2, 3, 4]));
    },
  );

  testUsingContext(
    'Handles build system failure',
    () {
      expect(
        () => BundleBuilder().build(
          platform: TargetPlatform.ios,
          buildInfo: BuildInfo.debug,
          project: FlutterProject.fromDirectoryTest(globals.fs.currentDirectory),
          mainPath: 'lib/main.dart',
          assetDirPath: 'example',
          depfilePath: 'example.d',
          buildSystem: TestBuildSystem.all(BuildResult(success: false)),
        ),
        throwsToolExit(),
      );
    },
    overrides: <Type, Generator>{
      FileSystem: () => MemoryFileSystem.test(),
      ProcessManager: () => FakeProcessManager.any(),
    },
  );

  testUsingContext(
    'Passes correct defines to build system',
    () async {
      final FlutterProject project = FlutterProject.fromDirectoryTest(globals.fs.currentDirectory);
      final String mainPath = globals.fs.path.join('lib', 'main.dart');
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

      await BundleBuilder().build(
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
    },
    overrides: <Type, Generator>{
      FileSystem: () => MemoryFileSystem.test(),
      ProcessManager: () => FakeProcessManager.any(),
    },
  );

  testWithoutContext('--enable-experiment is removed from getDefaultCachedKernelPath hash', () {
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

  testWithoutContext('TargetModel isolates getDefaultCachedKernelPath hash', () {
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

  testUsingContext(
    'Release bundle includes native assets',
    () async {
      final dependencies = <String>[];
      final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        for (final Target dep in target.dependencies) {
          dependencies.add(dep.name);
        }
      });
      await BundleBuilder().build(
        platform: TargetPlatform.ios,
        buildInfo: BuildInfo.release,
        project: FlutterProject.fromDirectoryTest(globals.fs.currentDirectory),
        mainPath: globals.fs.path.join('lib', 'main.dart'),
        assetDirPath: 'example',
        depfilePath: 'example.d',
        buildSystem: buildSystem,
      );
      expect(dependencies, contains('install_code_assets'));
    },
    overrides: <Type, Generator>{
      FileSystem: () => MemoryFileSystem.test(),
      ProcessManager: () => FakeProcessManager.any(),
    },
  );

  testWithoutContext(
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
          processManager: processManager,
          fileSystem: fileSystem,
          artifacts: artifacts,
          logger: logger,
          projectDir: fileSystem.currentDirectory,
          buildMode: BuildMode.debug,
          platform: FakePlatform(),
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

class FakeAssetBundle extends Fake implements AssetBundle {
  @override
  final entries = <String, AssetBundleEntry>{};
}
