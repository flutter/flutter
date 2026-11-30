// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:code_assets/code_assets.dart';
import 'package:data_assets/data_assets.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/build_info.dart' hide BuildMode;
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/depfile.dart';
import 'package:flutter_tools/src/build_system/targets/extension.dart';
import 'package:flutter_tools/src/build_system/targets/native_assets.dart';
import 'package:flutter_tools/src/commands/assemble.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/isolated/native_assets/dart_hook_result.dart';
import 'package:flutter_tools/src/isolated/native_assets/native_assets.dart';
import 'package:flutter_tools/src/isolated/native_assets/native_assets_manifest.dart';
import 'package:flutter_tools/src/isolated/native_assets/targets.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart' hide Depfile;
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:hooks/hooks.dart';
import 'package:json_rpc_2/json_rpc_2.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';
import '../isolated/fake_native_assets_build_runner.dart';

final class _DefaultHooksBuildTarget extends BuildTarget {
  const _DefaultHooksBuildTarget()
    : super(
        description: 'Build target using default empty native assets config.',
        outputDir: '{OUTPUT_DIR}/default_hooks',
        targetPlatform: 'custom-data-only',
      );

  @override
  String get name => 'custom-data-only';

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async =>
      const ExtensionBuildResult(success: true);
}

final class _MultiAbiHooksBuildTarget extends BuildTarget {
  const _MultiAbiHooksBuildTarget(this._eventsPort)
    : super(
        description: 'Custom multi-ABI hooks build target.',
        outputDir: '{OUTPUT_DIR}/target_configured_dir',
        targetPlatform: 'custom-multi',
      );

  final SendPort _eventsPort;

  @override
  String get name => 'custom-multi';

  @override
  String? get pluginPlatformKey => 'custom_os';

  @override
  Set<ExtensionArtifact> get artifacts => const <ExtensionArtifact>{BuiltInArtifacts.icuData};

  @override
  Future<List<ExtensionNativeAssetsConfig>> resolveNativeAssetsConfig(
    ExtensionBuildContext context,
  ) async {
    _eventsPort.send(<String, Object?>{
      'buildMode': context.buildMode.cliName,
      'flutterRoot': context.flutterRoot.toString(),
      'mainPath': context.mainPath,
      'outputDir': context.outputDir.toString(),
      'pluginsCount': context.plugins.length,
      'projectRoot': context.projectRoot.toString(),
      'resolvedArtifacts': context.resolvedArtifacts,
    });
    return <ExtensionNativeAssetsConfig>[
      ExtensionNativeAssetsConfig(
        targetArchitecture: 'arm64',
        targetOs: 'linux',
        cCompilerConfig: ExtensionCCompilerConfig(
          ar: Uri.parse('file:///sdk/bin/aarch64-ar'),
          cc: Uri.parse('file:///sdk/bin/aarch64-clang'),
          ld: Uri.parse('file:///sdk/bin/aarch64-ld'),
        ),
        linkModePreference: ExtensionLinkModePreference.preferDynamic,
      ),
      ExtensionNativeAssetsConfig(
        targetArchitecture: 'x64',
        targetOs: 'linux',
        linkModePreference: ExtensionLinkModePreference.static,
      ),
    ];
  }

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async =>
      const ExtensionBuildResult(success: true);
}

final class _WindowsCompilerHooksBuildTarget extends BuildTarget {
  const _WindowsCompilerHooksBuildTarget()
    : super(
        description: 'Custom Windows hooks build target.',
        outputDir: '{OUTPUT_DIR}/custom_win',
        targetPlatform: 'custom-win-x64',
      );

  @override
  String get name => 'custom-win';

  @override
  Future<List<ExtensionNativeAssetsConfig>> resolveNativeAssetsConfig(
    ExtensionBuildContext context,
  ) async => <ExtensionNativeAssetsConfig>[
    ExtensionNativeAssetsConfig(
      targetArchitecture: 'x64',
      targetOs: 'windows',
      cCompilerConfig: ExtensionCCompilerConfig(
        ar: Uri.parse('file:///C:/VS/lib.exe'),
        cc: Uri.parse('file:///C:/VS/cl.exe'),
        ld: Uri.parse('file:///C:/VS/link.exe'),
        windows: ExtensionWindowsCCompilerConfig(
          developerCommandPrompt: ExtensionDeveloperCommandPrompt(
            script: Uri.parse('file:///C:/VS/vcvarsall.bat'),
            arguments: const <String>['amd64'],
          ),
        ),
      ),
      linkModePreference: ExtensionLinkModePreference.preferStatic,
    ),
  ];

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async =>
      const ExtensionBuildResult(success: true);
}

final class _NoHooksAssembleTarget extends AssembleTarget {
  const _NoHooksAssembleTarget()
    : super(description: 'Custom assemble target without hooks.', targetPlatform: 'custom-multi');

  @override
  String get name => 'custom-leaf-assemble';

  @override
  Future<ExtensionBuildResult> build(ExtensionAssembleContext context) async =>
      const ExtensionBuildResult(success: true);
}

final class _HooksDependentAssembleTarget extends AssembleTarget {
  const _HooksDependentAssembleTarget()
    : super(
        description: 'Custom assemble target depending on install_code_assets.',
        targetPlatform: 'custom-multi',
      );

  @override
  String get name => 'custom-hooks-assemble';

  @override
  List<String> get dependencies => const <String>[BuiltInTargets.installCodeAssets];

  @override
  Future<ExtensionBuildResult> build(ExtensionAssembleContext context) async =>
      const ExtensionBuildResult(success: true);
}

final class _HooksTestBuildService extends BuildService {
  _HooksTestBuildService(this._eventsPort);

  final SendPort _eventsPort;

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[
    const _DefaultHooksBuildTarget(),
    _MultiAbiHooksBuildTarget(_eventsPort),
    const _WindowsCompilerHooksBuildTarget(),
  ];

  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[
    _NoHooksAssembleTarget(),
    _HooksDependentAssembleTarget(),
  ];

  @override
  Future<void> shutdown() async {
    _eventsPort.send(_shutdownEvent);
  }
}

const String _shutdownEvent = 'shutdown';

ExtensionEntryPoint _createHooksEntryPoint(SendPort eventsPort) {
  return (SendPort sendPort) {
    ToolExtensionEntryPoint.run(
      sendPort,
      <ToolExtensionService>[_HooksTestBuildService(eventsPort)],
      extensionName: 'custom_hooks_extension',
      supportedPlatforms: const <String>{'linux'},
    );
  };
}

final class _TrackingExtensionManager extends ExtensionManager {
  _TrackingExtensionManager({
    required super.entryPoints,
    required super.featureFlags,
    required super.hostPlatform,
    required super.logger,
  });

  int ensureInitializedCalls = 0;

  @override
  Future<void> ensureInitialized() {
    ensureInitializedCalls += 1;
    return super.ensureInitialized();
  }
}

void main() {
  group('ExtensionNativeAssetsConfig RPC and define parsing', () {
    late BufferLogger logger;

    setUp(() {
      logger = BufferLogger.test();
    });

    test('BuildService.resolveNativeAssetsConfig returns empty, single, and multi-ABI configs and rejects unknown targets', () async {
      final eventsPort = ReceivePort();
      addTearDown(eventsPort.close);
      final events = StreamIterator<Object?>(eventsPort);
      addTearDown(events.cancel);

      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final extensionManager = ExtensionManager(
        entryPoints: <ExtensionEntryPoint>[_createHooksEntryPoint(eventsPort.sendPort)],
        featureFlags: featureFlags,
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
      );
      addTearDown(extensionManager.dispose);
      final buildManager = ExtensionBuildManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        logger: logger,
      );

      final List<ExtensionNativeAssetsConfig> emptyConfigs = await buildManager
          .resolveNativeAssetsConfig(
            buildMode: .debug,
            flutterRoot: Uri.parse('file:///flutter/'),
            mainPath: 'lib/main.dart',
            outputDir: Uri.parse('file:///project/build/out/'),
            projectRoot: Uri.parse('file:///project/'),
            resolvedArtifacts: const <String, String>{},
            targetName: 'custom-data-only',
          );
      expect(emptyConfigs, isEmpty);

      final List<ExtensionNativeAssetsConfig> multiConfigs = await buildManager
          .resolveNativeAssetsConfig(
            buildMode: .release,
            flutterRoot: Uri.parse('file:///flutter/'),
            mainPath: 'lib/app.dart',
            outputDir: Uri.parse('file:///project/build/explicit_out/'),
            projectRoot: Uri.parse('file:///project/'),
            resolvedArtifacts: const <String, String>{'icuData': '/flutter/icudtl.dat'},
            targetName: 'custom-multi',
          );
      expect(multiConfigs, hasLength(2));
      expect(multiConfigs[0].targetOs, 'linux');
      expect(multiConfigs[0].targetArchitecture, 'arm64');
      expect(multiConfigs[0].linkModePreference, ExtensionLinkModePreference.preferDynamic);
      expect(multiConfigs[0].cCompilerConfig?.cc, Uri.parse('file:///sdk/bin/aarch64-clang'));
      expect(multiConfigs[1].targetOs, 'linux');
      expect(multiConfigs[1].targetArchitecture, 'x64');
      expect(multiConfigs[1].linkModePreference, ExtensionLinkModePreference.static);
      expect(multiConfigs[1].cCompilerConfig, isNull);

      expect(await events.moveNext(), isTrue);
      expect(events.current, <String, Object?>{
        'buildMode': 'release',
        'flutterRoot': 'file:///flutter/',
        'mainPath': 'lib/app.dart',
        'outputDir': 'file:///project/build/explicit_out/',
        'pluginsCount': 0,
        'projectRoot': 'file:///project/',
        'resolvedArtifacts': const <String, String>{'icuData': '/flutter/icudtl.dat'},
      });

      final List<ExtensionNativeAssetsConfig> winConfigs = await buildManager
          .resolveNativeAssetsConfig(
            buildMode: .debug,
            flutterRoot: Uri.parse('file:///flutter/'),
            mainPath: 'lib/main.dart',
            outputDir: Uri.parse('file:///project/build/win/'),
            projectRoot: Uri.parse('file:///project/'),
            resolvedArtifacts: const <String, String>{},
            targetName: 'custom-win',
          );
      expect(winConfigs, hasLength(1));
      expect(winConfigs.single.linkModePreference, ExtensionLinkModePreference.preferStatic);
      expect(
        winConfigs.single.cCompilerConfig?.windows?.developerCommandPrompt?.script,
        Uri.parse('file:///C:/VS/vcvarsall.bat'),
      );
      expect(
        winConfigs.single.cCompilerConfig?.windows?.developerCommandPrompt?.arguments,
        const <String>['amd64'],
      );

      // Unknown target in BuildManager returns empty list; direct RPC rejects with RpcException.
      final List<ExtensionNativeAssetsConfig> unknownConfigs = await buildManager
          .resolveNativeAssetsConfig(
            buildMode: .debug,
            flutterRoot: Uri.parse('file:///flutter/'),
            mainPath: 'lib/main.dart',
            outputDir: Uri.parse('file:///project/build/out/'),
            projectRoot: Uri.parse('file:///project/'),
            resolvedArtifacts: const <String, String>{},
            targetName: 'nonexistent',
          );
      expect(unknownConfigs, isEmpty);

      final ExtensionConnection connection = extensionManager.connections.single;
      await expectLater(
        () => connection.sendRequest(
          BuildService.resolveNativeAssetsConfigMethod,
          params: const <String, Object?>{
            BuildService.buildModeParam: 'debug',
            BuildService.flutterRootParam: 'file:///flutter/',
            BuildService.mainPathParam: 'lib/main.dart',
            BuildService.outputDirParam: 'file:///project/build/out/',
            BuildService.projectRootParam: 'file:///project/',
            BuildService.resolvedArtifactsParam: <String, String>{},
            BuildService.targetNameParam: 'nonexistent',
          },
        ),
        throwsA(
          isA<RpcException>()
              .having((RpcException e) => e.code, 'code', -32602)
              .having(
                (RpcException e) => e.message,
                'message',
                contains('Unknown build target: nonexistent'),
              ),
        ),
      );

      // Deterministically verify no extra resolveNativeAssetsConfig calls occurred before shutdown.
      await extensionManager.dispose();
      expect(await events.moveNext(), isTrue);
      expect(events.current, _shutdownEvent);
    });

    test('encode/parseExtensionNativeAssetsConfigs validates base64, UTF-8, JSON, schema, duplicates, and unsupported OSes', () {
      final configs = <ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
        ExtensionNativeAssetsConfig(
          targetArchitecture: 'x64',
          targetOs: 'fuchsia',
          linkModePreference: ExtensionLinkModePreference.preferStatic,
        ),
      ];
      final String encoded = encodeExtensionNativeAssetsConfigs(configs);
      expect(encoded.contains(','), isFalse);
      final defines = <String, String>{kExtensionNativeAssetsConfigs: encoded};
      expect(hasExtensionPlatformDefines(defines), isTrue);
      expect(parseExtensionNativeAssetsConfigs(defines), configs);
      expect(parseExtensionNativeAssetsConfigs(const <String, String>{}), isEmpty);

      // Invalid base64, invalid JSON, non-list JSON, and invalid schema.
      final invalidValues = <String>[
        'not!valid!base64',
        base64.encode(utf8.encode('not-json')),
        base64.encode(utf8.encode('{"targetOs":"linux"}')),
        base64.encode(utf8.encode('[{"targetOs":"linux","targetArchitecture":"mips"}]')),
      ];
      for (final invalidValue in invalidValues) {
        expect(
          () => parseExtensionNativeAssetsConfigs(<String, String>{
            kExtensionNativeAssetsConfigs: invalidValue,
          }),
          throwsToolExit(message: 'Invalid "$kExtensionNativeAssetsConfigs" define'),
        );
      }
      // Valid base64 containing invalid UTF-8 throws ToolExit via convert.dart's utf8 decoder.
      expect(
        () => parseExtensionNativeAssetsConfigs(<String, String>{
          kExtensionNativeAssetsConfigs: base64.encode(const <int>[0xFF, 0xFE]),
        }),
        throwsToolExit(message: 'Bad UTF-8 encoding'),
      );

      // Duplicate (targetOs, targetArchitecture) rejected.
      final String duplicateJson = encodeExtensionNativeAssetsConfigs(<ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
      ]);
      expect(
        () => resolveCustomNativeAssetConfigs(<String, String>{
          kExtensionNativeAssetsConfigs: duplicateJson,
        }),
        throwsToolExit(message: 'Duplicate native assets configuration for target "linux_arm64"'),
      );

      // Unsupported OSes requiring platform SDK version configuration rejected.
      for (final unsupportedOs in const <String>['android', 'ios', 'macos']) {
        final String unsupportedJson = encodeExtensionNativeAssetsConfigs(
          <ExtensionNativeAssetsConfig>[
            ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: unsupportedOs),
          ],
        );
        expect(
          () => resolveCustomNativeAssetConfigs(<String, String>{
            kExtensionNativeAssetsConfigs: unsupportedJson,
          }),
          throwsToolExit(message: 'platform SDK version configuration on CodeConfig'),
        );
      }
    });
  });

  group('CustomCodeAssetTarget, CustomDataAssetTarget, and InstallCodeAssets', () {
    Environment createEnvironment({
      required MemoryFileSystem fileSystem,
      required BufferLogger logger,
      required Map<String, String> defines,
      FeatureFlags? featureFlags,
    }) {
      final Directory root = fileSystem.systemTempDirectory.childDirectory('ext_hooks_test')
        ..createSync(recursive: true);
      final Directory projectDir = root.childDirectory('app')..createSync(recursive: true);
      final Directory buildDir =
          projectDir.childDirectory('.dart_tool').childDirectory('flutter_build')
            ..createSync(recursive: true);
      final Directory outputDir = projectDir.childDirectory('build_out')
        ..createSync(recursive: true);
      final Directory flutterRoot = root.childDirectory('flutter')..createSync(recursive: true);
      final Directory cacheDir = flutterRoot.childDirectory('bin').childDirectory('cache')
        ..createSync(recursive: true);
      return Environment.test(
        projectDir,
        artifacts: Artifacts.test(),
        buildDir: buildDir,
        cacheDir: cacheDir,
        defines: defines,
        fileSystem: fileSystem,
        flutterRootDir: flutterRoot,
        logger: logger,
        outputDir: outputDir,
        processManager: FakeProcessManager.any(),
        featureFlags:
            featureFlags ??
            TestFeatureFlags(
              isDartDataAssetsEnabled: true,
              isNativeAssetsEnabled: true,
              isToolExtensionsEnabled: true,
            ),
      );
    }

    test('forwards LinkModePreference and WindowsCCompilerConfig into CodeConfig', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();

      const expectedPreferences = <ExtensionLinkModePreference, LinkModePreference>{
        ExtensionLinkModePreference.dynamic: LinkModePreference.dynamic,
        ExtensionLinkModePreference.static: LinkModePreference.static,
        ExtensionLinkModePreference.preferDynamic: LinkModePreference.preferDynamic,
        ExtensionLinkModePreference.preferStatic: LinkModePreference.preferStatic,
      };

      for (final MapEntry(:ExtensionLinkModePreference key, :LinkModePreference value)
          in expectedPreferences.entries) {
        final capturedCodeConfigs = <CodeConfig>[];
        final runner = FakeFlutterNativeAssetsBuildRunner(
          packagesWithNativeAssetsResult: const <String>['my_pkg'],
          onBuild: (BuildInput input) {
            capturedCodeConfigs.add(input.config.code);
            return const FakeFlutterNativeAssetsBuilderResult();
          },
        );
        final Environment env = createEnvironment(
          fileSystem: fileSystem,
          logger: logger,
          defines: <String, String>{
            kBuildMode: 'debug',
            kTargetPlatform: 'custom-win-x64',
            kExtensionNativeAssetsConfigs: encodeExtensionNativeAssetsConfigs(
              <ExtensionNativeAssetsConfig>[
                ExtensionNativeAssetsConfig(
                  targetArchitecture: 'x64',
                  targetOs: 'windows',
                  cCompilerConfig: ExtensionCCompilerConfig(
                    ar: Uri.parse('file:///C:/VS/lib.exe'),
                    cc: Uri.parse('file:///C:/VS/cl.exe'),
                    ld: Uri.parse('file:///C:/VS/link.exe'),
                    windows: ExtensionWindowsCCompilerConfig(
                      developerCommandPrompt: ExtensionDeveloperCommandPrompt(
                        script: Uri.parse('file:///C:/VS/vcvarsall.bat'),
                        arguments: const <String>['amd64', '-vcvars_ver=14.3'],
                      ),
                    ),
                  ),
                  linkModePreference: key,
                ),
              ],
            ),
          },
        );

        await BuildHooks(buildRunner: runner).build(env);
        expect(capturedCodeConfigs, hasLength(1));
        final CodeConfig code = capturedCodeConfigs.single;
        expect(code.targetOS, OS.windows);
        expect(code.targetArchitecture, Architecture.x64);
        expect(code.linkModePreference, value);
        expect(code.cCompiler?.archiver, Uri.parse('file:///C:/VS/lib.exe'));
        expect(code.cCompiler?.compiler, Uri.parse('file:///C:/VS/cl.exe'));
        expect(code.cCompiler?.linker, Uri.parse('file:///C:/VS/link.exe'));
        expect(
          code.cCompiler?.windows.developerCommandPrompt?.script,
          Uri.parse('file:///C:/VS/vcvarsall.bat'),
        );
        expect(code.cCompiler?.windows.developerCommandPrompt?.arguments, const <String>[
          'amd64',
          '-vcvars_ver=14.3',
        ]);
      }

      // Windows target with CCompilerConfig omitting `windows` still initializes WindowsCCompilerConfig.
      final capturedDefaultWindows = <CodeConfig>[];
      final defaultWinRunner = FakeFlutterNativeAssetsBuildRunner(
        packagesWithNativeAssetsResult: const <String>['my_pkg'],
        onBuild: (BuildInput input) {
          capturedDefaultWindows.add(input.config.code);
          return const FakeFlutterNativeAssetsBuilderResult();
        },
      );
      final Environment defaultWinEnv = createEnvironment(
        fileSystem: fileSystem,
        logger: logger,
        defines: <String, String>{
          kBuildMode: 'debug',
          kTargetPlatform: 'custom-win-x64',
          kExtensionNativeAssetsConfigs: encodeExtensionNativeAssetsConfigs(
            <ExtensionNativeAssetsConfig>[
              ExtensionNativeAssetsConfig(
                targetArchitecture: 'x64',
                targetOs: 'windows',
                cCompilerConfig: ExtensionCCompilerConfig(
                  ar: Uri.parse('file:///C:/VS/lib.exe'),
                  cc: Uri.parse('file:///C:/VS/cl.exe'),
                  ld: Uri.parse('file:///C:/VS/link.exe'),
                ),
              ),
            ],
          ),
        },
      );
      await BuildHooks(buildRunner: defaultWinRunner).build(defaultWinEnv);
      expect(capturedDefaultWindows.single.cCompiler?.windows.developerCommandPrompt, isNull);
    });

    test(
      'falls back to CustomDataAssetTarget and writes empty manifest when config list is empty',
      () async {
        final fileSystem = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final File dataFile = fileSystem.file('/tmp/data.txt')
          ..createSync(recursive: true)
          ..writeAsStringSync('hello');

        var buildCodeAssetsEnabled = false;
        var buildDataAssetsEnabled = false;
        final runner = FakeFlutterNativeAssetsBuildRunner(
          packagesWithNativeAssetsResult: const <String>['data_pkg'],
          onBuild: (BuildInput input) {
            buildCodeAssetsEnabled = input.config.buildCodeAssets;
            buildDataAssetsEnabled = input.config.buildDataAssets;
            return FakeFlutterNativeAssetsBuilderResult.fromAssets(
              dataAssets: <DataAsset>[
                DataAsset(package: 'data_pkg', name: 'assets/data.txt', file: dataFile.uri),
              ],
            );
          },
        );

        final Environment env = createEnvironment(
          fileSystem: fileSystem,
          logger: logger,
          defines: <String, String>{
            kBuildMode: 'debug',
            kTargetPlatform: 'custom-data-only',
            kExtensionBuildTarget: 'custom-data-only',
          },
        );

        await BuildHooks(buildRunner: runner).build(env);
        await LinkHooks(buildRunner: runner).build(env);
        await const InstallCodeAssets().build(env);

        expect(buildCodeAssetsEnabled, isFalse);
        expect(buildDataAssetsEnabled, isTrue);

        final DartHooksResult loadedResult = await LinkHooks.loadHookResult(env);
        expect(loadedResult.codeAssets, isEmpty);
        expect(loadedResult.dataAssets, hasLength(1));

        final File manifestFile = env.buildDir.childFile(InstallCodeAssets.nativeAssetsFilename);
        final File flutterAssetsManifest = env.buildDir
            .childDirectory('flutter_assets')
            .childFile('NativeAssetsManifest.json');
        expect(manifestFile, exists);
        expect(flutterAssetsManifest, isNot(exists));
        expect(json.decode(manifestFile.readAsStringSync()), const <String, Object?>{
          'format-version': <int>[1, 0, 0],
          'native-assets': <String, Object?>{},
        });
      },
    );

    for (final style in const <FileSystemStyle>[FileSystemStyle.posix, FileSystemStyle.windows]) {
      final styleLabel = style == FileSystemStyle.windows ? 'windows' : 'posix';
      test(
        'stages single-ABI code assets and formats cross-compile system paths on $styleLabel',
        () async {
          final fileSystem = MemoryFileSystem.test(style: style);
          final logger = BufferLogger.test();
          final Environment env = createEnvironment(
            fileSystem: fileSystem,
            logger: logger,
            defines: <String, String>{
              kBuildMode: 'release',
              kTargetPlatform: 'custom-arm64',
              kExtensionNativeAssetsConfigs: encodeExtensionNativeAssetsConfigs(
                <ExtensionNativeAssetsConfig>[
                  ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
                ],
              ),
            },
          );
          final File sourceLib = env.projectDir.childFile('libfoo.so')
            ..writeAsStringSync('linux-arm64-elf');

          final runner = FakeFlutterNativeAssetsBuildRunner(
            packagesWithNativeAssetsResult: const <String>['my_pkg'],
            onBuild: (BuildInput input) {
              expect(input.config.code.targetOS, OS.linux);
              expect(input.config.code.targetArchitecture, Architecture.arm64);
              return FakeFlutterNativeAssetsBuilderResult.fromAssets(
                codeAssets: <CodeAsset>[
                  CodeAsset(
                    package: 'my_pkg',
                    name: 'foo.dart',
                    linkMode: DynamicLoadingBundled(),
                    file: sourceLib.uri,
                  ),
                  CodeAsset(
                    package: 'my_pkg',
                    name: 'sys.dart',
                    linkMode: DynamicLoadingSystem(Uri.parse('file:///usr/lib/libsqlite3.so')),
                  ),
                ],
              );
            },
          );

          await BuildHooks(buildRunner: runner).build(env);
          await LinkHooks(buildRunner: runner).build(env);
          await const InstallCodeAssets().build(env);

          final File stagedLib = env.outputDir
              .childDirectory('native_assets')
              .childDirectory('linux')
              .childDirectory('arm64')
              .childFile('libfoo.so');
          expect(stagedLib, exists);
          expect(stagedLib.readAsStringSync(), 'linux-arm64-elf');

          final File manifestFile = env.buildDir.childFile(InstallCodeAssets.nativeAssetsFilename);
          final File flutterAssetsManifest = env.buildDir
              .childDirectory('flutter_assets')
              .childFile('NativeAssetsManifest.json');
          expect(manifestFile, exists);
          expect(flutterAssetsManifest, isNot(exists));
          final manifest = json.decode(manifestFile.readAsStringSync()) as Map<String, Object?>;
          final nativeAssets = manifest['native-assets']! as Map<String, Object?>;
          expect(nativeAssets['linux_arm64'], <String, Object?>{
            'package:my_pkg/foo.dart': <String>['absolute', 'libfoo.so'],
            // Always POSIX forward slashes for Linux target even on Windows FileSystemStyle.
            'package:my_pkg/sys.dart': <String>['system', '/usr/lib/libsqlite3.so'],
          });

          final Depfile depfile = env.depFileService.parse(
            env.buildDir.childFile(InstallCodeAssets.depFilename),
          );
          expect(
            depfile.outputs.map((File f) => f.path),
            unorderedEquals(<String>[manifestFile.path, stagedLib.path]),
          );
        },
      );

      test(
        'stages multi-ABI code assets into native_assets/<os>/<arch>/ without cross-ABI wipe on $styleLabel',
        () async {
          final fileSystem = MemoryFileSystem.test(style: style);
          final logger = BufferLogger.test();
          final Environment env = createEnvironment(
            fileSystem: fileSystem,
            logger: logger,
            defines: <String, String>{
              kBuildMode: 'debug',
              kTargetPlatform: 'custom-multi',
              kExtensionNativeAssetsConfigs: encodeExtensionNativeAssetsConfigs(
                <ExtensionNativeAssetsConfig>[
                  ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
                  ExtensionNativeAssetsConfig(targetArchitecture: 'x64', targetOs: 'linux'),
                ],
              ),
            },
          );
          final File arm64Source = env.projectDir.childDirectory('arm64').childFile('libfoo.so')
            ..createSync(recursive: true)
            ..writeAsStringSync('arm64-binary');
          final File x64Source = env.projectDir.childDirectory('x64').childFile('libfoo.so')
            ..createSync(recursive: true)
            ..writeAsStringSync('x64-binary');

          // Seed stale files in each ABI subdir to confirm per-ABI cleanup preserves sibling ABIs.
          final File staleArm64 =
              env.outputDir
                  .childDirectory('native_assets')
                  .childDirectory('linux')
                  .childDirectory('arm64')
                  .childFile('stale.so')
                ..createSync(recursive: true);

          final seenArchs = <Architecture>[];
          final runner = FakeFlutterNativeAssetsBuildRunner(
            packagesWithNativeAssetsResult: const <String>['my_pkg'],
            onBuild: (BuildInput input) {
              final Architecture arch = input.config.code.targetArchitecture;
              seenArchs.add(arch);
              return FakeFlutterNativeAssetsBuilderResult.fromAssets(
                codeAssets: <CodeAsset>[
                  CodeAsset(
                    package: 'my_pkg',
                    name: 'foo.dart',
                    linkMode: DynamicLoadingBundled(),
                    file: arch == Architecture.arm64 ? arm64Source.uri : x64Source.uri,
                  ),
                ],
              );
            },
          );

          await BuildHooks(buildRunner: runner).build(env);
          await LinkHooks(buildRunner: runner).build(env);
          await const InstallCodeAssets().build(env);

          expect(seenArchs, <Architecture>[Architecture.arm64, Architecture.x64]);
          expect(staleArm64, isNot(exists));

          final File stagedArm64 = env.outputDir
              .childDirectory('native_assets')
              .childDirectory('linux')
              .childDirectory('arm64')
              .childFile('libfoo.so');
          final File stagedX64 = env.outputDir
              .childDirectory('native_assets')
              .childDirectory('linux')
              .childDirectory('x64')
              .childFile('libfoo.so');
          expect(stagedArm64, exists);
          expect(stagedArm64.readAsStringSync(), 'arm64-binary');
          expect(stagedX64, exists);
          expect(stagedX64.readAsStringSync(), 'x64-binary');

          final File manifestFile = env.buildDir.childFile(InstallCodeAssets.nativeAssetsFilename);
          expect(manifestFile, exists);
          final manifest = json.decode(manifestFile.readAsStringSync()) as Map<String, Object?>;
          final nativeAssets = manifest['native-assets']! as Map<String, Object?>;
          expect(nativeAssets, <String, Object?>{
            'linux_arm64': <String, Object?>{
              'package:my_pkg/foo.dart': <String>['absolute', 'libfoo.so'],
            },
            'linux_x64': <String, Object?>{
              'package:my_pkg/foo.dart': <String>['absolute', 'libfoo.so'],
            },
          });
        },
      );
    }

    test(
      'targetLocationForCodeAsset formats DynamicLoadingSystem paths using target OS semantics',
      () {
        final linuxAsset = FlutterCodeAsset(
          codeAsset: CodeAsset(
            package: 'pkg',
            name: 'linux_sys.dart',
            linkMode: DynamicLoadingSystem(Uri.parse('file:///usr/lib/libfoo.so')),
          ),
          os: OS.linux,
          architecture: Architecture.arm64,
        );
        final FlutterCodeAssetTargetLocation linuxLocation = targetLocationForCodeAsset(
          linuxAsset,
          (_) => throw StateError('unexpected bundled callback'),
        );
        expect(linuxLocation.runtimePath, const NativeAssetSystemPath('/usr/lib/libfoo.so'));

        final windowsAsset = FlutterCodeAsset(
          codeAsset: CodeAsset(
            package: 'pkg',
            name: 'win_sys.dart',
            linkMode: DynamicLoadingSystem(Uri.parse('file:///C:/Windows/System32/foo.dll')),
          ),
          os: OS.windows,
          architecture: Architecture.x64,
        );
        final FlutterCodeAssetTargetLocation windowsLocation = targetLocationForCodeAsset(
          windowsAsset,
          (_) => throw StateError('unexpected bundled callback'),
        );
        expect(
          windowsLocation.runtimePath,
          const NativeAssetSystemPath(r'C:\Windows\System32\foo.dll'),
        );
      },
    );
  });

  group('AssembleCommand DAG-aware native assets resolution', () {
    late MemoryFileSystem fileSystem;
    late BufferLogger logger;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
      final Directory projectDir = fileSystem.directory('/project')..createSync(recursive: true);
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
dependencies:
  flutter:
    sdk: flutter
''');
      fileSystem.currentDirectory = projectDir;
    });

    ({
      AssembleCommand command,
      Environment? Function() capturedEnvironment,
      _TrackingExtensionManager extensionManager,
      StreamIterator<Object?> events,
    })
    createHarness({bool isToolExtensionsEnabled = true}) {
      final eventsPort = ReceivePort();
      addTearDown(eventsPort.close);
      final events = StreamIterator<Object?>(eventsPort);
      addTearDown(events.cancel);

      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: isToolExtensionsEnabled);
      final extensionManager = _TrackingExtensionManager(
        entryPoints: <ExtensionEntryPoint>[_createHooksEntryPoint(eventsPort.sendPort)],
        featureFlags: featureFlags,
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
      );
      addTearDown(extensionManager.dispose);
      final buildManager = ExtensionBuildManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        logger: logger,
      );

      Environment? capturedEnv;
      final cache = FakeCache(fileSystem: fileSystem, flutterRoot: '/flutter');
      final command = AssembleCommand(
        androidContext: FakeAndroidContext(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (Target _, Environment env) {
          capturedEnv = env;
        }),
        extensionBuildManager: buildManager,
        featureFlags: featureFlags,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: cache,
          fs: fileSystem,
          logger: logger,
          signals: FakeSignals(),
        ),
        xcode: null,
      );
      return (
        command: command,
        capturedEnvironment: () => capturedEnv,
        extensionManager: extensionManager,
        events: events,
      );
    }

    test('preserves comma-separated -d defines and round-trips base64 ExtensionNativeAssetsConfigs via CLI -d', () async {
      final (
        :AssembleCommand command,
        :Environment? Function() capturedEnvironment,
        extensionManager: _,
        events: _,
      ) = createHarness();

      final expectedConfigs = <ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
        ExtensionNativeAssetsConfig(
          targetArchitecture: 'x64',
          targetOs: 'linux',
          linkModePreference: ExtensionLinkModePreference.preferStatic,
        ),
      ];
      final String encodedConfigs = encodeExtensionNativeAssetsConfigs(expectedConfigs);

      await createTestCommandRunner(command).run(<String>[
        'assemble',
        '--output=/project/build/cli_defines',
        '-dA=1,B=2',
        '-dTargetPlatform=custom-multi',
        '-d$kExtensionNativeAssetsConfigs=$encodedConfigs',
        '-dBuildMode=debug',
        'install_code_assets',
      ]);

      final Map<String, String> defines = capturedEnvironment()!.defines;
      expect(defines['A'], '1');
      expect(defines['B'], '2');
      expect(parseExtensionNativeAssetsConfigs(defines), expectedConfigs);
    });

    test(
      'skips resolveNativeAssetsConfig when target DAG has no hook targets or define is explicit',
      () async {
        final (
          :AssembleCommand command,
          :Environment? Function() capturedEnvironment,
          :_TrackingExtensionManager extensionManager,
          :StreamIterator<Object?> events,
        ) = createHarness();

        // kernel_snapshot_program does not depend on BuildHooks, LinkHooks, or InstallCodeAssets.
        await createTestCommandRunner(command).run(<String>[
          'assemble',
          '--output=/project/build/kernel_only',
          '-d$kExtensionBuildTarget=custom-multi',
          '-dBuildMode=debug',
          'kernel_snapshot_program',
        ]);
        expect(capturedEnvironment()!.defines[kTargetPlatform], 'custom-multi');
        expect(capturedEnvironment()!.defines.containsKey(kExtensionNativeAssetsConfigs), isFalse);

        // Custom leaf assemble target without hook dependencies also skips the RPC.
        await createTestCommandRunner(command).run(<String>[
          'assemble',
          '--output=/project/build/leaf_only',
          '-d$kExtensionBuildTarget=custom-multi',
          '-dBuildMode=debug',
          'custom-leaf-assemble',
        ]);
        expect(capturedEnvironment()!.defines.containsKey(kExtensionNativeAssetsConfigs), isFalse);

        // Explicit -dExtensionNativeAssetsConfigs skips the RPC even when install_code_assets is requested.
        final String explicitConfigs = encodeExtensionNativeAssetsConfigs(
          <ExtensionNativeAssetsConfig>[
            ExtensionNativeAssetsConfig(targetArchitecture: 'x64', targetOs: 'fuchsia'),
          ],
        );
        await createTestCommandRunner(command).run(<String>[
          'assemble',
          '--output=/project/build/explicit_define',
          '-d$kExtensionBuildTarget=custom-multi',
          '-d$kExtensionNativeAssetsConfigs=$explicitConfigs',
          '-dBuildMode=debug',
          'install_code_assets',
        ]);
        expect(capturedEnvironment()!.defines[kExtensionNativeAssetsConfigs], explicitConfigs);

        // Deterministically confirm zero resolveNativeAssetsConfig events were emitted before shutdown.
        await extensionManager.dispose();
        expect(await events.moveNext(), isTrue);
        expect(events.current, _shutdownEvent);
      },
    );

    test('invokes resolveNativeAssetsConfig with actual -o outputDir for install_code_assets and dependent ExtensionTarget', () async {
      final (
        :AssembleCommand command,
        :Environment? Function() capturedEnvironment,
        :_TrackingExtensionManager extensionManager,
        :StreamIterator<Object?> events,
      ) = createHarness();

      await createTestCommandRunner(command).run(<String>[
        'assemble',
        '--output=/project/build/actual_cli_output',
        '-d$kExtensionBuildTarget=custom-multi',
        '-dBuildMode=release',
        '-dTargetFile=lib/custom_main.dart',
        'install_code_assets',
      ]);

      expect(await events.moveNext(), isTrue);
      final firstEvent = events.current! as Map<String, Object?>;
      expect(firstEvent['outputDir'], 'file:///project/build/actual_cli_output/');
      expect(firstEvent['buildMode'], 'release');
      expect(firstEvent['mainPath'], 'lib/custom_main.dart');
      expect(firstEvent['pluginsCount'], 0);
      expect(
        (firstEvent['resolvedArtifacts']! as Map<Object?, Object?>).containsKey('icuData'),
        isTrue,
      );

      final List<ExtensionNativeAssetsConfig> decoded = parseExtensionNativeAssetsConfigs(
        capturedEnvironment()!.defines,
      );
      expect(decoded, hasLength(2));
      expect(decoded[0].targetArchitecture, 'arm64');
      expect(decoded[1].targetArchitecture, 'x64');

      // Custom ExtensionTarget depending on BuiltInTargets.installCodeAssets also triggers resolution.
      await createTestCommandRunner(command).run(<String>[
        'assemble',
        '--output=/project/build/via_ext_target',
        '-d$kExtensionBuildTarget=custom-multi',
        '-dBuildMode=debug',
        'custom-hooks-assemble',
      ]);

      expect(await events.moveNext(), isTrue);
      final secondEvent = events.current! as Map<String, Object?>;
      expect(secondEvent['outputDir'], 'file:///project/build/via_ext_target/');
      expect(parseExtensionNativeAssetsConfigs(capturedEnvironment()!.defines), hasLength(2));

      await extensionManager.dispose();
      expect(await events.moveNext(), isTrue);
      expect(events.current, _shutdownEvent);
    });

    test('rejects ExtensionNativeAssetsConfigs when tool extensions are disabled', () async {
      final (
        :AssembleCommand command,
        capturedEnvironment: _,
        :_TrackingExtensionManager extensionManager,
        events: _,
      ) = createHarness(
        isToolExtensionsEnabled: false,
      );

      final String encoded = encodeExtensionNativeAssetsConfigs(<ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
      ]);
      await expectLater(
        () => createTestCommandRunner(command).run(<String>[
          'assemble',
          '--output=/project/build/disabled',
          '-dTargetPlatform=custom-arm64',
          '-d$kExtensionNativeAssetsConfigs=$encoded',
          '-dBuildMode=debug',
          'install_code_assets',
        ]),
        throwsToolExit(message: 'require the tool extensions feature to be enabled'),
      );
      expect(extensionManager.ensureInitializedCalls, 0);
    });
  });
}
