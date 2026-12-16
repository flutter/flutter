// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/experimental/project_extension_finder.dart';
import 'package:flutter_tools/src/experimental/templates.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';
import 'package:flutter_tools_extension_linux_prototype/src/template.dart';
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';

ExtensionEntryPoint _templateEntryPoint(String name, TemplateService Function() createService) {
  return (SendPort sendPort) {
    unawaited(
      ToolExtensionEntryPoint.run(
        sendPort,
        <ToolExtensionService>[createService()],
        extensionName: name,
        supportedPlatforms: const <String>{'linux'},
      ),
    );
  };
}

final class _DuplicateLinuxTemplateService extends TemplateService {
  @override
  Set<String> supportedPlatforms(ExtensionTemplateType templateType) => switch (templateType) {
    .app => const <String>{LinuxTemplateService.customLinuxPlatformName},
    _ => const <String>{},
  };
}

final class _ConflictingPluginLinuxTemplateService extends TemplateService {
  @override
  Set<String> supportedPlatforms(ExtensionTemplateType templateType) => switch (templateType) {
    .plugin => const <String>{LinuxTemplateService.customLinuxPlatformName},
    _ => const <String>{},
  };

  @override
  Future<Map<String, Object?>> generatePlatformTemplateParameters({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async {
    return <String, Object?>{...toolParameters, 'fromConflictingPluginExtension': true};
  }
}

final class _BuiltInCollisionTemplateService extends TemplateService {
  @override
  Set<String> supportedPlatforms(ExtensionTemplateType templateType) => switch (templateType) {
    .app => const <String>{
      'linux',
      'LINUX',
      'MyOS',
      'a/b',
      '..',
      'x,y',
      '--help',
      '   ',
      ' padded_os ',
      'valid_custom',
    },
    _ => const <String>{},
  };

  @override
  Future<ExtensionPlatformTemplate?> resolvePlatformTemplate({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async => switch ((platform, templateType)) {
    ('valid_custom', .app) => ExtensionPlatformTemplate(
      templateUri: Uri.parse('package:builtin_collision_ext/templates/app'),
    ),
    _ => null,
  };
}

final class _MultiVariantTemplateService extends TemplateService {
  static const platformName = 'custom_os';

  @override
  Set<String> supportedPlatforms(ExtensionTemplateType templateType) => const <String>{
    platformName,
  };

  @override
  Future<ExtensionPlatformTemplate?> resolvePlatformTemplate({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async {
    if (platform != platformName) {
      return null;
    }
    final String variant = toolParameters['variant'] as String? ?? 'default';
    return ExtensionPlatformTemplate(
      templateUri: Uri.parse('package:multi_variant_ext/templates/${templateType.name}/$variant'),
    );
  }

  @override
  Future<Map<String, Object?>> generatePlatformTemplateParameters({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async {
    return <String, Object?>{
      ...toolParameters,
      'combinedExtension': true,
      'templateType': templateType.name,
    };
  }
}

final class _FailingTemplateService extends TemplateService {
  static const domainErrorPlatform = 'domain_error_os';
  static const crashPlatform = 'crash_os';

  @override
  Set<String> supportedPlatforms(ExtensionTemplateType templateType) => switch (templateType) {
    .app => const <String>{domainErrorPlatform, crashPlatform},
    _ => const <String>{},
  };

  @override
  Future<ExtensionPlatformTemplate?> resolvePlatformTemplate({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async {
    if (platform == domainErrorPlatform) {
      throw const ToolExtensionException('Template resolution failed.');
    }
    throw StateError('Unexpected crash during template resolution.');
  }

  @override
  Future<Map<String, Object?>> generatePlatformTemplateParameters({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async {
    if (platform == domainErrorPlatform) {
      throw const ToolExtensionException('Template parameter generation failed.');
    }
    throw StateError('Unexpected crash during parameter generation.');
  }
}

final class _FakeTemplateConnection extends Fake implements ExtensionConnection {
  _FakeTemplateConnection({required this.extensionName, required this.onSendRequest});

  @override
  final String extensionName;

  final Future<Object?> Function(String method, Object? params) onSendRequest;

  @override
  ToolExtensionCapabilities get capabilities =>
      const ToolExtensionCapabilities(services: <String>[TemplateService.serviceNamespace]);

  @override
  Future<Object?> sendRequest(
    String method, {
    Object? params,
    Duration? timeout = const Duration(seconds: 5),
  }) => onSendRequest(method, params);
}

final class _FakeExtensionManager extends Fake implements ExtensionManager {
  _FakeExtensionManager({required this.connections});

  @override
  final List<ExtensionConnection> connections;

  @override
  int get connectionGeneration => 0;

  @override
  Future<void> ensureInitialized({
    bool includeWorkspaceMembers = false,
    Set<String>? requiredServices,
    Directory? startDir,
  }) async {}
}

void main() {
  group('ExtensionTemplateManager', () {
    late MemoryFileSystem fs;
    late BufferLogger logger;

    setUp(() {
      fs = MemoryFileSystem.test();
      logger = BufferLogger.test();
    });

    Future<(ExtensionManager, ExtensionTemplateManager)> createManagers({
      required List<ExtensionEntryPoint> entryPoints,
    }) async {
      final manager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(logger: logger),
      );
      addTearDown(manager.dispose);
      await manager.initialize(entryPoints: entryPoints);
      final templateManager = ExtensionTemplateManager(
        extensionManager: manager,
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        fileSystem: fs,
        flutterRoot: '/flutter',
        logger: logger,
      );
      return (manager, templateManager);
    }

    test(
      'returns empty results without initializing extensions when feature flag is disabled',
      () async {
        final manager = ExtensionManager(
          entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          toolContext: FakeToolContext(logger: logger),
        );
        addTearDown(manager.dispose);
        final templateManager = ExtensionTemplateManager(
          extensionManager: manager,
          featureFlags: TestFeatureFlags(),
          fileSystem: fs,
          flutterRoot: '/flutter',
          logger: logger,
        );

        for (final ExtensionTemplateType type in ExtensionTemplateType.values) {
          expect(await templateManager.getSupportedPlatforms(type), isEmpty);
          expect(templateManager.cachedPlatforms(type), isEmpty);
        }

        expect(
          await templateManager.resolvePlatformTemplate(
            platform: LinuxTemplateService.customLinuxPlatformName,
            templateType: .app,
            toolParameters: const <String, Object?>{},
          ),
          isNull,
        );

        const defaultParams = <String, Object?>{'projectName': 'my_app'};
        expect(
          await templateManager.generatePlatformTemplateParameters(
            platform: LinuxTemplateService.customLinuxPlatformName,
            templateType: .app,
            toolParameters: defaultParams,
          ),
          equals(defaultParams),
        );
        expect(manager.isInitialized, isFalse);
      },
    );

    test(
      'queries supported platforms, caches results, and resolves platform templates over RPC',
      () async {
        final (_, ExtensionTemplateManager templateManager) = await createManagers(
          entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        );

        final Set<String> appPlatforms = await templateManager.getSupportedPlatforms(.app);
        expect(appPlatforms, equals(const <String>{LinuxTemplateService.customLinuxPlatformName}));
        expect(templateManager.cachedPlatforms(.app), same(appPlatforms));
        expect(await templateManager.getSupportedPlatforms(.plugin), isEmpty);
        expect(await templateManager.getSupportedPlatforms(.ffiPlugin), isEmpty);

        final ExtensionPlatformTemplate? resolved = await templateManager.resolvePlatformTemplate(
          platform: LinuxTemplateService.customLinuxPlatformName,
          templateType: .app,
          toolParameters: const <String, Object?>{'projectName': 'my_app'},
        );
        expect(
          resolved,
          equals(
            ExtensionPlatformTemplate(templateUri: LinuxTemplateService.customLinuxTemplateUri),
          ),
        );

        expect(
          await templateManager.resolvePlatformTemplate(
            platform: LinuxTemplateService.customLinuxPlatformName,
            templateType: .plugin,
            toolParameters: const <String, Object?>{},
          ),
          isNull,
        );
        expect(
          await templateManager.resolvePlatformTemplate(
            platform: 'unknown_platform',
            templateType: .app,
            toolParameters: const <String, Object?>{},
          ),
          isNull,
        );
      },
    );

    test('generatePlatformTemplateParameters delegates over RPC and augments parameters', () async {
      final (_, ExtensionTemplateManager templateManager) = await createManagers(
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
      );

      const inputParams = <String, Object?>{
        'projectName': 'sample_linux_app',
        'org': 'com.example',
      };
      final Map<String, Object?> result = await templateManager.generatePlatformTemplateParameters(
        platform: LinuxTemplateService.customLinuxPlatformName,
        templateType: .app,
        toolParameters: inputParams,
      );

      expect(result['projectName'], 'sample_linux_app');
      expect(result['org'], 'com.example');
      expect(result['customLinux'], isTrue);

      expect(
        await templateManager.generatePlatformTemplateParameters(
          platform: LinuxTemplateService.customLinuxPlatformName,
          templateType: .plugin,
          toolParameters: inputParams,
        ),
        equals(inputParams),
      );
      expect(
        await templateManager.generatePlatformTemplateParameters(
          platform: 'unknown_platform',
          templateType: .app,
          toolParameters: inputParams,
        ),
        equals(inputParams),
      );
    });

    test(
      'rejects built-in platform collisions and invalid platform names with a warning',
      () async {
        final (_, ExtensionTemplateManager templateManager) = await createManagers(
          entryPoints: <ExtensionEntryPoint>[
            _templateEntryPoint('builtin_collision_ext', _BuiltInCollisionTemplateService.new),
          ],
        );

        final Set<String> appPlatforms = await templateManager.getSupportedPlatforms(.app);
        expect(appPlatforms, equals(const <String>{'valid_custom'}));
        expect(
          logger.warningText,
          contains(
            'Extension "builtin_collision_ext" attempted to register app platform template '
            '"linux", which conflicts with a built-in Flutter platform.',
          ),
        );
        for (final invalid in const <String>[
          'LINUX',
          'MyOS',
          'a/b',
          '..',
          'x,y',
          '--help',
          '   ',
          ' padded_os ',
        ]) {
          expect(
            logger.warningText,
            contains(
              'Extension "builtin_collision_ext" returned invalid app platform identifier '
              '"$invalid".',
            ),
          );
        }
        expect(
          await templateManager.resolvePlatformTemplate(
            platform: 'linux',
            templateType: .app,
            toolParameters: const <String, Object?>{},
          ),
          isNull,
        );
      },
    );

    test('logs warning when duplicate platform template is encountered', () async {
      final (_, ExtensionTemplateManager templateManager) = await createManagers(
        entryPoints: <ExtensionEntryPoint>[
          linuxExtensionEntryPoint,
          _templateEntryPoint('duplicate_linux_extension', _DuplicateLinuxTemplateService.new),
        ],
      );

      final Set<String> appPlatforms = await templateManager.getSupportedPlatforms(.app);
      expect(appPlatforms, equals(const <String>{LinuxTemplateService.customLinuxPlatformName}));
      expect(
        logger.warningText,
        contains(
          'Duplicate app platform template "custom_linux" provided by extension '
          '"duplicate_linux_extension" (already registered by extension '
          '"flutter_tools_extension_linux_prototype")',
        ),
      );
    });

    test('logs warning and preserves owner when second extension registers plugin template for same platform', () async {
      final (_, ExtensionTemplateManager templateManager) = await createManagers(
        entryPoints: <ExtensionEntryPoint>[
          linuxExtensionEntryPoint,
          _templateEntryPoint(
            'conflicting_plugin_linux_extension',
            _ConflictingPluginLinuxTemplateService.new,
          ),
        ],
      );

      expect(await templateManager.getSupportedPlatforms(.plugin), isEmpty);
      expect(
        logger.warningText,
        contains(
          'Conflicting plugin platform template "custom_linux" provided by extension '
          '"conflicting_plugin_linux_extension" (platform already registered by extension '
          '"flutter_tools_extension_linux_prototype")',
        ),
      );

      expect(
        await templateManager.getSupportedPlatforms(.app),
        equals(const <String>{LinuxTemplateService.customLinuxPlatformName}),
      );

      final Map<String, Object?> params = await templateManager.generatePlatformTemplateParameters(
        platform: LinuxTemplateService.customLinuxPlatformName,
        templateType: .app,
        toolParameters: const <String, Object?>{'projectName': 'my_app'},
      );
      expect(params['customLinux'], isTrue);
      expect(params.containsKey('fromConflictingPluginExtension'), isFalse);
    });

    test(
      'allows single extension to resolve multi-variant templates across template types',
      () async {
        final (_, ExtensionTemplateManager templateManager) = await createManagers(
          entryPoints: <ExtensionEntryPoint>[
            _templateEntryPoint('multi_variant_ext', _MultiVariantTemplateService.new),
          ],
        );

        for (final ExtensionTemplateType type in ExtensionTemplateType.values) {
          expect(
            await templateManager.getSupportedPlatforms(type),
            equals(const <String>{_MultiVariantTemplateService.platformName}),
          );
        }
        expect(logger.warningText, isEmpty);

        final ExtensionPlatformTemplate? serviceApp = await templateManager.resolvePlatformTemplate(
          platform: _MultiVariantTemplateService.platformName,
          templateType: .app,
          toolParameters: const <String, Object?>{'variant': 'service'},
        );
        expect(
          serviceApp?.templateUri,
          Uri.parse('package:multi_variant_ext/templates/app/service'),
        );

        final ExtensionPlatformTemplate? cppPlugin = await templateManager.resolvePlatformTemplate(
          platform: _MultiVariantTemplateService.platformName,
          templateType: .plugin,
          toolParameters: const <String, Object?>{'variant': 'cpp'},
        );
        expect(cppPlugin?.templateUri, Uri.parse('package:multi_variant_ext/templates/plugin/cpp'));

        final Map<String, Object?> params = await templateManager
            .generatePlatformTemplateParameters(
              platform: _MultiVariantTemplateService.platformName,
              templateType: .plugin,
              toolParameters: const <String, Object?>{'projectName': 'my_plugin'},
            );
        expect(params['combinedExtension'], isTrue);
        expect(params['templateType'], 'plugin');
      },
    );

    test('RPC parameter validation throws INVALID_PARAMS on invalid or missing params', () async {
      final (ExtensionManager manager, _) = await createManagers(
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
      );
      final ExtensionConnection connection = manager.connections.first;

      const invalidParamMaps = <Map<String, Object?>>[
        <String, Object?>{},
        <String, Object?>{
          TemplateService.platformParam: '',
          TemplateService.templateTypeParam: 'app',
          TemplateService.toolParametersParam: <String, Object?>{},
        },
        <String, Object?>{
          TemplateService.platformParam: 123,
          TemplateService.templateTypeParam: 'app',
          TemplateService.toolParametersParam: <String, Object?>{},
        },
        <String, Object?>{
          TemplateService.platformParam: 'custom_linux',
          TemplateService.templateTypeParam: 'unknown_type',
          TemplateService.toolParametersParam: <String, Object?>{},
        },
        <String, Object?>{
          TemplateService.platformParam: 'custom_linux',
          TemplateService.templateTypeParam: 'app',
          TemplateService.toolParametersParam: 'invalid',
        },
        <String, Object?>{
          TemplateService.platformParam: 'custom_linux',
          TemplateService.templateTypeParam: 'app',
          TemplateService.toolParametersParam: <Object?, Object?>{1: 'invalid'},
        },
      ];

      for (final method in const <String>[
        TemplateService.resolvePlatformTemplateMethod,
        TemplateService.generatePlatformTemplateParametersMethod,
      ]) {
        for (final params in invalidParamMaps) {
          await expectLater(
            connection.sendRequest(method, params: params),
            throwsA(
              isA<json_rpc.RpcException>().having(
                (json_rpc.RpcException e) => e.code,
                'code',
                equals(error_code.INVALID_PARAMS),
              ),
            ),
          );
        }
      }
    });

    test('resolveTemplateDirectory resolves package URIs correctly', () {
      final manager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(logger: logger),
      );
      final templateManager = ExtensionTemplateManager(
        extensionManager: manager,
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        fileSystem: fs,
        flutterRoot: '/flutter',
        logger: logger,
      );

      final Directory toolsDir = templateManager.resolveTemplateDirectory(
        ExtensionPlatformTemplate(templateUri: Uri.parse('package:flutter_tools/templates/app')),
      );
      expect(
        toolsDir.path,
        fs.path.join('/flutter', 'packages', 'flutter_tools', 'lib', 'templates', 'app'),
      );

      expect(
        () => templateManager.resolveTemplateDirectory(
          ExtensionPlatformTemplate(templateUri: Uri.parse('package:flutter_tools/..%2Foutside')),
        ),
        throwsArgumentError,
      );

      expect(
        () => templateManager.resolveTemplateDirectory(
          ExtensionPlatformTemplate(templateUri: LinuxTemplateService.customLinuxTemplateUri),
        ),
        throwsArgumentError,
      );

      expect(
        () => templateManager.resolveTemplateDirectory(
          ExtensionPlatformTemplate(templateUri: Uri.parse('package:unknown_pkg/templates')),
        ),
        throwsArgumentError,
      );
    });

    test(
      'ExtensionTemplateManager resolves package: template paths for discovered extensions',
      () async {
        final Directory projectDir = fs.directory('/workspace/app')..createSync(recursive: true);
        fs.currentDirectory = projectDir;

        projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: app
dev_dependencies:
  my_custom_ext:
    path: ../my_custom_ext
''');

        final Directory extDir = fs.directory('/workspace/my_custom_ext')
          ..createSync(recursive: true);
        extDir
            .childDirectory('extension')
            .childDirectory('flutter_tools')
            .childFile('extension.dart')
          ..createSync(recursive: true)
          ..writeAsStringSync('Future<void> main(List<String> args, Object? message) async {}');
        final Directory templateSourceDir =
            extDir.childDirectory('lib').childDirectory('templates').childDirectory('custom-app')
              ..createSync(recursive: true);
        templateSourceDir.childFile('.custom_info.copy.tmpl').writeAsStringSync('Verified\n');

        writePackageConfigFiles(
          directory: projectDir,
          mainLibName: 'app',
          packages: <String, String>{'my_custom_ext': '../my_custom_ext'},
          devDependencies: <String>['my_custom_ext'],
        );

        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final manager = ExtensionManager(
          extensionFinder: ProjectExtensionFinder(fileSystem: fs, logger: logger),
          featureFlags: featureFlags,
          toolContext: FakeToolContext(logger: logger),
        );
        addTearDown(manager.dispose);
        final templateManager = ExtensionTemplateManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          fileSystem: fs,
          flutterRoot: '/flutter',
          logger: logger,
        );

        await manager.discoverExtensions(startDir: projectDir);

        final Directory resolvedDir = templateManager.resolveTemplateDirectory(
          ExtensionPlatformTemplate(
            templateUri: Uri.parse('package:my_custom_ext/templates/custom-app'),
          ),
        );
        expect(resolvedDir.path, templateSourceDir.path);
        expect(resolvedDir.existsSync(), isTrue);

        expect(
          () => templateManager.resolveTemplateDirectory(
            ExtensionPlatformTemplate(templateUri: Uri.parse('package:my_custom_ext/..%2Foutside')),
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'surfaces resolvePlatformTemplate and generatePlatformTemplateParameters errors as ToolExit',
      () async {
        final (_, ExtensionTemplateManager templateManager) = await createManagers(
          entryPoints: <ExtensionEntryPoint>[
            _templateEntryPoint('failing_template_ext', _FailingTemplateService.new),
          ],
        );

        await expectLater(
          templateManager.resolvePlatformTemplate(
            platform: _FailingTemplateService.domainErrorPlatform,
            templateType: .app,
            toolParameters: const <String, Object?>{},
          ),
          throwsToolExit(message: 'Template resolution failed.'),
        );

        await expectLater(
          templateManager.resolvePlatformTemplate(
            platform: _FailingTemplateService.crashPlatform,
            templateType: .app,
            toolParameters: const <String, Object?>{},
          ),
          throwsToolExit(
            message: 'Failed to resolve platform template from extension "failing_template_ext"',
          ),
        );

        await expectLater(
          templateManager.generatePlatformTemplateParameters(
            platform: _FailingTemplateService.domainErrorPlatform,
            templateType: .app,
            toolParameters: const <String, Object?>{'projectName': 'my_app'},
          ),
          throwsToolExit(message: 'Template parameter generation failed.'),
        );

        await expectLater(
          templateManager.generatePlatformTemplateParameters(
            platform: _FailingTemplateService.crashPlatform,
            templateType: .app,
            toolParameters: const <String, Object?>{'projectName': 'my_app'},
          ),
          throwsToolExit(
            message: 'Failed to generate platform template parameters from extension "failing_template_ext"',
          ),
        );
      },
    );

    test(
      'refreshes cached platforms when ExtensionManager connectionGeneration advances',
      () async {
        final Directory projectDir = fs.directory('/workspace/app')..createSync(recursive: true);
        fs.currentDirectory = projectDir;
        projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: app
dev_dependencies:
  late_template_ext:
    path: ../late_template_ext
''');
        fs
            .directory('/workspace/late_template_ext/extension/flutter_tools')
            .childFile('extension.dart')
          ..createSync(recursive: true)
          ..writeAsStringSync('Future<void> main(List<String> args, Object? message) async {}');

        final manager = ExtensionManager(
          extensionFinder: ProjectExtensionFinder(fileSystem: fs, logger: logger),
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          toolContext: FakeToolContext(logger: logger),
          uriSpawner:
              (
                Uri entrypointUri, {
                required Logger logger,
                required Uri packageConfigUri,
                String? extensionName,
              }) => ExtensionConnection.spawn(
                linuxExtensionEntryPoint,
                extensionName: extensionName,
                logger: logger,
              ),
        );
        addTearDown(manager.dispose);
        final templateManager = ExtensionTemplateManager(
          extensionManager: manager,
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          fileSystem: fs,
          flutterRoot: '/flutter',
          logger: logger,
        );

        // Before package_config.json exists, discovery returns empty at generation 0.
        expect(await templateManager.getSupportedPlatforms(.app), isEmpty);

        // Once pub get creates package_config.json, ensureInitialized registers the extension and
        // advances connectionGeneration, invalidating the empty cache.
        writePackageConfigFiles(
          directory: projectDir,
          mainLibName: 'app',
          packages: const <String, String>{'late_template_ext': '../late_template_ext'},
          devDependencies: const <String>['late_template_ext'],
        );
        expect(
          await templateManager.getSupportedPlatforms(.app),
          equals(const <String>{LinuxTemplateService.customLinuxPlatformName}),
        );
      },
    );

    test('logs warnings for failed and malformed getSupportedPlatforms and rejects invalid RPC payloads', () async {
      final failingConnection = _FakeTemplateConnection(
        extensionName: 'failing_rpc_ext',
        onSendRequest: (String _, Object? _) async => throw StateError('rpc boom'),
      );
      final nonMapConnection = _FakeTemplateConnection(
        extensionName: 'non_map_ext',
        onSendRequest: (String _, Object? _) async => 'not_a_map',
      );
      Object? resolveResponse;
      final mixedConnection = _FakeTemplateConnection(
        extensionName: 'mixed_ext',
        onSendRequest: (String method, Object? _) async => switch (method) {
          TemplateService.getSupportedPlatformsMethod => const <String, Object?>{
            'app': <Object?>[123, 'good_os'],
            'plugin': 'not_a_list',
          },
          TemplateService.resolvePlatformTemplateMethod => resolveResponse,
          TemplateService.generatePlatformTemplateParametersMethod => 'not_a_map',
          _ => null,
        },
      );

      final templateManager = ExtensionTemplateManager(
        extensionManager: _FakeExtensionManager(
          connections: <ExtensionConnection>[failingConnection, nonMapConnection, mixedConnection],
        ),
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        fileSystem: fs,
        flutterRoot: '/flutter',
        logger: logger,
      );

      expect(await templateManager.getSupportedPlatforms(.app), const <String>{'good_os'});
      expect(
        logger.warningText,
        allOf(
          contains('Failed to get supported platforms from extension "failing_rpc_ext"'),
          contains('Extension "non_map_ext" returned malformed "template.getSupportedPlatforms"'),
          contains('Extension "mixed_ext" returned invalid app platform identifier (int).'),
          contains('Extension "mixed_ext" returned malformed "plugin" entry'),
        ),
      );

      // null return from resolvePlatformTemplate is valid and returns null.
      expect(
        await templateManager.resolvePlatformTemplate(
          platform: 'good_os',
          templateType: .app,
          toolParameters: const <String, Object?>{},
        ),
        isNull,
      );

      // Malformed non-Map and invalid descriptor map throw ToolExit.
      resolveResponse = 'bad_descriptor';
      await expectLater(
        templateManager.resolvePlatformTemplate(
          platform: 'good_os',
          templateType: .app,
          toolParameters: const <String, Object?>{},
        ),
        throwsToolExit(message: 'Invalid platform template descriptor from extension "mixed_ext"'),
      );
      resolveResponse = const <String, Object?>{
        ExtensionPlatformTemplate.templateUriKey: 'file:///bad',
      };
      await expectLater(
        templateManager.resolvePlatformTemplate(
          platform: 'good_os',
          templateType: .app,
          toolParameters: const <String, Object?>{},
        ),
        throwsToolExit(message: 'Invalid platform template descriptor from extension "mixed_ext"'),
      );

      // Malformed non-Map from generatePlatformTemplateParameters throws ToolExit.
      await expectLater(
        templateManager.generatePlatformTemplateParameters(
          platform: 'good_os',
          templateType: .app,
          toolParameters: const <String, Object?>{},
        ),
        throwsToolExit(message: 'Invalid platform template parameters from extension "mixed_ext"'),
      );
    });
  });
}
