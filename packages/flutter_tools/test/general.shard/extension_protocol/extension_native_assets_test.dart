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
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';
import '../isolated/fake_native_assets_build_runner.dart';

const _shutdownEvent = 'shutdown';

final class _DefaultBuildTarget extends BuildTarget {
  const _DefaultBuildTarget()
    : super(description: 'Default build target.', outputDir: '{OUTPUT_DIR}/default');

  @override
  String get name => 'custom-default';

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async =>
      const ExtensionBuildResult();
}

final class _TestHooksBuildTarget extends BuildTarget {
  const _TestHooksBuildTarget({
    required this.name,
    required super.outputDir,
    this.artifacts = const <ExtensionArtifact>{},
    this.configs = const <ExtensionNativeAssetsConfig>[],
    this.eventsPort,
    this.pluginPlatformKey,
    this.rpcErrorMessage,
    super.targetPlatforms = const <String>{},
  }) : super(description: 'Test hooks build target.');

  @override
  final String name;

  @override
  final Set<ExtensionArtifact> artifacts;

  @override
  final String? pluginPlatformKey;

  final List<ExtensionNativeAssetsConfig> configs;
  final SendPort? eventsPort;
  final String? rpcErrorMessage;

  @override
  Future<List<ExtensionNativeAssetsConfig>> resolveNativeAssetsConfig(
    ExtensionBuildContext context,
  ) async {
    eventsPort?.send(context.toMap());
    if (rpcErrorMessage case final String message) {
      throw ToolExtensionException(message);
    }
    return configs;
  }

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async =>
      const ExtensionBuildResult();
}

final class _TestAssembleTarget extends AssembleTarget {
  const _TestAssembleTarget({required this.name, this.dependencies = const <String>[]})
    : super(description: 'Test assemble target.', targetPlatform: 'custom-multi');

  @override
  final String name;

  @override
  final List<String> dependencies;

  @override
  Future<void> build(ExtensionAssembleContext context) async {}
}

final class _HooksTestBuildService extends BuildService {
  _HooksTestBuildService(this._eventsPort);

  final SendPort _eventsPort;

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[
    const _DefaultBuildTarget(),
    const _TestHooksBuildTarget(
      name: 'custom-data-only',
      outputDir: '{OUTPUT_DIR}/default_hooks',
      targetPlatforms: <String>{'custom-data-only'},
    ),
    _TestHooksBuildTarget(
      name: 'custom-multi',
      outputDir: '{OUTPUT_DIR}/target_configured_dir',
      artifacts: const <ExtensionArtifact>{BuiltInArtifacts.icuData},
      configs: <ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(
          targetArchitecture: 'arm64',
          targetOs: 'linux',
          cCompilerConfig: ExtensionCCompilerConfig(
            ar: Uri.parse('file:///sdk/bin/aarch64-ar'),
            cc: Uri.parse('file:///sdk/bin/aarch64-clang'),
            ld: Uri.parse('file:///sdk/bin/aarch64-ld'),
          ),
          linkModePreference: .preferDynamic,
        ),
        ExtensionNativeAssetsConfig(
          targetArchitecture: 'x64',
          targetOs: 'linux',
          linkModePreference: .static,
        ),
      ],
      eventsPort: _eventsPort,
      pluginPlatformKey: 'custom_os',
      targetPlatforms: const <String>{'custom-multi', 'linux-x64', 'linux-arm64'},
    ),
    _TestHooksBuildTarget(
      name: 'custom-linux-artifact',
      outputDir: '{OUTPUT_DIR}/custom_linux',
      artifacts: const <ExtensionArtifact>{BuiltInArtifacts.genSnapshot},
      configs: <ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
      ],
      eventsPort: _eventsPort,
      targetPlatforms: const <String>{'linux-x64', 'linux-arm64'},
    ),
    _TestHooksBuildTarget(
      name: 'custom-platformless',
      outputDir: '{OUTPUT_DIR}/custom_platformless',
      configs: <ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
      ],
      eventsPort: _eventsPort,
    ),
    _TestHooksBuildTarget(
      name: 'custom-win',
      outputDir: '{OUTPUT_DIR}/custom_win',
      configs: <ExtensionNativeAssetsConfig>[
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
          linkModePreference: .preferStatic,
        ),
      ],
      targetPlatforms: const <String>{'custom-win-x64'},
    ),
    const _TestHooksBuildTarget(
      name: 'custom-failing',
      outputDir: '{OUTPUT_DIR}/custom_failing',
      rpcErrorMessage: 'toolchain not found',
    ),
  ];

  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[
    _TestAssembleTarget(name: 'custom-leaf-assemble'),
    _TestAssembleTarget(
      name: 'custom-hooks-assemble',
      dependencies: <String>[BuiltInTargets.installCodeAssets],
    ),
  ];

  @override
  Future<void> shutdown() async {
    _eventsPort.send(_shutdownEvent);
  }
}

final class _MalformedNativeAssetsService extends ToolExtensionService {
  _MalformedNativeAssetsService(this._rawResponse);

  final Object? _rawResponse;

  @override
  String get namespace => BuildService.serviceNamespace;

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async => <String, ExtensionRpcHandler>{
    'getBuildTargets': (_) async => <Map<String, Object?>>[
      ExtensionBuildTarget(
        description: 'Malformed native assets target.',
        name: 'malformed-target',
        outputDir: '{OUTPUT_DIR}/malformed',
      ).toMap(),
    ],
    'resolveNativeAssetsConfig': (_) async => _rawResponse,
  };

  @override
  Future<void> shutdown() async {}
}

ExtensionEntryPoint _createEntryPoint(String extensionName, ToolExtensionService service) {
  return (SendPort sendPort) {
    unawaited(
      ToolExtensionEntryPoint.run(
        sendPort,
        <ToolExtensionService>[service],
        extensionName: extensionName,
        supportedPlatforms: const <String>{'linux'},
      ),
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

final class _DefaultCompilerBuildRunner extends FakeFlutterNativeAssetsBuildRunner {
  _DefaultCompilerBuildRunner({
    required this.defaultCompiler,
    super.packagesWithNativeAssetsResult,
    super.onBuild,
  });

  final CCompilerConfig defaultCompiler;

  @override
  CCompilerConfig? get cCompilerConfigResult => defaultCompiler;
}

ExtensionBuildContext _testBuildContext({
  BuildMode buildMode = .debug,
  Uri? flutterRoot,
  String mainPath = '/project/lib/main.dart',
  Uri? outputDir,
  Uri? projectRoot,
  Map<String, String> resolvedArtifacts = const <String, String>{},
  String? targetPlatform,
}) => ExtensionBuildContext(
  buildMode: buildMode,
  flutterRoot: flutterRoot ?? Uri.parse('file:///flutter/'),
  mainPath: mainPath,
  outputDir: outputDir ?? Uri.parse('file:///project/build/out/'),
  projectRoot: projectRoot ?? Uri.parse('file:///project/'),
  resolvedArtifacts: resolvedArtifacts,
  targetPlatform: targetPlatform,
  trackWidgetCreation: buildMode == .debug,
  treeShakeIcons: buildMode.isPrecompiled,
);

({
  ExtensionBuildManager buildManager,
  _TrackingExtensionManager extensionManager,
  StreamIterator<Object?> events,
  FeatureFlags featureFlags,
})
_createBuildManager({
  required BufferLogger logger,
  List<ExtensionEntryPoint>? entryPoints,
  bool isNativeAssetsEnabled = true,
  bool isToolExtensionsEnabled = true,
}) {
  final eventsPort = ReceivePort();
  addTearDown(eventsPort.close);
  final events = StreamIterator<Object?>(eventsPort);
  addTearDown(events.cancel);

  final featureFlags = TestFeatureFlags(
    isNativeAssetsEnabled: isNativeAssetsEnabled,
    isToolExtensionsEnabled: isToolExtensionsEnabled,
  );
  final extensionManager = _TrackingExtensionManager(
    entryPoints:
        entryPoints ??
        <ExtensionEntryPoint>[
          _createEntryPoint('custom_hooks_extension', _HooksTestBuildService(eventsPort.sendPort)),
        ],
    featureFlags: featureFlags,
    hostPlatform: HostPlatform.linux_x64,
    logger: logger,
  );
  addTearDown(extensionManager.dispose);
  return (
    buildManager: ExtensionBuildManager(
      extensionManager: extensionManager,
      featureFlags: featureFlags,
      logger: logger,
    ),
    extensionManager: extensionManager,
    events: events,
    featureFlags: featureFlags,
  );
}

void main() {
  group('BuildService.resolveNativeAssetsConfig', () {
    late BufferLogger logger;
    late ReceivePort eventsPort;
    late StreamIterator<Object?> events;
    late ExtensionConnection connection;

    setUp(() async {
      logger = BufferLogger.test();
      eventsPort = ReceivePort();
      events = StreamIterator<Object?>(eventsPort);
      connection = await ExtensionConnection.spawn(
        _createEntryPoint('custom_hooks_extension', _HooksTestBuildService(eventsPort.sendPort)),
        logger: logger,
      );
    });

    tearDown(() async {
      await connection.dispose();
      await events.cancel();
      eventsPort.close();
    });

    test('returns default empty, multi-ABI, and Windows configs over RPC', () async {
      final Object? emptyResponse = await connection.sendRequest(
        BuildService.resolveNativeAssetsConfigMethod,
        params: <String, Object?>{
          BuildService.targetNameParam: 'custom-default',
          ..._testBuildContext().toMap(),
        },
      );
      expect(ExtensionNativeAssetsConfig.listFromJson(emptyResponse), isEmpty);

      final ExtensionBuildContext multiContext = _testBuildContext(
        buildMode: .release,
        mainPath: '/project/lib/app.dart',
        outputDir: Uri.parse('file:///project/build/explicit_out/'),
        resolvedArtifacts: const <String, String>{'icuData': '/flutter/icudtl.dat'},
        targetPlatform: 'custom-multi',
      );
      final Object? multiResponse = await connection.sendRequest(
        BuildService.resolveNativeAssetsConfigMethod,
        params: <String, Object?>{
          BuildService.targetNameParam: 'custom-multi',
          ...multiContext.toMap(),
        },
      );
      final List<ExtensionNativeAssetsConfig> multiConfigs =
          ExtensionNativeAssetsConfig.listFromJson(multiResponse);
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
      expect(ExtensionBuildContext.fromJson(events.current! as Map<String, Object?>), multiContext);

      final Object? winResponse = await connection.sendRequest(
        BuildService.resolveNativeAssetsConfigMethod,
        params: <String, Object?>{
          BuildService.targetNameParam: 'custom-win',
          ..._testBuildContext(outputDir: Uri.parse('file:///project/build/win/')).toMap(),
        },
      );
      final List<ExtensionNativeAssetsConfig> winConfigs = ExtensionNativeAssetsConfig.listFromJson(
        winResponse,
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
    });

    test('propagates ToolExtensionException for unknown targets and target errors', () async {
      await expectLater(
        () => connection.sendRequest(
          BuildService.resolveNativeAssetsConfigMethod,
          params: <String, Object?>{
            BuildService.targetNameParam: 'nonexistent',
            ..._testBuildContext().toMap(),
          },
        ),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Unknown build target: nonexistent'),
          ),
        ),
      );

      await expectLater(
        () => connection.sendRequest(
          BuildService.resolveNativeAssetsConfigMethod,
          params: <String, Object?>{
            BuildService.targetNameParam: 'custom-failing',
            ..._testBuildContext().toMap(),
          },
        ),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('toolchain not found'),
          ),
        ),
      );
    });

    test('throws INVALID_PARAMS RpcException on missing or invalid request parameters', () async {
      final invalidParams = <Map<String, Object?>>[
        const <String, Object?>{},
        _testBuildContext().toMap(),
        <String, Object?>{
          BuildService.targetNameParam: 'custom-default',
          ..._testBuildContext().toMap(),
          ExtensionBuildContext.projectRootKey: 'relative/project/',
        },
      ];
      for (final params in invalidParams) {
        await expectLater(
          () =>
              connection.sendRequest(BuildService.resolveNativeAssetsConfigMethod, params: params),
          throwsA(
            isA<json_rpc.RpcException>().having(
              (json_rpc.RpcException e) => e.code,
              'code',
              error_code.INVALID_PARAMS,
            ),
          ),
        );
      }
    });
  });

  group('ExtensionBuildManager.resolveNativeAssetsConfig and define parsing', () {
    late BufferLogger logger;

    setUp(() {
      logger = BufferLogger.test();
    });

    test('resolves empty, multi-ABI, and Windows configs and rejects unknown targets', () async {
      final (
        :ExtensionBuildManager buildManager,
        :_TrackingExtensionManager extensionManager,
        :StreamIterator<Object?> events,
        featureFlags: _,
      ) = _createBuildManager(
        logger: logger,
      );

      final List<ExtensionNativeAssetsConfig> emptyConfigs = await buildManager
          .resolveNativeAssetsConfig(context: _testBuildContext(), targetName: 'custom-data-only');
      expect(emptyConfigs, isEmpty);

      final ExtensionBuildContext multiContext = _testBuildContext(
        buildMode: .release,
        mainPath: '/project/lib/app.dart',
        outputDir: Uri.parse('file:///project/build/explicit_out/'),
        resolvedArtifacts: const <String, String>{'icuData': '/flutter/icudtl.dat'},
        targetPlatform: 'custom-multi',
      );
      final List<ExtensionNativeAssetsConfig> multiConfigs = await buildManager
          .resolveNativeAssetsConfig(context: multiContext, targetName: 'custom-multi');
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
      expect(ExtensionBuildContext.fromJson(events.current! as Map<String, Object?>), multiContext);

      final List<ExtensionNativeAssetsConfig> winConfigs = await buildManager
          .resolveNativeAssetsConfig(
            context: _testBuildContext(outputDir: Uri.parse('file:///project/build/win/')),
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

      await expectLater(
        () => buildManager.resolveNativeAssetsConfig(
          context: _testBuildContext(),
          targetName: 'nonexistent',
        ),
        throwsToolExit(message: 'No extension found to handle build target nonexistent'),
      );

      await extensionManager.dispose();
      expect(await events.moveNext(), isTrue);
      expect(events.current, _shutdownEvent);
    });

    test('validates URIs, feature flag, RPC errors, and malformed payloads', () async {
      final (:ExtensionBuildManager buildManager, extensionManager: _, events: _, featureFlags: _) =
          _createBuildManager(logger: logger);

      final invalidContexts = <ExtensionBuildContext>[
        _testBuildContext(projectRoot: Uri.parse('relative/project/')),
        _testBuildContext(outputDir: Uri.parse('relative/out/')),
        _testBuildContext(flutterRoot: Uri.parse('relative/flutter/')),
      ];
      for (final context in invalidContexts) {
        await expectLater(
          () =>
              buildManager.resolveNativeAssetsConfig(context: context, targetName: 'custom-multi'),
          throwsArgumentError,
        );
      }

      // RPC failure translates ToolExtensionException to ToolExit naming extension and target.
      await expectLater(
        () => buildManager.resolveNativeAssetsConfig(
          context: _testBuildContext(),
          targetName: 'custom-failing',
        ),
        throwsToolExit(
          message:
              'Failed to resolve native assets config from extension "custom_hooks_extension" '
              'for target "custom-failing": toolchain not found',
        ),
      );

      // Disabled tool extensions throws ToolExit without initializing extensions.
      final (
        buildManager: ExtensionBuildManager disabledBuildManager,
        extensionManager: _TrackingExtensionManager disabledExtensionManager,
        events: _,
        featureFlags: _,
      ) = _createBuildManager(
        logger: logger,
        isToolExtensionsEnabled: false,
      );
      await expectLater(
        () => disabledBuildManager.resolveNativeAssetsConfig(
          context: _testBuildContext(),
          targetName: 'custom-multi',
        ),
        throwsToolExit(message: 'Tool extensions are disabled'),
      );
      expect(disabledExtensionManager.ensureInitializedCalls, 0);

      // Malformed null and non-list RPC payloads throw ToolExit rather than returning empty.
      for (final rawPayload in const <Object?>[null, 'not-a-list']) {
        final (
          buildManager: ExtensionBuildManager malformedManager,
          extensionManager: _,
          events: _,
          featureFlags: _,
        ) = _createBuildManager(
          logger: logger,
          entryPoints: <ExtensionEntryPoint>[
            _createEntryPoint(
              'malformed_hooks_extension',
              _MalformedNativeAssetsService(rawPayload),
            ),
          ],
        );
        await expectLater(
          () => malformedManager.resolveNativeAssetsConfig(
            context: _testBuildContext(),
            targetName: 'malformed-target',
          ),
          throwsToolExit(
            message:
                'Invalid native assets config response from extension "malformed_hooks_extension" '
                'for target "malformed-target"',
          ),
        );
      }
    });

    test('encode/parseExtensionNativeAssetsConfigs validates base64, UTF-8, JSON, schema, duplicates, and unsupported OSes', () {
      final configs = <ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
        ExtensionNativeAssetsConfig(
          targetArchitecture: 'x64',
          targetOs: 'fuchsia',
          linkModePreference: .preferStatic,
        ),
      ];
      final String encoded = encodeExtensionNativeAssetsConfigs(configs);
      expect(encoded.contains(','), isFalse);
      final defines = <String, String>{kExtensionNativeAssetsConfigs: encoded};
      expect(hasExtensionPlatformDefines(defines), isTrue);
      expect(parseExtensionNativeAssetsConfigs(defines), configs);
      expect(parseExtensionNativeAssetsConfigs(const <String, String>{}), isEmpty);

      // Invalid base64, invalid UTF-8, invalid JSON, non-list JSON, and invalid schema.
      final invalidValues = <String>[
        'not!valid!base64',
        base64.encode(const <int>[0xFF, 0xFE]),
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

  group('CustomCodeAssetTarget, DataAssetTarget, and InstallCodeAssets', () {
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

    Future<void> runHooksPipeline(Environment env, FlutterNativeAssetsBuildRunner runner) async {
      await BuildHooks(buildRunner: runner).build(env);
      await LinkHooks(buildRunner: runner).build(env);
      await const InstallCodeAssets().build(env);
    }

    test('forwards LinkModePreference and WindowsCCompilerConfig into CodeConfig and rejects non-Windows windows config', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();

      Future<CodeConfig> captureCodeConfig(
        ExtensionNativeAssetsConfig config, {
        FlutterNativeAssetsBuildRunner Function(
          FakeFlutterNativeAssetsBuilderResult Function(BuildInput) onBuild,
        )?
        runnerFactory,
      }) async {
        final captured = <CodeConfig>[];
        FakeFlutterNativeAssetsBuilderResult onBuild(BuildInput input) {
          captured.add(input.config.code);
          return const FakeFlutterNativeAssetsBuilderResult();
        }

        final FlutterNativeAssetsBuildRunner runner = runnerFactory != null
            ? runnerFactory(onBuild)
            : FakeFlutterNativeAssetsBuildRunner(
                packagesWithNativeAssetsResult: const <String>['my_pkg'],
                onBuild: onBuild,
              );
        final Environment env = createEnvironment(
          fileSystem: fileSystem,
          logger: logger,
          defines: <String, String>{
            kBuildMode: 'debug',
            kExtensionNativeAssetsConfigs: encodeExtensionNativeAssetsConfigs(
              <ExtensionNativeAssetsConfig>[config],
            ),
          },
        );
        await BuildHooks(buildRunner: runner).build(env);
        return captured.single;
      }

      const expectedPreferences = <ExtensionLinkModePreference, LinkModePreference>{
        ExtensionLinkModePreference.dynamic: LinkModePreference.dynamic,
        ExtensionLinkModePreference.static: LinkModePreference.static,
        ExtensionLinkModePreference.preferDynamic: LinkModePreference.preferDynamic,
        ExtensionLinkModePreference.preferStatic: LinkModePreference.preferStatic,
      };
      for (final MapEntry(:ExtensionLinkModePreference key, :LinkModePreference value)
          in expectedPreferences.entries) {
        final CodeConfig code = await captureCodeConfig(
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
        );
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

      // Windows target with CCompilerConfig omitting `windows` initializes WindowsCCompilerConfig.
      final CodeConfig defaultWinCode = await captureCodeConfig(
        ExtensionNativeAssetsConfig(
          targetArchitecture: 'x64',
          targetOs: 'windows',
          cCompilerConfig: ExtensionCCompilerConfig(
            ar: Uri.parse('file:///C:/VS/lib.exe'),
            cc: Uri.parse('file:///C:/VS/cl.exe'),
            ld: Uri.parse('file:///C:/VS/link.exe'),
          ),
        ),
      );
      expect(defaultWinCode.cCompiler?.windows.developerCommandPrompt, isNull);

      // Non-Windows target with `windows` compiler config is rejected with ToolExit.
      await expectLater(
        () => captureCodeConfig(
          ExtensionNativeAssetsConfig(
            targetArchitecture: 'arm64',
            targetOs: 'linux',
            cCompilerConfig: ExtensionCCompilerConfig(
              ar: Uri.parse('file:///usr/bin/ar'),
              cc: Uri.parse('file:///usr/bin/clang'),
              ld: Uri.parse('file:///usr/bin/ld'),
              windows: const ExtensionWindowsCCompilerConfig(),
            ),
          ),
        ),
        throwsToolExit(message: 'only supported when targetOs is "windows"'),
      );

      // FakeFlutterNativeAssetsBuildRunner preserves null cCompilerConfig on CustomCodeAssetTarget.
      final CodeConfig nullCompilerCode = await captureCodeConfig(
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
        runnerFactory: (FakeFlutterNativeAssetsBuilderResult Function(BuildInput) onBuild) =>
            _DefaultCompilerBuildRunner(
              defaultCompiler: CCompilerConfig(
                archiver: Uri.parse('file:///usr/bin/ar'),
                compiler: Uri.parse('file:///usr/bin/clang'),
                linker: Uri.parse('file:///usr/bin/ld'),
              ),
              packagesWithNativeAssetsResult: const <String>['my_pkg'],
              onBuild: onBuild,
            ),
      );
      expect(nullCompilerCode.cCompiler, isNull);
    });

    test('falls back to DataAssetTarget when config list is empty, code assets are disabled, or DevFS omits code assets', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final File dataFile = fileSystem.file('/tmp/data.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('hello');

      FakeFlutterNativeAssetsBuildRunner createDataOnlyRunner() =>
          FakeFlutterNativeAssetsBuildRunner(
            packagesWithNativeAssetsResult: const <String>['data_pkg'],
            onBuild: (BuildInput input) {
              expect(input.config.buildCodeAssets, isFalse);
              expect(input.config.buildDataAssets, isTrue);
              return FakeFlutterNativeAssetsBuilderResult.fromAssets(
                dataAssets: <DataAsset>[
                  DataAsset(package: 'data_pkg', name: 'assets/data.txt', file: dataFile.uri),
                ],
              );
            },
          );

      // 1. Empty config list with custom extension build target.
      final FakeFlutterNativeAssetsBuildRunner emptyConfigRunner = createDataOnlyRunner();
      final Environment emptyConfigEnv = createEnvironment(
        fileSystem: fileSystem,
        logger: logger,
        defines: <String, String>{
          kBuildMode: 'debug',
          kTargetPlatform: 'custom-data-only',
          kExtensionBuildTarget: 'custom-data-only',
        },
      );
      await runHooksPipeline(emptyConfigEnv, emptyConfigRunner);

      expect(emptyConfigRunner.buildInvocations, 1);
      final DartHooksResult loadedResult = await LinkHooks.loadHookResult(emptyConfigEnv);
      expect(loadedResult.codeAssets, isEmpty);
      expect(loadedResult.dataAssets, hasLength(1));
      final File manifestFile = emptyConfigEnv.buildDir.childFile(
        InstallCodeAssets.nativeAssetsFilename,
      );
      expect(manifestFile, exists);
      expect(
        emptyConfigEnv.buildDir
            .childDirectory('flutter_assets')
            .childFile('NativeAssetsManifest.json'),
        isNot(exists),
      );
      expect(json.decode(manifestFile.readAsStringSync()), const <String, Object?>{
        'format-version': <int>[1, 0, 0],
        'native-assets': <String, Object?>{},
      });

      // 2. Multi-ABI configs with isNativeAssetsEnabled: false run once with DataAssetTarget
      // and create no empty native_assets/<os>/<arch>/ directories.
      final FakeFlutterNativeAssetsBuildRunner dataOnlyRunner = createDataOnlyRunner();
      final Environment dataOnlyEnv = createEnvironment(
        fileSystem: fileSystem,
        logger: logger,
        featureFlags: TestFeatureFlags(
          isDartDataAssetsEnabled: true,
          isToolExtensionsEnabled: true,
        ),
        defines: <String, String>{
          kBuildMode: 'release',
          kExtensionNativeAssetsConfigs: encodeExtensionNativeAssetsConfigs(
            <ExtensionNativeAssetsConfig>[
              ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
              ExtensionNativeAssetsConfig(targetArchitecture: 'x64', targetOs: 'linux'),
            ],
          ),
        },
      );
      await runHooksPipeline(dataOnlyEnv, dataOnlyRunner);
      expect(dataOnlyRunner.buildInvocations, 1);
      expect(dataOnlyRunner.linkInvocations, 1);
      expect(dataOnlyEnv.outputDir.childDirectory('native_assets'), isNot(exists));

      // 3. TargetPlatform.unsupported with data-assets-only (e.g. DevFS buildCodeAssets: null).
      final List<AssetBuildTarget> devfsTargets = AssetBuildTarget.targetsFor(
        targetPlatform: TargetPlatform.unsupported,
        buildMode: .debug,
        environmentDefines: const <String, String>{},
        fileSystem: fileSystem,
        supportedAssetTypes: const <SupportedAssetTypes>[SupportedAssetTypes.dataAssets],
        buildDirectory: null,
        androidSdkProvider: null,
        visualStudio: null,
      );
      expect(devfsTargets, hasLength(1));
      expect(devfsTargets.single, isA<DataAssetTarget>());
    });

    test('stages StaticLinking archives into native_assets/<os>/<arch>/, tracks depfiles, and omits them from manifest', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Environment env = createEnvironment(
        fileSystem: fileSystem,
        logger: logger,
        defines: <String, String>{
          kBuildMode: 'release',
          // Omit kTargetPlatform to also exercise direct -dExtensionNativeAssetsConfigs.
          kExtensionNativeAssetsConfigs: encodeExtensionNativeAssetsConfigs(
            <ExtensionNativeAssetsConfig>[
              ExtensionNativeAssetsConfig(
                targetArchitecture: 'arm64',
                targetOs: 'linux',
                linkModePreference: .preferStatic,
              ),
            ],
          ),
        },
      );
      final File staticArchive = env.projectDir.childFile('libstatic.a')
        ..writeAsStringSync('static-archive-bytes');
      final File dynamicLib = env.projectDir.childFile('libdyn.so')
        ..writeAsStringSync('dynamic-lib-bytes');

      final runner = FakeFlutterNativeAssetsBuildRunner(
        packagesWithNativeAssetsResult: const <String>['my_pkg'],
        onBuild: (BuildInput input) {
          expect(input.config.code.linkModePreference, LinkModePreference.preferStatic);
          return FakeFlutterNativeAssetsBuilderResult.fromAssets(
            codeAssets: <CodeAsset>[
              CodeAsset(
                package: 'my_pkg',
                name: 'static_lib.dart',
                linkMode: StaticLinking(),
                file: staticArchive.uri,
              ),
              CodeAsset(
                package: 'my_pkg',
                name: 'dyn_lib.dart',
                linkMode: DynamicLoadingBundled(),
                file: dynamicLib.uri,
              ),
            ],
          );
        },
      );

      await runHooksPipeline(env, runner);

      final Directory abiDir = env.outputDir
          .childDirectory('native_assets')
          .childDirectory('linux')
          .childDirectory('arm64');
      final File stagedArchive = abiDir.childFile('libstatic.a');
      final File stagedDyn = abiDir.childFile('libdyn.so');
      expect(stagedArchive, exists);
      expect(stagedArchive.readAsStringSync(), 'static-archive-bytes');
      expect(stagedDyn, exists);

      final File manifestFile = env.buildDir.childFile(InstallCodeAssets.nativeAssetsFilename);
      final manifest = json.decode(manifestFile.readAsStringSync()) as Map<String, Object?>;
      expect(manifest['native-assets'], <String, Object?>{
        'linux_arm64': <String, Object?>{
          'package:my_pkg/dyn_lib.dart': <String>['absolute', 'libdyn.so'],
        },
      });

      final DartHooksResult loaded = await LinkHooks.loadHookResult(env);
      expect(loaded.filesToBeBundled, containsAll(<Uri>[staticArchive.uri, dynamicLib.uri]));

      final Depfile buildDepfile = env.depFileService.parse(
        env.buildDir.childFile(BuildHooks.depFilename),
      );
      expect(buildDepfile.outputs.map((File f) => f.path), contains(staticArchive.path));

      final Depfile installDepfile = env.depFileService.parse(
        env.buildDir.childFile(InstallCodeAssets.depFilename),
      );
      expect(
        installDepfile.inputs.map((File f) => f.path),
        unorderedEquals(<String>[staticArchive.path, dynamicLib.path]),
      );
      expect(
        installDepfile.outputs.map((File f) => f.path),
        unorderedEquals(<String>[manifestFile.path, stagedArchive.path, stagedDyn.path]),
      );
    });

    for (final style in const <FileSystemStyle>[FileSystemStyle.posix, FileSystemStyle.windows]) {
      final styleLabel = style == FileSystemStyle.windows ? 'windows' : 'posix';
      test(
        'stages single-ABI and multi-ABI code assets and formats cross-compile system paths on $styleLabel',
        () async {
          final fileSystem = MemoryFileSystem.test(style: style);
          final logger = BufferLogger.test();
          final Environment env = createEnvironment(
            fileSystem: fileSystem,
            logger: logger,
            defines: <String, String>{
              kBuildMode: 'release',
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

          // Seed stale file in one ABI subdir to confirm per-ABI cleanup preserves sibling ABIs.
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
                  if (arch == Architecture.arm64)
                    CodeAsset(
                      package: 'my_pkg',
                      name: 'sys.dart',
                      linkMode: DynamicLoadingSystem(Uri.parse('file:///usr/lib/libsqlite3.so')),
                    ),
                ],
              );
            },
          );

          await runHooksPipeline(env, runner);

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
          expect(
            env.buildDir.childDirectory('flutter_assets').childFile('NativeAssetsManifest.json'),
            isNot(exists),
          );
          final manifest = json.decode(manifestFile.readAsStringSync()) as Map<String, Object?>;
          expect(manifest['native-assets'], <String, Object?>{
            'linux_arm64': <String, Object?>{
              'package:my_pkg/foo.dart': <String>['absolute', 'libfoo.so'],
              // Always POSIX forward slashes for Linux target even on Windows FileSystemStyle.
              'package:my_pkg/sys.dart': <String>['system', '/usr/lib/libsqlite3.so'],
            },
            'linux_x64': <String, Object?>{
              'package:my_pkg/foo.dart': <String>['absolute', 'libfoo.so'],
            },
          });

          final Depfile depfile = env.depFileService.parse(
            env.buildDir.childFile(InstallCodeAssets.depFilename),
          );
          expect(
            depfile.outputs.map((File f) => f.path),
            unorderedEquals(<String>[manifestFile.path, stagedArm64.path, stagedX64.path]),
          );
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
        expect(
          targetLocationForCodeAsset(
            linuxAsset,
            (_) => throw StateError('unexpected bundled callback'),
          ).runtimePath,
          const NativeAssetSystemPath('/usr/lib/libfoo.so'),
        );

        final windowsAsset = FlutterCodeAsset(
          codeAsset: CodeAsset(
            package: 'pkg',
            name: 'win_sys.dart',
            linkMode: DynamicLoadingSystem(Uri.parse('file:///C:/Windows/System32/foo.dll')),
          ),
          os: OS.windows,
          architecture: Architecture.x64,
        );
        expect(
          targetLocationForCodeAsset(
            windowsAsset,
            (_) => throw StateError('unexpected bundled callback'),
          ).runtimePath,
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
      Future<Environment?> Function(List<String> args) runAssemble,
      _TrackingExtensionManager extensionManager,
      StreamIterator<Object?> events,
    })
    createHarness({bool isNativeAssetsEnabled = true, bool isToolExtensionsEnabled = true}) {
      final (
        :ExtensionBuildManager buildManager,
        :_TrackingExtensionManager extensionManager,
        :StreamIterator<Object?> events,
        :FeatureFlags featureFlags,
      ) = _createBuildManager(
        logger: logger,
        isNativeAssetsEnabled: isNativeAssetsEnabled,
        isToolExtensionsEnabled: isToolExtensionsEnabled,
      );

      final cache = FakeCache(fileSystem: fileSystem, flutterRoot: '/flutter');
      Future<Environment?> runAssemble(List<String> args) async {
        Environment? capturedEnv;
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
        await createTestCommandRunner(command).run(<String>['assemble', ...args]);
        return capturedEnv;
      }

      return (runAssemble: runAssemble, extensionManager: extensionManager, events: events);
    }

    test('BuiltInTargets.installCodeAssets matches InstallCodeAssets.name', () {
      expect(BuiltInTargets.installCodeAssets, equals(const InstallCodeAssets().name));
    });

    test('preserves comma-separated -d defines and round-trips base64 ExtensionNativeAssetsConfigs via CLI -d', () async {
      final (
        :Future<Environment?> Function(List<String>) runAssemble,
        extensionManager: _,
        events: _,
      ) = createHarness();

      final expectedConfigs = <ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
        ExtensionNativeAssetsConfig(
          targetArchitecture: 'x64',
          targetOs: 'linux',
          linkModePreference: .preferStatic,
        ),
      ];
      final String encodedConfigs = encodeExtensionNativeAssetsConfigs(expectedConfigs);

      final Environment? env = await runAssemble(<String>[
        '--output=/project/build/cli_defines',
        '-dA=1,B=2',
        '-dTargetPlatform=custom-multi',
        '-d$kExtensionNativeAssetsConfigs=$encodedConfigs',
        '-dBuildMode=debug',
        BuiltInTargets.installCodeAssets,
      ]);

      final Map<String, String> defines = env!.defines;
      expect(defines['A'], '1');
      expect(defines['B'], '2');
      expect(parseExtensionNativeAssetsConfigs(defines), expectedConfigs);
    });

    test('skips resolveNativeAssetsConfig when target DAG has no hook targets, define is explicit, or native assets are disabled', () async {
      final (
        :Future<Environment?> Function(List<String>) runAssemble,
        :_TrackingExtensionManager extensionManager,
        :StreamIterator<Object?> events,
      ) = createHarness();

      final Environment? kernelEnv = await runAssemble(<String>[
        '--output=/project/build/kernel_only',
        '-d$kExtensionBuildTarget=custom-multi',
        '-dBuildMode=debug',
        'kernel_snapshot_program',
      ]);
      expect(kernelEnv!.defines[kTargetPlatform], 'custom-multi');
      expect(kernelEnv.defines.containsKey(kExtensionNativeAssetsConfigs), isFalse);

      final Environment? leafEnv = await runAssemble(<String>[
        '--output=/project/build/leaf_only',
        '-d$kExtensionBuildTarget=custom-multi',
        '-dBuildMode=debug',
        'custom-leaf-assemble',
      ]);
      expect(leafEnv!.defines.containsKey(kExtensionNativeAssetsConfigs), isFalse);

      final String explicitConfigs = encodeExtensionNativeAssetsConfigs(
        <ExtensionNativeAssetsConfig>[
          ExtensionNativeAssetsConfig(targetArchitecture: 'x64', targetOs: 'fuchsia'),
        ],
      );
      final Environment? explicitEnv = await runAssemble(<String>[
        '--output=/project/build/explicit_define',
        '-d$kExtensionBuildTarget=custom-multi',
        '-d$kExtensionNativeAssetsConfigs=$explicitConfigs',
        '-dBuildMode=debug',
        BuiltInTargets.installCodeAssets,
      ]);
      expect(explicitEnv!.defines[kExtensionNativeAssetsConfigs], explicitConfigs);

      await extensionManager.dispose();
      expect(await events.moveNext(), isTrue);
      expect(events.current, _shutdownEvent);

      // Disabled native assets feature flag skips RPC even for install_code_assets.
      final (
        runAssemble: Future<Environment?> Function(List<String>) runDisabledAssemble,
        extensionManager: _TrackingExtensionManager disabledNativeAssetsExtManager,
        events: StreamIterator<Object?> disabledEvents,
      ) = createHarness(
        isNativeAssetsEnabled: false,
      );
      final Environment? disabledEnv = await runDisabledAssemble(<String>[
        '--output=/project/build/no_native_assets',
        '-d$kExtensionBuildTarget=custom-multi',
        '-dBuildMode=debug',
        BuiltInTargets.installCodeAssets,
      ]);
      expect(disabledEnv!.defines.containsKey(kExtensionNativeAssetsConfigs), isFalse);
      await disabledNativeAssetsExtManager.dispose();
      expect(await disabledEvents.moveNext(), isTrue);
      expect(disabledEvents.current, _shutdownEvent);
    });

    test('invokes resolveNativeAssetsConfig with absolute mainPath, targetPlatform override, blank define handling, and dependent ExtensionTarget', () async {
      final (
        :Future<Environment?> Function(List<String>) runAssemble,
        :_TrackingExtensionManager extensionManager,
        :StreamIterator<Object?> events,
      ) = createHarness();

      // 1. Direct install_code_assets with relative TargetFile and blank ExtensionNativeAssetsConfigs.
      final Environment? firstEnv = await runAssemble(<String>[
        '--output=/project/build/actual_cli_output',
        '-d$kExtensionBuildTarget=custom-multi',
        '-d$kExtensionNativeAssetsConfigs=',
        '-dBuildMode=release',
        '-dTargetFile=lib/custom_main.dart',
        BuiltInTargets.installCodeAssets,
      ]);

      expect(await events.moveNext(), isTrue);
      final firstContext = ExtensionBuildContext.fromJson(events.current! as Map<String, Object?>);
      expect(firstContext.outputDir, Uri.parse('file:///project/build/actual_cli_output/'));
      expect(firstContext.buildMode, BuildMode.release);
      expect(firstContext.mainPath, '/project/lib/custom_main.dart');
      expect(firstContext.plugins, isEmpty);
      expect(firstContext.targetPlatform, 'custom-multi');
      expect(firstContext.resolvedArtifacts.containsKey('icuData'), isTrue);

      final List<ExtensionNativeAssetsConfig> decoded = parseExtensionNativeAssetsConfigs(
        firstEnv!.defines,
      );
      expect(decoded, hasLength(2));
      expect(decoded[0].targetArchitecture, 'arm64');
      expect(decoded[1].targetArchitecture, 'x64');

      // 2. -dTargetPlatform override is forwarded to resolveExtensionBuildTargetArtifacts and context.
      await runAssemble(<String>[
        '--output=/project/build/override_platform',
        '-d$kExtensionBuildTarget=custom-linux-artifact',
        '-dTargetPlatform=linux-arm64',
        '-dBuildMode=release',
        BuiltInTargets.installCodeAssets,
      ]);
      expect(await events.moveNext(), isTrue);
      final overrideContext = ExtensionBuildContext.fromJson(
        events.current! as Map<String, Object?>,
      );
      expect(overrideContext.targetPlatform, 'linux-arm64');
      expect(overrideContext.resolvedArtifacts['genSnapshot'], contains('linux_arm64'));

      // 3. Platform-agnostic BuildTarget (empty targetPlatforms) resolves without TargetPlatform.
      final Environment? platformlessEnv = await runAssemble(<String>[
        '--output=/project/build/platformless',
        '-d$kExtensionBuildTarget=custom-platformless',
        '-dBuildMode=debug',
        BuiltInTargets.installCodeAssets,
      ]);
      expect(await events.moveNext(), isTrue);
      final platformlessContext = ExtensionBuildContext.fromJson(
        events.current! as Map<String, Object?>,
      );
      expect(platformlessContext.targetPlatform, isNull);
      expect(platformlessEnv!.defines.containsKey(kTargetPlatform), isFalse);
      expect(parseExtensionNativeAssetsConfigs(platformlessEnv.defines), hasLength(1));

      // 4. Custom ExtensionTarget depending on BuiltInTargets.installCodeAssets triggers resolution.
      final Environment? depEnv = await runAssemble(<String>[
        '--output=/project/build/via_ext_target',
        '-d$kExtensionBuildTarget=custom-multi',
        '-dBuildMode=debug',
        'custom-hooks-assemble',
      ]);
      expect(await events.moveNext(), isTrue);
      final depContext = ExtensionBuildContext.fromJson(events.current! as Map<String, Object?>);
      expect(depContext.outputDir, Uri.parse('file:///project/build/via_ext_target/'));
      expect(parseExtensionNativeAssetsConfigs(depEnv!.defines), hasLength(2));

      await extensionManager.dispose();
      expect(await events.moveNext(), isTrue);
      expect(events.current, _shutdownEvent);
    });

    test('rejects ExtensionNativeAssetsConfigs when tool extensions are disabled', () async {
      final (
        :Future<Environment?> Function(List<String>) runAssemble,
        :_TrackingExtensionManager extensionManager,
        events: _,
      ) = createHarness(
        isToolExtensionsEnabled: false,
      );

      final String encoded = encodeExtensionNativeAssetsConfigs(<ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
      ]);
      await expectLater(
        () => runAssemble(<String>[
          '--output=/project/build/disabled',
          '-dTargetPlatform=custom-arm64',
          '-d$kExtensionNativeAssetsConfigs=$encoded',
          '-dBuildMode=debug',
          BuiltInTargets.installCodeAssets,
        ]),
        throwsToolExit(message: 'require the tool extensions feature to be enabled'),
      );
      expect(extensionManager.ensureInitializedCalls, 0);
    });
  });
}
