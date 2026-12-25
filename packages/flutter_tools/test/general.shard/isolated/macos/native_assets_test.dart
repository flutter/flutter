// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:code_assets/code_assets.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/targets/native_assets.dart';
import 'package:flutter_tools/src/isolated/native_assets/dart_hook_result.dart';
import 'package:flutter_tools/src/isolated/native_assets/macos/native_assets.dart'
    show copyNativeCodeAssetsMacOS, copyNativeCodeAssetsMacOSFlutterTester;
import 'package:flutter_tools/src/isolated/native_assets/macos/native_assets_host.dart'
    show cCompilerConfigMacOS;
import 'package:flutter_tools/src/isolated/native_assets/native_assets.dart';
import 'package:hooks/hooks.dart';

import '../../../src/common.dart';
import '../../../src/fake_process_manager.dart';
import '../../../src/fakes.dart';
import '../fake_native_assets_build_runner.dart';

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
    );
    environment.buildDir.createSync(recursive: true);
    projectUri = environment.projectDir.uri;
  });

  for (final flutterTester in <bool>[false, true]) {
    final isArm64 = Architecture.current == Architecture.arm64;

    var testName = '';
    if (flutterTester) {
      testName += ' flutter tester';
    }
    final String dylibPathBar;
    final String signPathBar;
    final String dylibPathBuz;
    final String signPathBuz;
    // The flutter tester dylibs are prepared here, and then moved into place.
    const stagedPathBar = '/build/native_assets/macos_staging_rand0/libbar.dylib';
    const stagedPathBuz = '/build/native_assets/macos_staging_rand0/libbuz.dylib';

    if (flutterTester) {
      // Just the dylib.
      dylibPathBar = '/build/native_assets/macos/libbar.dylib';
      signPathBar = '/build/native_assets/macos/libbar.dylib';
      dylibPathBuz = '/build/native_assets/macos/libbuz.dylib';
      signPathBuz = '/build/native_assets/macos/libbuz.dylib';
    } else {
      // Packaged in framework.
      dylibPathBar = '/build/native_assets/macos/bar.framework/Versions/A/bar';
      signPathBar = '/build/native_assets/macos/bar.framework';
      dylibPathBuz = '/build/native_assets/macos/buz.framework/Versions/A/buz';
      signPathBuz = '/build/native_assets/macos/buz.framework';
    }
    for (final buildMode in <BuildMode>[BuildMode.debug, if (!flutterTester) BuildMode.release]) {
      test('build with assets $buildMode$testName', () async {
        if (const LocalPlatform().isWindows) {
          return; // Backslashes in commands, but we will never run these commands on Windows.
        }
        if (flutterTester && !const LocalPlatform().isMacOS) {
          // The [runFlutterSpecificDartBuild] will - when given
          // `TargetPlatform.tester` - enable `flutter test` mode. That means if
          // this test is run on linux, it's going to do a linux build.
          // Though this test is mac-specific, so we skip that.
          //
          // Running the test in `!flutterTester` mode still works on linux as
          // we explicitly tell it to do a mac build (instead of letting it
          // choose the local build).
          return;
        }
        processManager = FakeProcessManager.list(<FakeCommand>[
          if (flutterTester) ...<FakeCommand>[
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'lipo',
                '-create',
                '-output',
                stagedPathBar,
                '${isArm64 ? 'arm64' : 'x64'}/libbar.dylib',
              ],
              onRun: (_) => fileSystem.file(stagedPathBar).createSync(),
            ),
            if (buildMode == BuildMode.release) ...<FakeCommand>[
              FakeCommand(
                command: <Pattern>['xcrun', 'dsymutil', dylibPathBar, '-o', '$signPathBar.dSYM'],
                onRun: (_) {
                  fileSystem.directory('$signPathBar.dSYM').createSync(recursive: true);
                },
              ),
              FakeCommand(command: <Pattern>['xcrun', 'strip', '-x', '-S', dylibPathBar]),
            ],
            FakeCommand(
              command: const <Pattern>['xcrun', 'otool', '-D', stagedPathBar],
              stdout: <String>[
                '$stagedPathBar (architecture x86_64):',
                '@rpath/libbar.dylib',
                '$stagedPathBar (architecture arm64):',
                '@rpath/libbar.dylib',
              ].join('\n'),
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'lipo',
                '-create',
                '-output',
                stagedPathBuz,
                '${isArm64 ? 'arm64' : 'x64'}/libbuz.dylib',
              ],
              onRun: (_) => fileSystem.file(stagedPathBuz).createSync(),
            ),
            if (buildMode == BuildMode.release) ...<FakeCommand>[
              FakeCommand(
                command: <Pattern>['xcrun', 'dsymutil', dylibPathBuz, '-o', '$signPathBuz.dSYM'],
                onRun: (_) {
                  fileSystem.directory('$signPathBuz.dSYM').createSync(recursive: true);
                },
              ),
              FakeCommand(command: <Pattern>['xcrun', 'strip', '-x', '-S', dylibPathBuz]),
            ],
            FakeCommand(
              command: const <Pattern>['xcrun', 'otool', '-D', stagedPathBuz],
              stdout: <String>[
                '$stagedPathBuz (architecture ${isArm64 ? 'arm64' : 'x86_64'}):',
                '@rpath/libbuz.dylib',
              ].join('\n'),
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'install_name_tool',
                '-id',
                dylibPathBar,
                '-change',
                '@rpath/libbar.dylib',
                dylibPathBar,
                '-change',
                '@rpath/libbuz.dylib',
                dylibPathBuz,
                stagedPathBar,
              ],
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'codesign',
                '--force',
                '--sign',
                '-',
                if (buildMode == BuildMode.debug) '--timestamp=none',
                stagedPathBar,
              ],
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'install_name_tool',
                '-id',
                dylibPathBuz,
                '-change',
                '@rpath/libbar.dylib',
                dylibPathBar,
                '-change',
                '@rpath/libbuz.dylib',
                dylibPathBuz,
                stagedPathBuz,
              ],
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'codesign',
                '--force',
                '--sign',
                '-',
                if (buildMode == BuildMode.debug) '--timestamp=none',
                stagedPathBuz,
              ],
            ),
          ] else ...<FakeCommand>[
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'lipo',
                '-create',
                '-output',
                dylibPathBar,
                'arm64/libbar.dylib',
                'x64/libbar.dylib',
              ],
            ),
            if (buildMode == BuildMode.release) ...<FakeCommand>[
              FakeCommand(
                command: <Pattern>['xcrun', 'dsymutil', dylibPathBar, '-o', '$signPathBar.dSYM'],
                onRun: (_) {
                  fileSystem.directory('$signPathBar.dSYM').createSync(recursive: true);
                },
              ),
              FakeCommand(command: <Pattern>['xcrun', 'strip', '-x', '-S', dylibPathBar]),
            ],
            FakeCommand(
              command: <Pattern>['xcrun', 'otool', '-D', dylibPathBar],
              stdout: <String>[
                '$dylibPathBar (architecture x86_64):',
                '@rpath/libbar.dylib',
                '$dylibPathBar (architecture arm64):',
                '@rpath/libbar.dylib',
              ].join('\n'),
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'lipo',
                '-create',
                '-output',
                dylibPathBuz,
                'arm64/libbuz.dylib',
                'x64/libbuz.dylib',
              ],
            ),
            if (buildMode == BuildMode.release) ...<FakeCommand>[
              FakeCommand(
                command: <Pattern>['xcrun', 'dsymutil', dylibPathBuz, '-o', '$signPathBuz.dSYM'],
                onRun: (_) {
                  fileSystem.directory('$signPathBuz.dSYM').createSync(recursive: true);
                },
              ),
              FakeCommand(command: <Pattern>['xcrun', 'strip', '-x', '-S', dylibPathBuz]),
            ],
            FakeCommand(
              command: <Pattern>['xcrun', 'otool', '-D', dylibPathBuz],
              stdout: <String>[
                '$dylibPathBuz (architecture x86_64):',
                '@rpath/libbuz.dylib',
                '$dylibPathBuz (architecture arm64):',
                '@rpath/libbuz.dylib',
              ].join('\n'),
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'install_name_tool',
                '-id',
                '@rpath/bar.framework/bar',
                '-change',
                '@rpath/libbar.dylib',
                '@rpath/bar.framework/bar',
                '-change',
                '@rpath/libbuz.dylib',
                '@rpath/buz.framework/buz',
                dylibPathBar,
              ],
            ),
            FakeCommand(
              command: <Pattern>[
                'xcrun',
                'install_name_tool',
                '-id',
                '@rpath/buz.framework/buz',
                '-change',
                '@rpath/libbar.dylib',
                '@rpath/bar.framework/bar',
                '-change',
                '@rpath/libbuz.dylib',
                '@rpath/buz.framework/buz',
                dylibPathBuz,
              ],
            ),
          ],
        ]);
        final File packageConfig = environment.projectDir.childFile(
          '.dart_tool/package_config.json',
        );
        final Uri nonFlutterTesterAssetUri = environment.buildDir
            .childFile(InstallCodeAssets.nativeAssetsFilename)
            .uri;
        await packageConfig.parent.create();
        await packageConfig.create();

        List<CodeAsset> codeAssets(OS targetOS, CodeConfig codeConfig) => <CodeAsset>[
          CodeAsset(
            package: 'bar',
            name: 'bar.dart',
            linkMode: DynamicLoadingBundled(),
            file: Uri.file('${codeConfig.targetArchitecture}/libbar.dylib'),
          ),
          CodeAsset(
            package: 'buz',
            name: 'buz.dart',
            linkMode: DynamicLoadingBundled(),
            file: Uri.file('${codeConfig.targetArchitecture}/libbuz.dylib'),
          ),
        ];
        final buildRunner = FakeFlutterNativeAssetsBuildRunner(
          packagesWithNativeAssetsResult: <String>['bar'],
          onBuild: (BuildInput input) {
            expect(
              input.config.code.macOS.deploymentVersion,
              flutterTester ? AppleVersion(13) : AppleVersion(14, minor: 4, patch: 1),
            );
            return FakeFlutterNativeAssetsBuilderResult.fromAssets(
              codeAssets: buildMode == BuildMode.debug
                  ? codeAssets(input.config.code.targetOS, input.config.code)
                  : <CodeAsset>[],
            );
          },
          onLink: (LinkInput input) {
            expect(input.config.code.macOS.deploymentVersion, AppleVersion(14, minor: 4, patch: 1));
            return buildMode == BuildMode.debug
                ? null
                : FakeFlutterNativeAssetsBuilderResult.fromAssets(
                    codeAssets: codeAssets(input.config.code.targetOS, input.config.code),
                  );
          },
        );
        final environmentDefines = <String, String>{
          kBuildMode: buildMode.cliName,
          kDarwinArchs: 'arm64 x86_64',
          if (!flutterTester) kMacOSDeploymentTarget: '14.4.1',
        };
        final TargetPlatform targetPlatform = flutterTester
            ? TargetPlatform.tester
            : TargetPlatform.darwin;
        final DartHooksResult dartHookResult = await runFlutterSpecificHooks(
          environmentDefines: environmentDefines,
          targetPlatform: targetPlatform,
          projectUri: projectUri,
          fileSystem: fileSystem,
          featureFlags: TestFeatureFlags(
            isNativeAssetsEnabled: true,
            isDartDataAssetsEnabled: true,
          ),
          logger: logger,
          buildRunner: buildRunner,
          buildCodeAssets: BuildCodeAssetsOptions(
            appBuildDirectory: fileSystem.directory(projectUri),
          ),
          buildDataAssets: true,
          recordedUsesFile: null,
        );
        final Uri nativeAssetsFileUri = flutterTester
            ? projectUri.resolve('build/native_assets/flutter_test_native_assets.json')
            : nonFlutterTesterAssetUri;

        await installCodeAssets(
          dartHookResult: dartHookResult,
          environmentDefines: environmentDefines,
          targetPlatform: targetPlatform,
          projectUri: projectUri,
          fileSystem: fileSystem,
          logger: logger,
          processManager: processManager,
          nativeAssetsFileUri: nativeAssetsFileUri,
          targetUri: projectUri.resolve(
            '${getBuildDirectory(Config.test(), fileSystem)}/native_assets/macos/',
          ),
        );
        final expectedArchsBeingBuilt = flutterTester
            ? (isArm64 ? 'macos_arm64' : 'macos_x64')
            : 'macos_arm64, macos_x64';
        expect(
          logger.traceText,
          stringContainsInOrder(<String>[
            'Running build hooks for $expectedArchsBeingBuilt.',
            'Running build hooks for $expectedArchsBeingBuilt done.',
            if (buildMode == BuildMode.release) ...<String>[
              'Running link hooks for $expectedArchsBeingBuilt.',
              'Running link hooks for $expectedArchsBeingBuilt done.',
            ],
          ]),
        );
        final String nativeAssetsFileContent = await fileSystem
            .file(nativeAssetsFileUri)
            .readAsString();
        expect(
          nativeAssetsFileContent,
          stringContainsInOrder(<String>[
            'package:bar/bar.dart',
            if (flutterTester)
              // Tests run on host system, so the have the full path on the system.
              projectUri.resolve('build/native_assets/macos/libbar.dylib').toFilePath()
            else
              // Apps are a bundle, and the dylibs are opened by the install
              // name of the framework they are bundled in.
              '@rpath/bar.framework/bar',
          ]),
        );
        expect(
          nativeAssetsFileContent,
          stringContainsInOrder(<String>[
            'package:buz/buz.dart',
            if (flutterTester)
              // Tests run on host system, so the have the full path on the system.
              projectUri.resolve('build/native_assets/macos/libbuz.dylib').toFilePath()
            else
              // Apps are a bundle, and the dylibs are opened by the install
              // name of the framework they are bundled in.
              '@rpath/buz.framework/buz',
          ]),
        );
        // Multi arch.
        expect(buildRunner.buildInvocations, flutterTester ? 1 : 2);
        expect(buildRunner.linkInvocations, buildMode == BuildMode.release ? 2 : 0);

        if (!flutterTester) {
          // Not running on the host system, so the code asset has been turned into a framework.
          final Directory frameworkRoot = fileSystem.directory(
            '/build/native_assets/macos/bar.framework',
          );
          // Every install name fit, so there is nothing to warn about.
          expect(logger.warningText, isEmpty);

          // MacOS frameworks use symlinks for versioned content:
          // https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPFrameworks/Concepts/FrameworkAnatomy.html
          expect(frameworkRoot.childLink('bar').targetSync(), 'Versions/Current/bar');
          expect(frameworkRoot.childLink('Resources').targetSync(), 'Versions/Current/Resources');

          expect(frameworkRoot.childLink('Versions/Current').targetSync(), 'A');
        }
      });
    }
  }

  group('install name that does not fit', () {
    const doesNotFit =
        "error: install_name_tool: changing install names or rpaths can't be redone for: "
        '/build/native_assets/macos/libbar.dylib (for architecture arm64) because larger '
        'updated load commands do not fit (the program must be relinked, and you may need '
        'to use -headerpad or -headerpad_max_install_names)';

    FlutterCodeAsset codeAsset(String name) => FlutterCodeAsset(
      codeAsset: CodeAsset(
        package: name,
        name: '$name.dart',
        linkMode: DynamicLoadingBundled(),
        file: Uri.file('arm64/lib$name.dylib'),
      ),
      os: OS.macOS,
      architecture: Architecture.arm64,
    );

    test(
      'flutter tester keeps the install name of a dylib without header room for its path',
      () async {
        if (const LocalPlatform().isWindows) {
          return; // Backslashes in commands, but we will never run these commands on Windows.
        }
        const barPath = '/build/native_assets/macos/libbar.dylib';
        const buzPath = '/build/native_assets/macos/libbuz.dylib';
        const stagedBarPath = '/staging/libbar.dylib';
        const stagedBuzPath = '/staging/libbuz.dylib';
        fileSystem.directory('/build/native_assets/macos').createSync(recursive: true);
        const changeDependencies = <String>[
          '-change',
          '@rpath/libbuz.dylib',
          buzPath,
          '-change',
          '@rpath/libbar.dylib',
          barPath,
        ];
        processManager.addCommands(<FakeCommand>[
          const FakeCommand(
            command: <String>[
              'xcrun',
              'lipo',
              '-create',
              '-output',
              stagedBuzPath,
              'arm64/libbuz.dylib',
            ],
          ),
          const FakeCommand(
            command: <String>['xcrun', 'otool', '-D', stagedBuzPath],
            stdout: '$stagedBuzPath (architecture arm64):\n@rpath/libbuz.dylib',
          ),
          const FakeCommand(
            command: <String>[
              'xcrun',
              'lipo',
              '-create',
              '-output',
              stagedBarPath,
              'arm64/libbar.dylib',
            ],
          ),
          const FakeCommand(
            command: <String>['xcrun', 'otool', '-D', stagedBarPath],
            stdout: '$stagedBarPath (architecture arm64):\n@rpath/libbar.dylib',
          ),
          // libbuz has room, and references libbar by its path.
          const FakeCommand(
            command: <String>[
              'xcrun',
              'install_name_tool',
              '-id',
              buzPath,
              ...changeDependencies,
              stagedBuzPath,
            ],
          ),
          const FakeCommand(
            command: <String>[
              'xcrun',
              'codesign',
              '--force',
              '--sign',
              '-',
              '--timestamp=none',
              stagedBuzPath,
            ],
          ),
          // libbar has no room for its path, so it keeps its install name and
          // only its dependencies are changed.
          const FakeCommand(
            command: <String>[
              'xcrun',
              'install_name_tool',
              '-id',
              barPath,
              ...changeDependencies,
              stagedBarPath,
            ],
            exitCode: 1,
            stderr: doesNotFit,
          ),
          const FakeCommand(
            command: <String>['xcrun', 'install_name_tool', ...changeDependencies, stagedBarPath],
          ),
          const FakeCommand(
            command: <String>[
              'xcrun',
              'codesign',
              '--force',
              '--sign',
              '-',
              '--timestamp=none',
              stagedBarPath,
            ],
          ),
        ]);

        final List<File> installedFiles = await copyNativeCodeAssetsMacOSFlutterTester(
          Uri.directory('/staging/'),
          Uri.directory('/build/native_assets/macos/'),
          <Uri, List<FlutterCodeAsset>>{
            Uri.file('libbuz.dylib'): <FlutterCodeAsset>[codeAsset('buz')],
            Uri.file('libbar.dylib'): <FlutterCodeAsset>[codeAsset('bar')],
          },
          null,
          BuildMode.debug,
          fileSystem,
          logger: logger,
          processUtils: ProcessUtils(processManager: processManager, logger: logger),
        );

        expect(installedFiles.map((File file) => file.path), <String>[
          stagedBuzPath,
          stagedBarPath,
        ]);
        expect(processManager, hasNoRemainingExpectations);
        expect(
          logger.warningText,
          allOf(
            contains(
              'Code asset "package:bar/bar.dart" keeps its install name "@rpath/libbar.dylib"',
            ),
            contains('-headerpad_max_install_names'),
            isNot(contains('package:buz/buz.dart')),
          ),
        );
        expect('package:bar/bar.dart'.allMatches(logger.warningText), hasLength(1));
        // The asset loads, so `--fatal-warnings` must not fail the run.
        expect(logger.hadWarningOutput, isFalse);
      },
    );

    test('flutter tester does not keep the install name through a symlink', () async {
      if (const LocalPlatform().isWindows) {
        return; // Backslashes in commands, but we will never run these commands on Windows.
      }
      // The build directory is a symlink: a dylib replaced under a running tester would
      // load as a second copy if it kept its install name.
      fileSystem.directory('/real_build/native_assets/macos').createSync(recursive: true);
      fileSystem.link('/linked_build').createSync('/real_build');
      const barPath = '/linked_build/native_assets/macos/libbar.dylib';
      const stagedBarPath = '/staging/libbar.dylib';
      processManager.addCommands(<FakeCommand>[
        const FakeCommand(
          command: <String>[
            'xcrun',
            'lipo',
            '-create',
            '-output',
            stagedBarPath,
            'arm64/libbar.dylib',
          ],
        ),
        const FakeCommand(
          command: <String>['xcrun', 'otool', '-D', stagedBarPath],
          stdout: '$stagedBarPath (architecture arm64):\n@rpath/libbar.dylib',
        ),
        const FakeCommand(
          command: <String>[
            'xcrun',
            'install_name_tool',
            '-id',
            barPath,
            '-change',
            '@rpath/libbar.dylib',
            barPath,
            stagedBarPath,
          ],
          exitCode: 1,
          stderr: doesNotFit,
        ),
      ]);

      await expectLater(
        copyNativeCodeAssetsMacOSFlutterTester(
          Uri.directory('/staging/'),
          Uri.directory('/linked_build/native_assets/macos/'),
          <Uri, List<FlutterCodeAsset>>{
            Uri.file('libbar.dylib'): <FlutterCodeAsset>[codeAsset('bar')],
          },
          null,
          BuildMode.debug,
          fileSystem,
          logger: logger,
          processUtils: ProcessUtils(processManager: processManager, logger: logger),
        ),
        throwsToolExit(message: 'larger updated load commands do not fit'),
      );
      expect(processManager, hasNoRemainingExpectations);
      expect(logger.warningText, isEmpty);
    });

    test('app builds still fail when the install name does not fit', () async {
      if (const LocalPlatform().isWindows) {
        return; // Backslashes in commands, but we will never run these commands on Windows.
      }
      const barPath = '/build/native_assets/macos/bar.framework/Versions/A/bar';
      processManager.addCommands(<FakeCommand>[
        const FakeCommand(
          command: <String>['xcrun', 'lipo', '-create', '-output', barPath, 'arm64/libbar.dylib'],
        ),
        const FakeCommand(
          command: <String>['xcrun', 'otool', '-D', barPath],
          stdout: '$barPath (architecture arm64):\n@rpath/libbar.dylib',
        ),
        const FakeCommand(
          command: <String>[
            'xcrun',
            'install_name_tool',
            '-id',
            '@rpath/bar.framework/bar',
            '-change',
            '@rpath/libbar.dylib',
            '@rpath/bar.framework/bar',
            barPath,
          ],
          exitCode: 1,
          stderr: doesNotFit,
        ),
      ]);

      await expectLater(
        copyNativeCodeAssetsMacOS(
          Uri.directory('/build/native_assets/macos/'),
          <Uri, List<FlutterCodeAsset>>{
            Uri.file('bar.framework/bar'): <FlutterCodeAsset>[codeAsset('bar')],
          },
          null,
          BuildMode.debug,
          fileSystem,
          logger: logger,
          processUtils: ProcessUtils(processManager: processManager, logger: logger),
        ),
        throwsToolExit(message: 'larger updated load commands do not fit'),
      );
      expect(processManager, hasNoRemainingExpectations);
      expect(logger.warningText, isEmpty);
    });
  });

  // This logic is mocked in the other tests to avoid having test order
  // randomization causing issues with what processes are invoked.
  // Exercise the parsing of the process output in this separate test.
  test('NativeAssetsBuildRunnerImpl.cCompilerConfig normal installation', () async {
    if (!const LocalPlatform().isMacOS) {
      return;
    }

    final processUtils = ProcessUtils(
      processManager: FakeProcessManager.list(<FakeCommand>[
        for (final binary in <String>['clang', 'ar', 'ld'])
          FakeCommand(
            command: <Pattern>['xcrun', '--find', binary],
            stdout:
                '''
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/$binary
''', // NOTE: explicitly test needing to trim new line
          ),
      ]),
      logger: logger,
    );
    final CCompilerConfig result = (await cCompilerConfigMacOS(
      processUtils: processUtils,
      throwIfNotFound: true,
    ))!;
    expect(
      result.compiler,
      Uri.file(
        '/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang',
      ),
    );
    expect(
      result.archiver,
      Uri.file(
        '/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/ar',
      ),
    );
    expect(
      result.linker,
      Uri.file(
        '/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/ld',
      ),
    );
  });

  test('NativeAssetsBuildRunnerImpl.cCompilerConfig Nix installation', () async {
    if (!const LocalPlatform().isMacOS) {
      return;
    }

    final processUtils = ProcessUtils(
      processManager: FakeProcessManager.list(<FakeCommand>[
        for (final binary in <String>['clang', 'ar', 'ld'])
          FakeCommand(
            command: <Pattern>['xcrun', '--find', binary],
            stdout: '/nix/store/random-path-to-clang-wrapper/bin/$binary',
          ),
      ]),
      logger: logger,
    );
    final CCompilerConfig result = (await cCompilerConfigMacOS(
      processUtils: processUtils,
      throwIfNotFound: true,
    ))!;
    expect(result.compiler, Uri.file('/nix/store/random-path-to-clang-wrapper/bin/clang'));
    expect(result.archiver, Uri.file('/nix/store/random-path-to-clang-wrapper/bin/ar'));
    expect(result.linker, Uri.file('/nix/store/random-path-to-clang-wrapper/bin/ld'));
  });

  test('missing xcode when required', () async {
    if (!const LocalPlatform().isMacOS) {
      return;
    }

    final processUtils = ProcessUtils(
      processManager: FakeProcessManager.list(<FakeCommand>[
        for (final binary in <String>['clang', 'ar', 'ld'])
          FakeCommand(
            command: <Pattern>['xcrun', '--find', binary],
            exitCode: 1,
            stderr: 'not found',
          ),
      ]),
      logger: logger,
    );
    await expectLater(
      cCompilerConfigMacOS(processUtils: processUtils, throwIfNotFound: true),
      throwsA(isA<ToolExit>()),
    );
  });

  test('missing xcode when not required', () async {
    if (!const LocalPlatform().isMacOS) {
      return;
    }

    final processUtils = ProcessUtils(
      processManager: FakeProcessManager.list(<FakeCommand>[
        for (final binary in <String>['clang', 'ar', 'ld'])
          FakeCommand(
            command: <Pattern>['xcrun', '--find', binary],
            exitCode: 1,
            stderr: 'not found',
          ),
      ]),
      logger: logger,
    );
    expect(await cCompilerConfigMacOS(processUtils: processUtils, throwIfNotFound: false), isNull);
  });
}
