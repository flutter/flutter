// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;

import '../../src/common.dart';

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
    this.configs = const <ExtensionNativeAssetsConfig>[],
    this.eventsPort,
    this.rpcErrorMessage,
    super.targetPlatforms = const <String>{},
  }) : super(description: 'Test hooks build target.');

  @override
  final String name;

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

final class _HooksTestBuildService extends BuildService {
  _HooksTestBuildService(this._eventsPort);

  final SendPort _eventsPort;

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[
    const _DefaultBuildTarget(),
    _TestHooksBuildTarget(
      name: 'custom-multi',
      outputDir: '{OUTPUT_DIR}/custom_multi',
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
      targetPlatforms: const <String>{'custom-multi', 'linux-x64', 'linux-arm64'},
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
}

ExtensionBuildContext _testBuildContext({
  BuildMode buildMode = .debug,
  String mainPath = '/project/lib/main.dart',
  Uri? outputDir,
  Map<String, String> resolvedArtifacts = const <String, String>{},
  String? targetPlatform,
}) => ExtensionBuildContext(
  buildMode: buildMode,
  flutterRoot: Uri.parse('file:///flutter/'),
  mainPath: mainPath,
  outputDir: outputDir ?? Uri.parse('file:///project/build/out/'),
  projectRoot: Uri.parse('file:///project/'),
  resolvedArtifacts: resolvedArtifacts,
  targetPlatform: targetPlatform,
  trackWidgetCreation: buildMode == .debug,
  treeShakeIcons: buildMode.isPrecompiled,
);

ExtensionEntryPoint _createEntryPoint(SendPort eventsPort) {
  return (SendPort sendPort) {
    unawaited(
      ToolExtensionEntryPoint.run(
        sendPort,
        <ToolExtensionService>[_HooksTestBuildService(eventsPort)],
        extensionName: 'custom_hooks_extension',
        supportedPlatforms: const <String>{'linux'},
      ),
    );
  };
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
        _createEntryPoint(eventsPort.sendPort),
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
}
