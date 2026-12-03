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
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/bundle.dart' hide defaultManifestPath;
import 'package:flutter_tools/src/bundle_builder.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_manifest.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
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
}) {
  final processManager = FakeProcessManager.any();
  final logger = BufferLogger.test();
  final platform = FakePlatform();
  final config = Config.test();
  final featureFlags = TestFeatureFlags();
  return BundleBuilder(
    androidSdkBuilder: androidSdkBuilder,
    context: _TestBundleBuilderContext(
      analytics: const NoOpAnalytics(),
      artifacts: artifacts ?? Artifacts.test(fileSystem: fileSystem),
      buildSystem: buildSystem,
      buildTargets: const BuildTargetsImpl(),
      cache: Cache.test(
        fileSystem: fileSystem,
        logger: logger,
        platform: platform,
        processManager: processManager,
      ),
      config: config,
      featureFlags: featureFlags,
      flutterVersion: FakeFlutterVersion(),
      fs: fileSystem,
      logger: logger,
      platform: platform,
      processManager: processManager,
      projectFactory: FlutterProjectFactory(
        config: config,
        featureFlags: featureFlags,
        fileSystem: fileSystem,
        logger: logger,
        plistParser: FakePlistParser(),
        xcode: FakeXcode(),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      ),
      visualStudio: _FakeVisualStudio(),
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
      context: _TestWriteBundleContext(
        artifacts: artifacts,
        fs: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(),
        processManager: processManager,
      ),
      impellerStatus: ImpellerStatus.platformDefault,
      projectDir: fileSystem.currentDirectory,
      targetPlatform: TargetPlatform.tester,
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
      final platform = FakePlatform();
      final cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.empty());
      final projectFactory = FlutterProjectFactory(
        config: Config.test(),
        featureFlags: TestFeatureFlags(),
        fileSystem: fileSystem,
        logger: logger,
        plistParser: FakePlistParser(),
        xcode: FakeXcode(),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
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
          cache: cache,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          projectFactory: projectFactory,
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
}

class _TestBundleBuilderContext implements BundleBuilderContext {
  const _TestBundleBuilderContext({
    required this.analytics,
    required this.artifacts,
    required this.buildSystem,
    required this.buildTargets,
    required this.cache,
    required this.config,
    required this.featureFlags,
    required this.flutterVersion,
    required this.fs,
    required this.logger,
    required this.platform,
    required this.processManager,
    required this.projectFactory,
    required this.visualStudio,
  });

  @override
  final Analytics analytics;

  @override
  final Artifacts artifacts;

  @override
  final BuildSystem buildSystem;

  @override
  final BuildTargets buildTargets;

  @override
  final Cache cache;

  @override
  final Config config;

  @override
  final FeatureFlags featureFlags;

  @override
  final FlutterVersion flutterVersion;

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final Platform platform;

  @override
  final ProcessManager processManager;

  @override
  final FlutterProjectFactory projectFactory;

  @override
  final VisualStudio visualStudio;
}

class _TestWriteBundleContext implements WriteBundleContext {
  const _TestWriteBundleContext({
    required this.artifacts,
    required this.fs,
    required this.logger,
    required this.platform,
    required this.processManager,
  });

  @override
  final Artifacts artifacts;

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final Platform platform;

  @override
  final ProcessManager processManager;
}

class _FakeVisualStudio extends Fake implements VisualStudio {}

class _TestFuchsiaAssetBuilderContext implements fuchsia_asset_builder.FuchsiaAssetBuilderContext {
  const _TestFuchsiaAssetBuilderContext({
    required this.cache,
    required this.fs,
    required this.logger,
    required this.platform,
    required this.projectFactory,
  });

  @override
  final Cache cache;

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final Platform platform;

  @override
  final FlutterProjectFactory projectFactory;
}

class FakeAssetBundle extends Fake implements AssetBundle {
  @override
  final entries = <String, AssetBundleEntry>{};
}
