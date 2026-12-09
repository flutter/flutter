// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/experimental/config.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fakes.dart';

final class _SecondaryConfigurationExtension extends ConfigurationExtension {
  @override
  String get title => 'Secondary Configuration Extension';

  @override
  Future<List<FeatureFlag>> getFeatureFlags() async {
    return const <FeatureFlag>[
      FeatureFlag(name: 'enable-secondary-feature', help: 'Enable secondary feature flag'),
    ];
  }

  @override
  Future<List<ConfigOption>> getConfigurations() async {
    return const <ConfigOption>[
      ConfigOption(
        name: 'secondary-config-key',
        help: 'Secondary configuration setting option',
        value: 'custom-value',
      ),
    ];
  }
}

final class _FailingConfigurationExtension extends ConfigurationExtension {
  @override
  String get title => 'Failing Configuration Extension';

  @override
  Future<List<FeatureFlag>> getFeatureFlags() async {
    throw Exception('Simulated feature flags error');
  }

  @override
  Future<List<ConfigOption>> getConfigurations() async {
    throw Exception('Simulated config options error');
  }
}

class _FakeExtensionConnection extends Fake implements ExtensionConnection {
  _FakeExtensionConnection({this.error, this.response, this.extensionName = 'fake_ext'});

  final Error? error;
  final Object? response;

  @override
  final String extensionName;

  @override
  Future<Object?> sendRequest(
    String method, {
    Object? params,
    Duration? timeout = const Duration(seconds: 5),
  }) async {
    if (error != null) {
      throw error!;
    }
    return response;
  }
}

void _secondaryExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[_SecondaryConfigurationExtension()]);
}

final class _DomainErrorConfigurationExtension extends ConfigurationExtension {
  @override
  String get title => 'Custom Config';

  @override
  Future<List<FeatureFlag>> getFeatureFlags() async {
    throw const ToolExtensionException('Config failed with actionable user error.');
  }

  @override
  Future<List<ConfigOption>> getConfigurations() async {
    throw const ToolExtensionException('Config options failed with actionable user error.');
  }
}

void _domainErrorConfigEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
    _DomainErrorConfigurationExtension(),
  ], extensionName: 'custom_config_ext');
}

final class _HostConfigQueryExtension extends ConfigurationExtension {
  @override
  String get title => 'Host Query Extension';

  @override
  Future<List<FeatureFlag>> getFeatureFlags() async {
    return const <FeatureFlag>[
      FeatureFlag(
        name: 'enable-host-query',
        help: 'Enable host query feature.',
        environmentOverride: 'FLUTTER_HOST_QUERY_FLAG',
      ),
    ];
  }

  @override
  Future<List<ConfigOption>> getConfigurations() async {
    return const <ConfigOption>[
      ConfigOption(
        name: 'host-query-sdk',
        help: 'SDK path.',
        aliases: <String>['legacy-host-query-sdk'],
        environmentOverride: 'FLUTTER_HOST_QUERY_SDK',
      ),
      ConfigOption(name: 'host-query-unset', help: 'Unset option.'),
    ];
  }

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    final Map<String, ExtensionRpcHandler> handlers = await super.initialize();
    return <String, ExtensionRpcHandler>{
      ...handlers,
      'readResolvedConfig': (Map<String, Object?> _) => getConfigurationValues(),
    };
  }
}

void _hostConfigQueryEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
    _HostConfigQueryExtension(),
  ], extensionName: 'host_query_ext');
}

void main() {
  group('ExtensionConfiguration Host Integration', () {
    test(
      'ExtensionConfiguration fetches feature flags and config options from single extension',
      () async {
        final logger = BufferLogger.test();
        final manager = ExtensionManager(
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          toolContext: FakeToolContext(logger: logger),
        );
        addTearDown(manager.dispose);
        await manager.initialize(entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint]);

        final config = ExtensionConfiguration(
          extensions: manager.configurationExtensions,
          logger: logger,
        );

        final List<ExtensionSettingsGroup> groups = await config.fetchExtensionSettings();
        expect(groups, hasLength(1));
        expect(groups.first.title, 'Linux Custom Extension Prototype');
        expect(groups.first.extensionName, 'flutter_tools_extension_linux_prototype');
        expect(
          groups.first.displayTitle,
          'Linux Custom Extension Prototype (package:flutter_tools_extension_linux_prototype)',
        );
        expect(groups.first.featureFlags.single.name, 'enable-linux-custom-prototype');
        expect(groups.first.featureFlags.single.enabledByDefault, isTrue);
        expect(groups.first.configOptions.single.name, 'linux-gtk-version');
        expect(groups.first.configOptions.single.value, '3');
      },
    );

    test(
      'ExtensionConfiguration aggregates and sorts settings lexicographically across extensions',
      () async {
        final logger = BufferLogger.test();
        final manager = ExtensionManager(
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          toolContext: FakeToolContext(logger: logger),
        );
        addTearDown(manager.dispose);
        await manager.initialize(entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint]);

        final config = ExtensionConfiguration(
          extensions: <ConfigurationExtension>[
            _SecondaryConfigurationExtension(),
            ...manager.configurationExtensions,
          ],
          logger: logger,
        );

        final List<ExtensionSettingsGroup> groups = await config.fetchExtensionSettings();
        expect(groups, hasLength(2));
        expect(groups[0].title, 'Secondary Configuration Extension');
        expect(groups[1].title, 'Linux Custom Extension Prototype');
      },
    );

    test('ExtensionConfiguration handles failing extensions gracefully without failing other extensions', () async {
      final logger = BufferLogger.test();
      final config = ExtensionConfiguration(
        extensions: <ConfigurationExtension>[
          _FailingConfigurationExtension(),
          _SecondaryConfigurationExtension(),
        ],
        logger: logger,
      );

      final List<ExtensionSettingsGroup> groups = await config.fetchExtensionSettings();
      expect(groups, hasLength(1));
      expect(groups.first.title, 'Secondary Configuration Extension');
    });

    test('ConfigurationExtensionClient warns on invalid and malformed RPC payloads', () async {
      final logger = BufferLogger.test();
      final invalidTypeClient = ConfigurationExtensionClient(
        _FakeExtensionConnection(response: 'not-a-list', extensionName: 'bad_ext'),
        logger: logger,
      );
      expect(await invalidTypeClient.getFeatureFlags(), isEmpty);
      expect(logger.warningText, contains('Extension "bad_ext" returned an invalid'));

      logger.clear();
      final malformedElementClient = ConfigurationExtensionClient(
        _FakeExtensionConnection(
          response: const <Object?>[
            <String, Object?>{'help': 'missing name'},
          ],
          extensionName: 'malformed_ext',
        ),
        logger: logger,
      );
      expect(await malformedElementClient.getConfigurations(), isEmpty);
      expect(logger.warningText, contains('Extension "malformed_ext" returned malformed'));

      final strictInvalidClient = ConfigurationExtensionClient(
        _FakeExtensionConnection(response: 'not-a-list', extensionName: 'bad_ext'),
        logger: logger,
        throwOnError: true,
      );
      await expectLater(
        strictInvalidClient.getFeatureFlags,
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Extension "bad_ext" returned an invalid'),
          ),
        ),
      );

      final strictMalformedClient = ConfigurationExtensionClient(
        _FakeExtensionConnection(
          response: const <Object?>[
            <String, Object?>{'help': 'missing name'},
          ],
          extensionName: 'malformed_ext',
        ),
        logger: logger,
        throwOnError: true,
      );
      await expectLater(
        strictMalformedClient.getConfigurations,
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Extension "malformed_ext" returned malformed'),
          ),
        ),
      );

      final strictErrorClient = ConfigurationExtensionClient(
        _FakeExtensionConnection(error: StateError('RPC crash'), extensionName: 'crashing_ext'),
        logger: logger,
        throwOnError: true,
      );
      await expectLater(
        strictErrorClient.getConfigurations,
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Failed to fetch config option(s) from extension "crashing_ext"'),
          ),
        ),
      );
    });

    test('ExtensionConfiguration logs warning with extension name and skips extension on ToolExtensionException', () async {
      final logger = BufferLogger.test();
      final manager = ExtensionManager(
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(logger: logger),
      );
      addTearDown(manager.dispose);
      await manager.initialize(
        entryPoints: <ExtensionEntryPoint>[
          _domainErrorConfigEntryPoint,
          _secondaryExtensionEntryPoint,
        ],
      );

      final config = ExtensionConfiguration(
        extensions: manager.configurationExtensions,
        logger: logger,
      );

      final List<ExtensionSettingsGroup> groups = await config.fetchExtensionSettings();
      expect(groups, hasLength(1));
      expect(groups.single.title, 'Secondary Configuration Extension');
      expect(
        logger.warningText,
        contains('Extension "custom_config_ext": Config failed with actionable user error.'),
      );
    });

    test('lookupSettingValue, setSettingValue, removeSettingValue, and inactiveSavedExtensionSettings manage nested extensions map', () {
      final fs = MemoryFileSystem.test();
      final config = Config.test(directory: fs.directory('/'));

      config.setValue('legacy-sdk', '/legacy/sdk');
      expect(
        ExtensionConfiguration.lookupSettingValue(
          config,
          'sdk-path',
          extensionName: 'ext_a',
          aliases: const <String>['legacy-sdk'],
        ),
        '/legacy/sdk',
      );

      ExtensionConfiguration.setSettingValue(
        config,
        'sdk-path',
        '/new/sdk',
        extensionName: 'ext_a',
        aliases: const <String>['legacy-sdk'],
      );
      expect(config.containsKey('legacy-sdk'), isFalse);
      expect(
        ExtensionConfiguration.lookupSettingValue(config, 'sdk-path', extensionName: 'ext_a'),
        '/new/sdk',
      );

      ExtensionConfiguration.setSettingValue(config, 'b-key', '2', extensionName: 'ext_b');
      ExtensionConfiguration.setSettingValue(config, 'a-key', '1', extensionName: 'ext_b');

      // Reserved `'extensions'` and empty aliases must never leak or wipe other
      // extensions' persisted settings.
      const reservedAliases = <String>['', ExtensionConfiguration.extensionsSettingsKey];
      expect(
        ExtensionConfiguration.lookupSettingValue(
          config,
          'unset-key',
          extensionName: 'ext_a',
          aliases: reservedAliases,
        ),
        isNull,
      );
      ExtensionConfiguration.setSettingValue(
        config,
        'other-key',
        'val',
        extensionName: 'ext_a',
        aliases: reservedAliases,
      );
      expect(
        ExtensionConfiguration.lookupSettingValue(config, 'a-key', extensionName: 'ext_b'),
        '1',
      );
      ExtensionConfiguration.removeSettingValue(
        config,
        'other-key',
        extensionName: 'ext_a',
        aliases: reservedAliases,
      );
      expect(
        ExtensionConfiguration.lookupSettingValue(config, 'a-key', extensionName: 'ext_b'),
        '1',
      );

      // Removing a key that is not stored under `ext_a` skips rewriting disk.
      fs.file('/.flutter_test').deleteSync();
      ExtensionConfiguration.removeSettingValue(config, 'missing-key', extensionName: 'ext_a');
      expect(fs.file('/.flutter_test').existsSync(), isFalse);

      final Map<String, Map<String, Object?>> inactive =
          ExtensionConfiguration.inactiveSavedExtensionSettings(
            config,
            activeExtensionNames: const <String>{'ext_a'},
          );
      expect(inactive.keys.toList(), const <String>['ext_b']);
      expect(inactive['ext_b']!.keys.toList(), const <String>['a-key', 'b-key']);

      ExtensionConfiguration.removeSettingValue(config, 'sdk-path', extensionName: 'ext_a');
      ExtensionConfiguration.removeSettingValue(config, 'a-key', extensionName: 'ext_b');
      ExtensionConfiguration.removeSettingValue(config, 'b-key', extensionName: 'ext_b');
      expect(config.containsKey(ExtensionConfiguration.extensionsSettingsKey), isFalse);
    });

    test('resolveFeatureFlagValue and resolveConfigOptionValue honor environmentOverride, persisted settings, aliases, and defaults', () {
      final fs = MemoryFileSystem.test();
      final config = Config.test(directory: fs.directory('/'));
      const flag = FeatureFlag(
        name: 'enable-custom',
        help: 'Enable custom.',
        environmentOverride: 'FLUTTER_ENABLE_CUSTOM',
      );
      const option = ConfigOption(
        name: 'custom-sdk',
        help: 'SDK path.',
        aliases: <String>['legacy-sdk'],
        environmentOverride: 'FLUTTER_CUSTOM_SDK',
        value: '/default/sdk',
      );
      bool resolveFlag([Map<String, String> env = const <String, String>{}]) =>
          ExtensionConfiguration.resolveFeatureFlagValue(
            config,
            flag,
            environment: env,
            extensionName: 'ext_a',
          );
      String? resolveOpt([Map<String, String> env = const <String, String>{}]) =>
          ExtensionConfiguration.resolveConfigOptionValue(
            config,
            option,
            environment: env,
            extensionName: 'ext_a',
          );

      expect(resolveFlag(), isFalse);
      expect(resolveOpt(), '/default/sdk');

      config.setValue('legacy-sdk', '/legacy/sdk');
      ExtensionConfiguration.setSettingValue(config, 'enable-custom', true, extensionName: 'ext_a');
      expect(resolveFlag(), isTrue);
      expect(resolveOpt(), '/legacy/sdk');

      expect(resolveFlag(const <String, String>{'FLUTTER_ENABLE_CUSTOM': 'false'}), isFalse);
      expect(resolveOpt(const <String, String>{'FLUTTER_CUSTOM_SDK': '/env/sdk'}), '/env/sdk');
    });

    test('ToolExtensionService.getConfigurationValues queries host-resolved extension settings over RPC', () async {
      final fs = MemoryFileSystem.test();
      final hostConfig = Config.test(directory: fs.directory('/'));
      hostConfig.setValue('legacy-host-query-sdk', '/legacy/sdk');
      ExtensionConfiguration.setSettingValue(
        hostConfig,
        'enable-host-query',
        true,
        extensionName: 'host_query_ext',
      );
      final logger = BufferLogger.test();
      final manager = ExtensionManager(
        entryPoints: const <ExtensionEntryPoint>[_hostConfigQueryEntryPoint],
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(
          config: hostConfig,
          logger: logger,
          platform: FakePlatform(
            environment: const <String, String>{'FLUTTER_HOST_QUERY_SDK': '/env/sdk'},
          ),
        ),
      );
      addTearDown(manager.dispose);
      await manager.ensureInitialized();

      final Object? resolved = await manager.connections.single.sendRequest(
        'config.readResolvedConfig',
      );
      expect(resolved, const <String, Object?>{
        'enable-host-query': true,
        'host-query-sdk': '/env/sdk',
      });
    });
  });
}
