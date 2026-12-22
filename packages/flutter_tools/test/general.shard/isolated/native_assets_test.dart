// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:code_assets/code_assets.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/targets/native_assets.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/dart/package_map.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/isolated/native_assets/dart_hook_result.dart';
import 'package:flutter_tools/src/isolated/native_assets/native_assets.dart';
import 'package:flutter_tools/src/isolated/native_assets/targets.dart';
import 'package:flutter_tools/src/isolated/native_assets/test/native_assets.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:package_config/package_config_types.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';
import 'fake_native_assets_build_runner.dart';

final _anyPath = RegExp('.+');

void main() {
  late FakeProcessManager processManager;
  late Environment environment;
  late Artifacts artifacts;
  late FileSystem fileSystem;
  late BufferLogger logger;
  late Uri projectUri;

  setUp(() {
    processManager = FakeProcessManager.empty();
    logger = BufferLogger.test();
    artifacts = Artifacts.test();
    fileSystem = MemoryFileSystem.test();
    environment = Environment.test(
      fileSystem.currentDirectory,
      inputs: <String, String>{},
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      processManager: processManager,
      fileSystem: fileSystem,
      logger: logger,
      projectDir: fileSystem.directory('/project'),
    );
    environment.buildDir.createSync(recursive: true);
    projectUri = environment.projectDir.uri;
  });

  test('Native assets: non-bundled libraries require no copying', () async {
    final File packageConfig = environment.projectDir.childFile('.dart_tool/package_config.json');
    final Uri nonFlutterTesterAssetUri = environment.buildDir.childFile('native_assets.json').uri;
    await packageConfig.parent.create();
    await packageConfig.create();

    final File directSoFile = environment.projectDir.childFile('direct.so');
    directSoFile.writeAsBytesSync(<int>[]);

    CodeAsset makeCodeAsset(String name, LinkMode linkMode, [Uri? file]) =>
        CodeAsset(package: 'bar', name: name, linkMode: linkMode, file: file);

    final environmentDefines = <String, String>{kBuildMode: BuildMode.release.cliName};
    final codeAssets = <CodeAsset>[
      makeCodeAsset('malloc', LookupInProcess()),
      makeCodeAsset('free', LookupInExecutable()),
      makeCodeAsset('draw', DynamicLoadingSystem(Uri.file('/usr/lib/skia.so'))),
    ];
    final DartHooksResult dartHookResult = await runFlutterSpecificHooks(
      environmentDefines: environmentDefines,
      targetPlatform: TargetPlatform.linux_x64,
      projectUri: projectUri,
      fileSystem: fileSystem,
      featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
      logger: logger,
      buildRunner: FakeFlutterNativeAssetsBuildRunner(
        packagesWithNativeAssetsResult: <String>['bar'],
        buildResult: FakeFlutterNativeAssetsBuilderResult.fromAssets(),
        linkResult: FakeFlutterNativeAssetsBuilderResult.fromAssets(codeAssets: codeAssets),
      ),
      buildCodeAssets: const BuildCodeAssetsOptions(appBuildDirectory: null),
      buildDataAssets: true,
      recordedUsesFile: null,
    );
    await installCodeAssets(
      dartHookResult: dartHookResult,
      environmentDefines: environmentDefines,
      targetPlatform: TargetPlatform.windows_x64,
      projectUri: projectUri,
      fileSystem: fileSystem,
      logger: logger,
      processManager: processManager,
      nativeAssetsFileUri: nonFlutterTesterAssetUri,
      targetUri: projectUri.resolve(
        '${getBuildDirectory(Config.test(), fileSystem)}/native_assets/test/',
      ),
    );
    expect(logger.traceText, isNot(contains('Copying native assets to')));
  });

  test('build with assets but not enabled', () async {
    final File packageConfig = environment.projectDir.childFile('.dart_tool/package_config.json');
    await packageConfig.parent.create();
    await packageConfig.create();
    expect(
      () => runFlutterSpecificHooks(
        environmentDefines: <String, String>{kBuildMode: BuildMode.debug.cliName},
        targetPlatform: TargetPlatform.windows_x64,
        projectUri: projectUri,
        fileSystem: fileSystem,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        buildRunner: FakeFlutterNativeAssetsBuildRunner(
          packagesWithNativeAssetsResult: <String>['bar'],
        ),
        buildCodeAssets: const BuildCodeAssetsOptions(appBuildDirectory: null),
        buildDataAssets: true,
        recordedUsesFile: null,
      ),
      throwsToolExit(message: 'Enable code assets using `flutter config --enable-native-assets`'),
    );
  });

  test('build no assets', () async {
    final File packageConfig = environment.projectDir.childFile('.dart_tool/package_config.json');
    final Uri nonFlutterTesterAssetUri = environment.buildDir
        .childFile(InstallCodeAssets.nativeAssetsFilename)
        .uri;
    await packageConfig.parent.create();
    await packageConfig.create();

    final environmentDefines = <String, String>{kBuildMode: BuildMode.debug.cliName};
    final DartHooksResult dartHookResult = await runFlutterSpecificHooks(
      environmentDefines: environmentDefines,
      targetPlatform: TargetPlatform.windows_x64,
      projectUri: projectUri,
      fileSystem: fileSystem,
      featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
      logger: logger,
      buildRunner: FakeFlutterNativeAssetsBuildRunner(
        packagesWithNativeAssetsResult: <String>['bar'],
      ),
      buildCodeAssets: const BuildCodeAssetsOptions(appBuildDirectory: null),
      buildDataAssets: true,
      recordedUsesFile: null,
    );
    final Directory targetDirectory = environment.buildDir.childDirectory('native_assets');
    await installCodeAssets(
      dartHookResult: dartHookResult,
      environmentDefines: environmentDefines,
      targetPlatform: TargetPlatform.windows_x64,
      projectUri: projectUri,
      fileSystem: fileSystem,
      logger: logger,
      processManager: processManager,
      nativeAssetsFileUri: nonFlutterTesterAssetUri,
      targetUri: targetDirectory.uri,
    );
    expect(
      await fileSystem.file(nonFlutterTesterAssetUri).readAsString(),
      isNot(contains('package:bar/bar.dart')),
    );
    expect(targetDirectory, exists);
  });

  test('Native assets build error', () async {
    final File packageConfig = environment.projectDir.childFile('.dart_tool/package_config.json');
    await packageConfig.parent.create();
    await packageConfig.create();
    expect(
      () => runFlutterSpecificHooks(
        environmentDefines: <String, String>{kBuildMode: BuildMode.debug.cliName},
        targetPlatform: TargetPlatform.linux_x64,
        projectUri: projectUri,
        fileSystem: fileSystem,
        featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
        logger: logger,
        buildRunner: FakeFlutterNativeAssetsBuildRunner(
          packagesWithNativeAssetsResult: <String>['bar'],
          buildResult: null,
        ),
        buildCodeAssets: const BuildCodeAssetsOptions(appBuildDirectory: null),
        buildDataAssets: true,
        recordedUsesFile: null,
      ),
      throwsToolExit(message: 'Building native assets failed. See the logs for more details.'),
    );
  });

  test('Native assets: no duplicate assets with linking', () async {
    final File packageConfig = environment.projectDir.childFile('.dart_tool/package_config.json');
    await packageConfig.parent.create();
    await packageConfig.create();

    final File directSoFile = environment.projectDir.childFile('direct.so');
    directSoFile.writeAsBytesSync(<int>[]);
    final File linkableAFile = environment.projectDir.childFile('linkable.a');
    linkableAFile.writeAsBytesSync(<int>[]);
    final File linkedSoFile = environment.projectDir.childFile('linked.so');
    linkedSoFile.writeAsBytesSync(<int>[]);

    CodeAsset makeCodeAsset(String name, Uri file, LinkMode linkMode) =>
        CodeAsset(package: 'bar', name: name, linkMode: linkMode, file: file);

    final DartHooksResult result = await runFlutterSpecificHooks(
      environmentDefines: <String, String>{
        // Release mode means the dart build has linking enabled.
        kBuildMode: BuildMode.release.cliName,
      },
      targetPlatform: TargetPlatform.linux_x64,
      projectUri: projectUri,
      fileSystem: fileSystem,
      featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
      logger: logger,
      buildRunner: FakeFlutterNativeAssetsBuildRunner(
        packagesWithNativeAssetsResult: <String>['bar'],
        buildResult: FakeFlutterNativeAssetsBuilderResult.fromAssets(
          codeAssets: <CodeAsset>[
            makeCodeAsset('direct', directSoFile.uri, DynamicLoadingBundled()),
          ],
          codeAssetsForLinking: <String, List<CodeAsset>>{
            'package:bar': <CodeAsset>[
              makeCodeAsset('linkable', linkableAFile.uri, StaticLinking()),
            ],
          },
        ),
        linkResult: FakeFlutterNativeAssetsBuilderResult.fromAssets(
          codeAssets: <CodeAsset>[
            makeCodeAsset('linked', linkedSoFile.uri, DynamicLoadingBundled()),
          ],
        ),
      ),
      buildCodeAssets: const BuildCodeAssetsOptions(appBuildDirectory: null),
      buildDataAssets: true,
      recordedUsesFile: null,
    );
    expect(
      result.codeAssets.map((FlutterCodeAsset c) => c.codeAsset.file!.toString()).toList()..sort(),
      <String>[directSoFile.uri.toString(), linkedSoFile.uri.toString()],
    );
  });

  test(
    'Native assets: unused code assets are tree-shaken during linking when not recorded as used',
    () async {
      final File packageConfig = environment.projectDir.childFile('.dart_tool/package_config.json');
      final Uri nonFlutterTesterAssetUri = environment.buildDir
          .childFile(InstallCodeAssets.nativeAssetsFilename)
          .uri;
      await packageConfig.parent.create();
      await packageConfig.create();

      final File unusedSoFile = environment.projectDir.childFile('unused.so');
      unusedSoFile.writeAsBytesSync(<int>[]);
      final File usedSoFile = environment.projectDir.childFile('used.so');
      usedSoFile.writeAsBytesSync(<int>[]);

      CodeAsset makeCodeAsset(String name, Uri file, LinkMode linkMode) =>
          CodeAsset(package: 'bar', name: name, linkMode: linkMode, file: file);

      final environmentDefines = <String, String>{kBuildMode: BuildMode.release.cliName};
      final DartHooksResult result = await runFlutterSpecificHooks(
        environmentDefines: environmentDefines,
        targetPlatform: TargetPlatform.linux_x64,
        projectUri: projectUri,
        fileSystem: fileSystem,
        featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
        logger: logger,
        buildRunner: FakeFlutterNativeAssetsBuildRunner(
          packagesWithNativeAssetsResult: <String>['bar'],
          buildResult: FakeFlutterNativeAssetsBuilderResult.fromAssets(
            codeAssetsForLinking: <String, List<CodeAsset>>{
              'package:bar': <CodeAsset>[
                makeCodeAsset('unused', unusedSoFile.uri, DynamicLoadingBundled()),
                makeCodeAsset('used', usedSoFile.uri, DynamicLoadingBundled()),
              ],
            },
          ),
          // Link hook receives both assets, but tree-shakes 'unused' and only outputs 'used'.
          linkResult: FakeFlutterNativeAssetsBuilderResult.fromAssets(
            codeAssets: <CodeAsset>[makeCodeAsset('used', usedSoFile.uri, DynamicLoadingBundled())],
          ),
        ),
        buildCodeAssets: const BuildCodeAssetsOptions(appBuildDirectory: null),
        buildDataAssets: true,
        recordedUsesFile: null,
      );

      expect(
        result.codeAssets.map((FlutterCodeAsset c) => c.codeAsset.file!.toString()).toList(),
        <String>[usedSoFile.uri.toString()],
      );

      final List<File> installedFiles = await installCodeAssets(
        dartHookResult: result,
        environmentDefines: environmentDefines,
        targetPlatform: TargetPlatform.linux_x64,
        projectUri: projectUri,
        fileSystem: fileSystem,
        logger: logger,
        processManager: processManager,
        nativeAssetsFileUri: nonFlutterTesterAssetUri,
        targetUri: projectUri.resolve(
          '${getBuildDirectory(Config.test(), fileSystem)}/native_assets/linux/',
        ),
      );

      // Verify installed files only contain native_assets.json and used.so, but not unused.so.
      expect(
        installedFiles.map(
          (File f) => f.path.split(RegExp(r'[/\\]')).lastWhere((String s) => s.isNotEmpty),
        ),
        unorderedEquals(<String>[InstallCodeAssets.nativeAssetsFilename, 'used.so']),
      );
      final File nativeAssetsJsonFile = fileSystem.file(nonFlutterTesterAssetUri);
      expect(nativeAssetsJsonFile, exists);
      final String jsonContent = nativeAssetsJsonFile.readAsStringSync();
      expect(jsonContent, contains('package:bar/used'));
      expect(jsonContent, isNot(contains('package:bar/unused')));
    },
  );

  test('Native assets: duplicate assets throws tool exit listing duplicate IDs', () async {
    final File packageConfig = environment.projectDir.childFile('.dart_tool/package_config.json');
    await packageConfig.parent.create();
    await packageConfig.create();

    final File directSoFile = environment.projectDir.childFile('direct.so');
    directSoFile.writeAsBytesSync(<int>[]);

    CodeAsset makeCodeAsset(String name, Uri file, LinkMode linkMode) =>
        CodeAsset(package: 'bar', name: name, linkMode: linkMode, file: file);

    expect(
      () => runFlutterSpecificHooks(
        environmentDefines: <String, String>{kBuildMode: BuildMode.release.cliName},
        targetPlatform: TargetPlatform.linux_x64,
        projectUri: projectUri,
        fileSystem: fileSystem,
        featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
        logger: logger,
        buildRunner: FakeFlutterNativeAssetsBuildRunner(
          packagesWithNativeAssetsResult: <String>['bar'],
          buildResult: FakeFlutterNativeAssetsBuilderResult.fromAssets(
            codeAssets: <CodeAsset>[
              makeCodeAsset('direct', directSoFile.uri, DynamicLoadingBundled()),
              makeCodeAsset('direct', directSoFile.uri, DynamicLoadingBundled()),
            ],
          ),
        ),
        buildCodeAssets: const BuildCodeAssetsOptions(appBuildDirectory: null),
        buildDataAssets: true,
        recordedUsesFile: null,
      ),
      throwsToolExit(message: 'Found duplicates in the code assets: [package:bar/direct]'),
    );
  });

  test('unit tests does not require compiler toolchain', () async {
    // This calls setCCompilerConfig() on a test target, which must not throw despite the
    // toolchain not being available.
    const Platform platform = LocalPlatform();
    if (!platform.isLinux && !platform.isMacOS) {
      return;
    }

    final testProcessManager = FakeProcessManager.list(<FakeCommand>[
      if (platform.isMacOS) ...<FakeCommand>[
        for (final binary in <String>['clang', 'ar', 'ld'])
          FakeCommand(
            command: <Pattern>['xcrun', '--find', binary],
            exitCode: 1,
            stderr: 'not found',
          ),
        for (final binary in <String>['clang', 'ar', 'ld'])
          FakeCommand(
            command: <Pattern>['xcrun', '--find', binary],
            exitCode: 1,
            stderr: 'not found',
          ),
      ],
      if (platform.isLinux) ...<FakeCommand>[
        const FakeCommand(command: <Pattern>['which', 'clang++'], exitCode: 1, stderr: 'not found'),
        const FakeCommand(command: <Pattern>['which', 'clang++'], exitCode: 1, stderr: 'not found'),
      ],
    ]);

    final target = _SetCCompilerConfigTarget(
      packagesWithNativeAssetsResult: <String>['bar'],
      buildResult: FakeFlutterNativeAssetsBuilderResult.fromAssets(),
      logger: logger,
      processManager: testProcessManager,
    );

    await runFlutterSpecificHooks(
      environmentDefines: <String, String>{},
      targetPlatform: TargetPlatform.tester,
      projectUri: projectUri,
      fileSystem: fileSystem,
      featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
      logger: logger,
      buildRunner: target,
      buildCodeAssets: BuildCodeAssetsOptions(appBuildDirectory: fileSystem.directory(projectUri)),
      buildDataAssets: true,
      recordedUsesFile: null,
    );

    expect(target.didSetCCompilerConfig, isTrue);
  });

  test('linux build reads compilers from CMakeCache.txt', () async {
    final target = _SetCCompilerConfigTarget(
      packagesWithNativeAssetsResult: <String>['bar'],
      buildResult: FakeFlutterNativeAssetsBuilderResult.fromAssets(),
      logger: logger,
      processManager: processManager,
    );

    await fileSystem.directory('/usr/bin/').create(recursive: true);
    await fileSystem.file('/usr/bin/ld.ldd').create();
    await fileSystem.file('/usr/bin/llvm-ar').create();
    await fileSystem.file('/usr/bin/clang').create();
    await fileSystem.file('/usr/bin/clang++').create();

    final Directory project = fileSystem.directory(projectUri);
    await project.childDirectory('build/linux/arm64/release').create(recursive: true);
    await project.childFile('build/linux/arm64/release/CMakeCache.txt').writeAsString('''
CMAKE_CXX_COMPILER:FILEPATH=/usr/bin/clang++
CMAKE_AR:FILEPATH=/usr/bin/llvm-ar
CMAKE_LINKER:FILEPATH=/usr/bin/ld.ldd
''');

    await runFlutterSpecificHooks(
      environmentDefines: {kBuildMode: 'release'},
      targetPlatform: TargetPlatform.linux_arm64,
      projectUri: projectUri,
      fileSystem: fileSystem,
      featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
      logger: logger,
      buildRunner: target,
      buildCodeAssets: BuildCodeAssetsOptions(appBuildDirectory: project.childDirectory('build')),
      buildDataAssets: false,
      recordedUsesFile: null,
    );

    expect(target.didSetCCompilerConfig, isTrue);
  });

  test('installCodeAssets cleans up existing stale files in target directory without crashing '
      '(regression test for https://github.com/flutter/flutter/issues/190234)', () async {
    final File packageConfig = environment.projectDir.childFile('.dart_tool/package_config.json');
    final Uri nonFlutterTesterAssetUri = environment.buildDir
        .childFile(InstallCodeAssets.nativeAssetsFilename)
        .uri;
    await packageConfig.parent.create();
    await packageConfig.create();

    final environmentDefines = <String, String>{kBuildMode: BuildMode.debug.cliName};
    final DartHooksResult dartHookResult = await runFlutterSpecificHooks(
      environmentDefines: environmentDefines,
      targetPlatform: TargetPlatform.windows_x64,
      projectUri: projectUri,
      fileSystem: fileSystem,
      featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
      logger: logger,
      buildRunner: FakeFlutterNativeAssetsBuildRunner(
        packagesWithNativeAssetsResult: <String>['bar'],
      ),
      buildCodeAssets: const BuildCodeAssetsOptions(appBuildDirectory: null),
      buildDataAssets: true,
      recordedUsesFile: null,
    );
    final Directory targetDirectory = environment.buildDir.childDirectory('native_assets');
    await targetDirectory.create(recursive: true);
    final File staleFile = targetDirectory.childFile('stale.txt');
    staleFile.writeAsStringSync('stale');

    await installCodeAssets(
      dartHookResult: dartHookResult,
      environmentDefines: environmentDefines,
      targetPlatform: TargetPlatform.windows_x64,
      projectUri: projectUri,
      fileSystem: fileSystem,
      logger: logger,
      processManager: processManager,
      nativeAssetsFileUri: nonFlutterTesterAssetUri,
      targetUri: targetDirectory.uri,
    );
    expect(targetDirectory, exists);
    expect(staleFile, isNot(exists));
  });

  group('installCodeAssets manifest overwrite', () {
    const exdev = 18;

    Future<List<File>> runInstall({
      required FileSystem fileSystem,
      required Directory targetDirectory,
      Uri? nativeAssetsFileUri,
    }) {
      return installCodeAssets(
        dartHookResult: DartHooksResult.empty(),
        environmentDefines: <String, String>{kBuildMode: BuildMode.debug.cliName},
        targetPlatform: .tester,
        projectUri: fileSystem.directory('/project').uri,
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        processManager: FakeProcessManager.empty(),
        nativeAssetsFileUri:
            nativeAssetsFileUri ??
            targetDirectory.parent.childFile(InstallCodeAssets.nativeAssetsFilename).uri,
        targetUri: targetDirectory.uri,
      );
    }

    test('overwrites existing native_assets.json in place without deleting it '
        'while still deleting stale code assets '
        '(regression test for https://github.com/flutter/flutter/issues/196121)', () async {
      final exceptionHandler = FileExceptionHandler();
      final errorHandlingFs = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: FakePlatform(operatingSystem: 'macos'),
      );
      final Directory targetDirectory = errorHandlingFs.directory(
        '/project/build/native_assets/macos',
      )..createSync(recursive: true);
      final File existingManifest = targetDirectory.parent.childFile(
        InstallCodeAssets.nativeAssetsFilename,
      )..writeAsStringSync('{"stale": true}');
      final File staleDylib = targetDirectory.childFile('libstale.dylib')
        ..writeAsBytesSync(<int>[1, 2, 3]);

      // Simulate macOS external volume failure if installCodeAssets attempts
      // to unlink native_assets.json before overwriting it.
      exceptionHandler.addError(
        existingManifest,
        FileSystemOp.delete,
        FileSystemException(
          'Deletion failed',
          existingManifest.path,
          const OSError('Cross-device link', exdev),
        ),
      );

      await runInstall(
        fileSystem: errorHandlingFs,
        targetDirectory: targetDirectory,
        nativeAssetsFileUri: existingManifest.uri,
      );

      expect(staleDylib, isNot(exists));
      expect(existingManifest, exists);
      expect(existingManifest.readAsStringSync(), isNot(contains('"stale"')));
    });

    test('asserts when nativeAssetsFileUri is inside targetUri', () async {
      final FileSystem fs = MemoryFileSystem.test();
      final Directory targetDirectory = fs.directory('/project/build/native_assets/macos')
        ..createSync(recursive: true);

      await expectLater(
        () => runInstall(
          fileSystem: fs,
          targetDirectory: targetDirectory,
          nativeAssetsFileUri: targetDirectory
              .childFile(InstallCodeAssets.nativeAssetsFilename)
              .uri,
        ),
        throwsAssertionError,
      );
    });

    test('throws ToolExit when deleting a stale asset fails with EXDEV', () async {
      final exceptionHandler = FileExceptionHandler();
      final errorHandlingFs = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: FakePlatform(operatingSystem: 'macos'),
      );
      final Directory targetDirectory = errorHandlingFs.directory(
        '/project/build/native_assets/macos',
      )..createSync(recursive: true);
      final File staleDylib = targetDirectory.childFile('libstale.dylib')
        ..writeAsBytesSync(<int>[1, 2, 3]);

      exceptionHandler.addError(
        staleDylib,
        FileSystemOp.delete,
        FileSystemException(
          'Deletion failed',
          staleDylib.path,
          const OSError('Cross-device link', exdev),
        ),
      );

      await expectLater(
        () => runInstall(fileSystem: errorHandlingFs, targetDirectory: targetDirectory),
        throwsToolExit(
          message: 'A file system operation failed across different volumes or mount points.',
        ),
      );
    });
  });

  group('installCodeAssets for flutter test', () {
    FlutterCodeAsset codeAsset(String name, File file) => FlutterCodeAsset(
      codeAsset: CodeAsset(
        package: 'bar',
        name: name,
        linkMode: DynamicLoadingBundled(),
        file: file.uri,
      ),
      os: OS.current,
      architecture: Architecture.current,
    );

    Future<void> runInstall({
      required FileSystem fileSystem,
      required Directory targetDirectory,
      required List<FlutterCodeAsset> codeAssets,
    }) => installCodeAssets(
      dartHookResult: DartHooksResult(
        buildStart: DateTime(2026),
        buildEnd: DateTime(2026),
        codeAssets: codeAssets,
        dataAssets: const [],
        dependencies: <Uri>[],
      ),
      environmentDefines: <String, String>{kBuildMode: BuildMode.debug.cliName},
      targetPlatform: .tester,
      projectUri: fileSystem.directory('/project').uri,
      fileSystem: fileSystem,
      logger: logger,
      processManager: processManager,
      nativeAssetsFileUri: targetDirectory.parent
          .childFile(InstallCodeAssets.nativeAssetsFilename)
          .uri,
      targetUri: targetDirectory.uri,
    );

    test(
      'replaces code assets without deleting them first '
      '(regression test for https://github.com/flutter/flutter/issues/199130)',
      () async {
        final exceptionHandler = FileExceptionHandler();
        final FileSystem fs = MemoryFileSystem.test(opHandle: exceptionHandler.opHandle);
        final File source = fs.file('/hook/libbar.dylib')
          ..createSync(recursive: true)
          ..writeAsStringSync('new');
        final Directory targetDirectory = fs.directory('/project/build/native_assets/host')
          ..createSync(recursive: true);
        final File installed = targetDirectory.childFile('libbar.dylib')..writeAsStringSync('old');
        final File stale = targetDirectory.childFile('libstale.dylib')..createSync();
        // A concurrent `flutter test` can load the installed file at any time.
        exceptionHandler.addError(
          installed,
          FileSystemOp.delete,
          FileSystemException('Deleted while in use', installed.path),
        );
        if (const LocalPlatform().isMacOS) {
          processManager.addCommands(<FakeCommand>[
            FakeCommand(
              command: <Pattern>['xcrun', 'lipo', '-create', '-output', _anyPath, _anyPath],
              onRun: (List<String> command) => source.copySync(command[4]),
            ),
            FakeCommand(
              command: <Pattern>['xcrun', 'otool', '-D', _anyPath],
              stdout: 'libbar.dylib:\n@rpath/libbar.dylib',
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'install_name_tool',
                '-id',
                installed.path,
                '-change',
                '@rpath/libbar.dylib',
                installed.path,
                _anyPath,
              ],
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'codesign',
                '--force',
                '--sign',
                '-',
                '--timestamp=none',
                _anyPath,
              ],
              onRun: (List<String> command) {
                expect(command.last, isNot(installed.path));
                expect(installed.readAsStringSync(), 'old');
              },
            ),
          ]);
        }

        await runInstall(
          fileSystem: fs,
          targetDirectory: targetDirectory,
          codeAssets: <FlutterCodeAsset>[codeAsset('bar.dart', source)],
        );

        expect(processManager, hasNoRemainingExpectations);
        expect(installed.readAsStringSync(), 'new');
        expect(stale, isNot(exists));
        expect(
          targetDirectory.parent.listSync().map((FileSystemEntity entity) => entity.basename),
          unorderedEquals(<String>['host', InstallCodeAssets.nativeAssetsFilename]),
        );
      },
      skip: const LocalPlatform().isWindows, // [intended] Windows cannot replace a loaded library.
    );

    test(
      'installs a file that several code assets share',
      () async {
        final FileSystem fs = MemoryFileSystem.test();
        final File source = fs.file('/hook/libbar.so')..createSync(recursive: true);
        final Directory targetDirectory = fs.directory('/project/build/native_assets/linux');

        await runInstall(
          fileSystem: fs,
          targetDirectory: targetDirectory,
          codeAssets: <FlutterCodeAsset>[
            codeAsset('bar.dart', source),
            codeAsset('baz.dart', source),
          ],
        );

        expect(targetDirectory.childFile('libbar.so'), exists);
      },
      skip: !const LocalPlatform().isLinux, // [intended] macOS combines the files with lipo.
    );
  });

  group('findRunPackageName', () {
    test('prefers direct root URI match over manifestAppName', () {
      final FileSystem fs = MemoryFileSystem.test();
      final Uri projectUri = Uri.parse('file:///my_app/');

      // Configure package_config with three competing entries:
      // 1. 'aaa_first_dep': alphabetically first dependency at a different root URI.
      // 2. 'direct_pkg': root URI directly matches projectUri (Tier 1).
      // 3. 'manifest_pkg': name matches manifestAppName (Tier 3), but root URI differs.
      final packageConfig = PackageConfig(<Package>[
        Package('aaa_first_dep', Uri.parse('file:///pub_cache/aaa_first_dep/')),
        Package('direct_pkg', projectUri),
        Package('manifest_pkg', Uri.parse('file:///other_dir/')),
      ]);

      // Tier 1 (direct root URI match) should select 'direct_pkg' before Tier 3
      // ('manifest_pkg') is considered.
      expect(
        findRunPackageName(
          fileSystem: fs,
          manifestAppName: 'manifest_pkg',
          packageConfig: packageConfig,
          projectUri: projectUri,
        ),
        'direct_pkg',
      );
    });

    test('matches package root via canonicalized path when URIs differ', () {
      final FileSystem fs = MemoryFileSystem.test();
      // Create the physical project directory at '/real_dir' and a symlink at
      // '/symlink_dir' pointing to '/real_dir'.
      final Directory realDir = fs.directory('/real_dir')..createSync(recursive: true);
      final Link symlink = fs.link('/symlink_dir')..createSync('/real_dir');
      final Directory symlinkDir = fs.directory(symlink.path);

      // In package_config, 'symlink_pkg' has root URI 'file:///real_dir/' while
      // projectUri is 'file:///symlink_dir/'.
      // Tier 1 (direct URI equality) does not match because the URI paths differ.
      // Tier 2 resolves the filesystem symlink via resolveSymbolicLinksSync() and
      // matches both URIs to '/real_dir', selecting 'symlink_pkg' over Tier 3
      // ('manifest_pkg') and over 'aaa_first_dep'.
      final packageConfig = PackageConfig(<Package>[
        Package('aaa_first_dep', Uri.parse('file:///pub_cache/aaa_first_dep/')),
        Package('symlink_pkg', realDir.uri),
        Package('manifest_pkg', Uri.parse('file:///manifest_dir/')),
      ]);

      expect(
        findRunPackageName(
          fileSystem: fs,
          manifestAppName: 'manifest_pkg',
          packageConfig: packageConfig,
          projectUri: symlinkDir.uri,
        ),
        'symlink_pkg',
      );
    });

    test('falls back to manifestAppName rather than first package in packageConfig '
        'when no package root matches projectUri', () {
      final FileSystem fs = MemoryFileSystem.test();
      final Uri projectUri = Uri.parse('file:///unmatched_app/');

      // None of the packages matches projectUri directly (Tier 1) or via
      // canonicalized path (Tier 2). Because pub sorts package_config.json
      // alphabetically, picking packageConfig.packages.first would erroneously
      // select '_fe_analyzer_shared'. Instead, Tier 3 falls back to
      // manifestAppName ('my_app') when it is present in packageConfig.
      final packageConfig = PackageConfig(<Package>[
        Package('_fe_analyzer_shared', Uri.parse('file:///pub_cache/_fe_analyzer_shared/')),
        Package('args', Uri.parse('file:///pub_cache/args/')),
        Package('my_app', Uri.parse('file:///workspace/my_app/')),
      ]);

      expect(
        findRunPackageName(
          fileSystem: fs,
          manifestAppName: 'my_app',
          packageConfig: packageConfig,
          projectUri: projectUri,
        ),
        'my_app',
      );
    });

    test(
      'returns null when no package root matches and manifestAppName is not in packageConfig',
      () {
        final FileSystem fs = MemoryFileSystem.test();

        // When packageConfig does not contain manifestAppName (e.g. an empty
        // package_config.json or an ancestor package_config.json from an
        // unrelated directory), Tier 3 cannot resolve the package in
        // packageConfig and returns null so the caller can skip native assets
        // hooks gracefully.
        final packageConfig = PackageConfig(<Package>[
          Package('_fe_analyzer_shared', Uri.parse('file:///pub_cache/_fe_analyzer_shared/')),
          Package('args', Uri.parse('file:///pub_cache/args/')),
        ]);

        expect(
          findRunPackageName(
            fileSystem: fs,
            manifestAppName: 'standalone_app',
            packageConfig: packageConfig,
            projectUri: Uri.parse('file:///standalone_app/'),
          ),
          isNull,
        );
        expect(
          findRunPackageName(
            fileSystem: fs,
            manifestAppName: 'standalone_app',
            packageConfig: PackageConfig.empty,
            projectUri: Uri.parse('file:///standalone_app/'),
          ),
          isNull,
        );
      },
    );

    test('returns null when no package root matches and manifestAppName is empty', () {
      final FileSystem fs = MemoryFileSystem.test();

      // 'args' does not match projectUri via Tier 1 or Tier 2, and manifestAppName
      // is empty (e.g. a malformed or missing pubspec.yaml name field), so Tier 4
      // returns null rather than selecting an arbitrary dependency.
      final packageConfig = PackageConfig(<Package>[
        Package('args', Uri.parse('file:///pub_cache/args/')),
      ]);

      expect(
        findRunPackageName(
          fileSystem: fs,
          manifestAppName: '',
          packageConfig: packageConfig,
          projectUri: Uri.parse('file:///empty_app/'),
        ),
        isNull,
      );
    });

    test('catches FileSystemException during symlink resolution and falls back cleanly', () {
      // Wrap the file system so directory.existsSync() is true but
      // directory.resolveSymbolicLinksSync() throws a FileSystemException
      // (simulating a symlink loop or broken link during Tier 2 canonicalization).
      final FileSystem fs = _ThrowingResolveLinksFileSystem(MemoryFileSystem.test());
      final packageConfig = PackageConfig(<Package>[
        Package('other_pkg', Uri.parse('file:///other_dir/')),
        Package('fallback_app', Uri.parse('file:///fallback_dir/')),
      ]);

      // Tier 1 misses ('file:///broken_dir/' != 'file:///other_dir/').
      // Tier 2 catches the FileSystemException during resolveSymbolicLinksSync(),
      // falls back to the lexical path, and does not match 'other_pkg'.
      // Tier 3 then cleanly returns 'fallback_app'.
      expect(
        findRunPackageName(
          fileSystem: fs,
          manifestAppName: 'fallback_app',
          packageConfig: packageConfig,
          projectUri: Uri.parse('file:///broken_dir/'),
        ),
        'fallback_app',
      );
    });
  });

  group('testCompilerBuildNativeAssets', () {
    late FileSystem hostFileSystem;

    setUp(() {
      // FlutterNativeAssetsBuildRunnerImpl resolves Cache.flutterRoot and Uri.file(...)
      // using the host platform's path conventions, so the test FileSystem style must
      // match the host OS (Windows vs POSIX).
      hostFileSystem = MemoryFileSystem.test(
        style: const LocalPlatform().isWindows ? FileSystemStyle.windows : FileSystemStyle.posix,
      );
    });

    test('falls back to manifest appName when package root does not match projectUri '
        '(regression test for https://github.com/flutter/flutter/issues/192933)', () async {
      final Directory rootDir = hostFileSystem.currentDirectory;

      // Set up the current project directory at '<root>/my_app' with pubspec name 'my_app'.
      final Directory projectDir = rootDir.childDirectory('my_app')..createSync(recursive: true);
      hostFileSystem.currentDirectory = projectDir;
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
environment:
  sdk: '>=3.2.0 <4.0.0'
''');

      // Configure 'my_app' in '<root>/different_dir' WITHOUT a build hook and WITHOUT
      // a dependency on 'other_pkg'.
      final Directory differentDir = rootDir.childDirectory('different_dir')
        ..createSync(recursive: true);
      differentDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
environment:
  sdk: '>=3.2.0 <4.0.0'
''');

      // Configure 'other_pkg' (listed first in package_config.json) in '<root>/other_dir'
      // WITH a 'hook/build.dart' script.
      // Because testCompilerBuildNativeAssets is invoked below without a fake
      // buildRunner, FlutterNativeAssetsBuildRunnerImpl constructs the real
      // PackageLayout and queries packagesWithBuildHooks() for runPackageName's
      // dependency subgraph. If runPackageName erroneously resolved to 'other_pkg',
      // FlutterNativeAssetsBuildRunnerImpl would discover '<root>/other_dir/hook/build.dart'
      // and attempt to spawn a Dart hook process via FakeProcessManager.empty(),
      // causing the test to fail. Resolving runPackageName to 'my_app' (Tier 3)
      // excludes 'other_pkg' from the package subgraph so no hook process is
      // spawned and native_assets.json is written cleanly.
      final Directory otherDir = rootDir.childDirectory('other_dir');
      otherDir.childDirectory('hook').createSync(recursive: true);
      otherDir.childFile('pubspec.yaml').writeAsStringSync('''
name: other_pkg
environment:
  sdk: '>=3.2.0 <4.0.0'
''');
      otherDir.childDirectory('hook').childFile('build.dart').writeAsStringSync('void main() {}');

      // Neither 'other_pkg' ('<root>/other_dir') nor 'my_app' ('<root>/different_dir')
      // matches projectDir.uri ('<root>/my_app') in Tier 1 or Tier 2, forcing
      // findRunPackageName to fall back to Tier 3 (manifestAppName: 'my_app').
      final File packageConfigFile = writePackageConfigFiles(
        directory: projectDir,
        mainLibName: 'other_pkg',
        mainLibRootUri: '../other_dir',
        packages: <String, String>{'my_app': '../different_dir'},
      );
      final PackageConfig packageConfig = await loadPackageConfigWithLogging(
        packageConfigFile,
        logger: logger,
      );

      final buildInfo = BuildInfo(
        BuildMode.debug,
        '',
        treeShakeIcons: false,
        packageConfigPath: packageConfigFile.path,
        packageConfig: packageConfig,
      );

      final (
        :Uri? nativeAssetsManifest,
        flutterHookResult: _,
      ) = await testCompilerBuildNativeAssets(
        buildInfo,
        context: _TestCompilerNativeAssetsContext(
          featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
          fs: hostFileSystem,
          logger: logger,
          platform: const LocalPlatform(),
          processManager: processManager,
        ),
      );
      expect(nativeAssetsManifest, isNotNull);
      expect(hostFileSystem.file(nativeAssetsManifest).existsSync(), isTrue);
      expect(
        hostFileSystem.file(nativeAssetsManifest).path,
        endsWith(
          hostFileSystem.path.join('build', 'native_assets', 'flutter_test_native_assets.json'),
        ),
      );
    });

    test('logs warning and returns null gracefully when no package can be resolved', () async {
      // Create a project directory whose package_config.json does not contain
      // the project package (e.g. an empty package_config.json or an ancestor
      // package_config.json from an unrelated directory). All tiers in
      // findRunPackageName fail and return null, causing
      // testCompilerBuildNativeAssets to log a diagnostic warning and return
      // null fields early without throwing StateError.
      final Directory projectDir = hostFileSystem.currentDirectory.childDirectory('empty_app')
        ..createSync(recursive: true);
      hostFileSystem.currentDirectory = projectDir;
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: empty_app
environment:
  sdk: '>=3.2.0 <4.0.0'
''');

      final File packageConfigFile =
          projectDir.childDirectory('.dart_tool').childFile('package_config.json')
            ..createSync(recursive: true)
            ..writeAsStringSync('{"configVersion": 2, "packages": []}');
      final PackageConfig packageConfig = await loadPackageConfigWithLogging(
        packageConfigFile,
        logger: logger,
      );

      final buildInfo = BuildInfo(
        BuildMode.debug,
        '',
        treeShakeIcons: false,
        packageConfigPath: packageConfigFile.path,
        packageConfig: packageConfig,
      );

      final (
        :Uri? nativeAssetsManifest,
        flutterHookResult: _,
      ) = await testCompilerBuildNativeAssets(
        buildInfo,
        context: _TestCompilerNativeAssetsContext(
          featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
          fs: hostFileSystem,
          logger: logger,
          platform: const LocalPlatform(),
          processManager: processManager,
        ),
      );
      expect(nativeAssetsManifest, isNull);
      expect(
        logger.warningText,
        contains('Could not determine run package name for native assets testing'),
      );
    });
  });

  for (final isDartDataAssetsEnabled in <bool>[false, true]) {
    test('runFlutterSpecificBuildHooks '
        '${isDartDataAssetsEnabled ? 'runs' : 'skips'} buildRunner.build for web '
        'when data assets are ${isDartDataAssetsEnabled ? 'enabled' : 'disabled'}', () async {
      final buildRunner = FakeFlutterNativeAssetsBuildRunner(
        packagesWithNativeAssetsResult: <String>['bar'],
      );
      final (
        :Map<String, Map<String, Object?>> results,
        :DartHooksResult buildResult,
      ) = await runFlutterSpecificBuildHooks(
        androidSdkLocator: null,
        environmentDefines: <String, String>{kBuildMode: BuildMode.debug.cliName},
        buildRunner: buildRunner,
        targetPlatform: TargetPlatform.web_javascript,
        projectUri: projectUri,
        fileSystem: fileSystem,
        featureFlags: TestFeatureFlags(
          isNativeAssetsEnabled: true,
          isDartDataAssetsEnabled: isDartDataAssetsEnabled,
        ),
        logger: logger,
        buildCodeAssets: const BuildCodeAssetsOptions(appBuildDirectory: null),
        buildDataAssets: true,
        visualStudio: null,
      );

      expect(buildRunner.buildInvocations, isDartDataAssetsEnabled ? 1 : 0);
      if (isDartDataAssetsEnabled) {
        expect(results, contains('web'));
        expect(logger.traceText, isNot(contains('Skipping build hooks')));
      } else {
        expect(results, isEmpty);
        expect(buildResult.codeAssets, isEmpty);
        expect(buildResult.dataAssets, isEmpty);
        expect(buildResult.dependencies, isEmpty);
        expect(
          logger.traceText,
          contains('No supported asset types for web-javascript. Skipping build hooks.'),
        );
      }
    });
  }
}

class _SetCCompilerConfigTarget extends FakeFlutterNativeAssetsBuildRunner {
  _SetCCompilerConfigTarget({
    required this.logger,
    required this.processManager,
    super.buildResult,
    super.packagesWithNativeAssetsResult,
  });

  final Logger logger;
  final FakeProcessManager processManager;

  bool didSetCCompilerConfig = false;

  @override
  Future<void> setCCompilerConfig(CodeAssetTarget target) async {
    await target.setCCompilerConfig(
      processUtils: ProcessUtils(processManager: processManager, logger: logger),
    );
    didSetCCompilerConfig = true;
  }
}

class _ThrowingResolveLinksFileSystem extends ForwardingFileSystem {
  _ThrowingResolveLinksFileSystem(super.delegate);

  @override
  Directory directory(Object? path) => _ThrowingResolveLinksDirectory();
}

class _ThrowingResolveLinksDirectory extends Fake implements Directory {
  @override
  bool existsSync() => true;

  @override
  String resolveSymbolicLinksSync() {
    throw const FileSystemException('Cyclic link');
  }
}

class _TestCompilerNativeAssetsContext implements TestCompilerNativeAssetsContext {
  _TestCompilerNativeAssetsContext({
    required this.featureFlags,
    required this.fs,
    required this.logger,
    required this.platform,
    required this.processManager,
  });

  @override
  late final Cache cache = Cache.test(fileSystem: fs, processManager: processManager);

  @override
  final Config config = Config.test();

  @override
  final FeatureFlags featureFlags;

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final Platform platform;

  @override
  final ProcessManager processManager;

  @override
  late final FlutterProjectFactory projectFactory = FlutterProjectFactory(
    config: config,
    fileSystem: fs,
    logger: logger,
  );

  @override
  late final VisualStudio visualStudio = VisualStudio(
    toolContext: FakeToolContext(
      fs: fs,
      logger: logger,
      platform: platform,
      processManager: processManager,
    ),
  );
}
