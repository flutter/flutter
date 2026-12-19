// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/experimental/config.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;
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
  _FakeExtensionConnection({this.onSendRequest, this.response, this.extensionName = 'fake_ext'});

  final Future<Object?> Function()? onSendRequest;
  final Object? response;

  @override
  final String extensionName;

  @override
  Future<Object?> sendRequest(
    String method, {
    Object? params,
    Duration? timeout = const Duration(seconds: 5),
  }) async {
    if (onSendRequest case final callback?) {
      return callback();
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
  Future<List<ConfigAction>> getConfigActions() async {
    return const <ConfigAction>[
      ConfigAction(
        name: 'select-host-query-action',
        help: 'Select action-only settings.',
        settingsKeys: <String>['host-query-action-key', 'host-query-action-unset'],
      ),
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

    test('ConfigurationExtensionClient throws ToolExtensionException on invalid, malformed, and failing RPC payloads', () async {
      final logger = BufferLogger.test();
      final invalidTypeClient = ConfigurationExtensionClient(
        _FakeExtensionConnection(response: 'not-a-list', extensionName: 'bad_ext'),
        logger: logger,
      );
      await expectLater(
        invalidTypeClient.getFeatureFlags,
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Extension "bad_ext" returned an invalid'),
          ),
        ),
      );

      final malformedElementClient = ConfigurationExtensionClient(
        _FakeExtensionConnection(
          response: const <Object?>[
            <String, Object?>{'help': 'missing name'},
          ],
          extensionName: 'malformed_ext',
        ),
        logger: logger,
      );
      await expectLater(
        malformedElementClient.getConfigurations,
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Extension "malformed_ext" returned malformed'),
          ),
        ),
      );

      final failingClient = ConfigurationExtensionClient(
        _FakeExtensionConnection(
          onSendRequest: () => Future<Object?>.error(StateError('RPC crash')),
          extensionName: 'crashing_ext',
        ),
        logger: logger,
      );
      await expectLater(
        failingClient.getConfigurations,
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Failed to fetch config option(s) from extension "crashing_ext"'),
          ),
        ),
      );

      // ExtensionConfiguration.fetchExtensionSettings catches and warns without failing others.
      final config = ExtensionConfiguration(
        extensions: <ConfigurationExtension>[invalidTypeClient, _SecondaryConfigurationExtension()],
        logger: logger,
      );
      final List<ExtensionSettingsGroup> groups = await config.fetchExtensionSettings();
      expect(groups, hasLength(1));
      expect(groups.single.title, 'Secondary Configuration Extension');
      expect(logger.warningText, contains('Extension "bad_ext" returned an invalid'));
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
      ExtensionConfiguration.setSettingValue(
        hostConfig,
        'host-query-action-key',
        'action-val',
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
        'host-query-action-key': 'action-val',
        'host-query-sdk': '/env/sdk',
      });
    });
  });

  final Matcher throwsInvalidParams = throwsA(
    isA<json_rpc.RpcException>().having(
      (json_rpc.RpcException e) => e.code,
      'code',
      error_code.INVALID_PARAMS,
    ),
  );

  group('ExtensionTerminalPrompter', () {
    ExtensionTerminalPrompter createPrompter(FakeStdio stdio, {BufferLogger? logger}) =>
        ExtensionTerminalPrompter(
          toolContext: FakeToolContext(
            logger: logger,
            stdio: stdio,
            terminal: AnsiTerminal(stdio: stdio, platform: FakePlatform()),
          ),
        );

    test('handlePromptForOption handles selection, default, case-insensitive quit, invalid feedback, and invalid params', () async {
      final logger = BufferLogger.test();
      final stdio = FakeStdio(stdinHasTerminal: true)
        ..simulateStdin('invalid')
        ..simulateStdin('2')
        ..simulateStdin('')
        ..simulateStdin('q')
        ..simulateStdin('Q');
      final ExtensionTerminalPrompter prompter = createPrompter(stdio, logger: logger);

      expect(
        await prompter.handlePromptForOption(const <String, Object?>{
          ToolExtensionService.promptMessageParam: 'Pick one',
          ToolExtensionService.promptOptionsParam: <String>['First', 'Second'],
          ToolExtensionService.promptDefaultChoiceIndexParam: 0,
        }),
        const <String, Object?>{ToolExtensionService.promptSelectedIndexKey: 1},
      );
      expect(logger.statusText, contains('Please enter a number between 1 and 2, or "q" to quit.'));
      expect(
        await prompter.handlePromptForOption(const <String, Object?>{
          ToolExtensionService.promptMessageParam: 'Pick default',
          ToolExtensionService.promptOptionsParam: <String>['First', 'Second'],
          ToolExtensionService.promptDefaultChoiceIndexParam: 0,
        }),
        const <String, Object?>{ToolExtensionService.promptSelectedIndexKey: 0},
      );
      expect(
        await prompter.handlePromptForOption(const <String, Object?>{
          ToolExtensionService.promptMessageParam: 'Quit lowercase',
          ToolExtensionService.promptOptionsParam: <String>['First'],
        }),
        const <String, Object?>{ToolExtensionService.promptSelectedIndexKey: null},
      );
      expect(
        await prompter.handlePromptForOption(const <String, Object?>{
          ToolExtensionService.promptMessageParam: 'Quit uppercase',
          ToolExtensionService.promptOptionsParam: <String>['First'],
        }),
        const <String, Object?>{ToolExtensionService.promptSelectedIndexKey: null},
      );

      await expectLater(
        prompter.handlePromptForOption(const <String, Object?>{
          ToolExtensionService.promptMessageParam: 'Empty',
          ToolExtensionService.promptOptionsParam: <String>[],
        }),
        throwsInvalidParams,
      );
      await expectLater(
        prompter.handlePromptForOption(const <String, Object?>{
          ToolExtensionService.promptMessageParam: 'Bad default',
          ToolExtensionService.promptOptionsParam: <String>['Only'],
          ToolExtensionService.promptDefaultChoiceIndexParam: 2,
        }),
        throwsInvalidParams,
      );
      await expectLater(
        prompter.handlePromptForOption(const <String, Object?>{
          ToolExtensionService.promptMessageParam: 'Missing options',
        }),
        throwsInvalidParams,
      );
    });

    test(
      'handlePromptForInput handles input, default, EOF, echoMode restoration, and invalid params',
      () async {
        final echoModeHistory = <bool>[];
        final stdio = FakeStdio(stdinHasTerminal: true)
          ..stdin.echoModeCallback = echoModeHistory.add
          ..simulateStdin('secret-token')
          ..simulateStdin('');
        final Future<void> closeDone = stdio.stdin.controller.close();
        final ExtensionTerminalPrompter prompter = createPrompter(
          stdio,
          logger: BufferLogger.test(),
        );

        expect(
          await prompter.handlePromptForInput(const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'Token',
            ToolExtensionService.promptEchoParam: false,
          }),
          const <String, Object?>{ToolExtensionService.promptValueKey: 'secret-token'},
        );
        expect(echoModeHistory, const <bool>[false, true]);
        expect(stdio.stdin.echoMode, isTrue);

        expect(
          await prompter.handlePromptForInput(const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'Path',
            ToolExtensionService.promptDefaultValueParam: '/default',
          }),
          const <String, Object?>{ToolExtensionService.promptValueKey: '/default'},
        );
        expect(
          await prompter.handlePromptForInput(const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'EOF',
          }),
          const <String, Object?>{ToolExtensionService.promptValueKey: null},
        );
        await closeDone;
        await expectLater(
          prompter.handlePromptForInput(const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'Token',
            ToolExtensionService.promptEchoParam: 'not-a-bool',
          }),
          throwsInvalidParams,
        );
      },
    );

    test(
      'handlePromptForInput with echo: false fails closed when echoMode cannot be disabled',
      () async {
        final stdio = FakeStdio(stdinHasTerminal: true)
          ..simulateStdin('should-not-read')
          ..stdin.echoModeCallback = (bool _) => throw const StdinException('echoMode unsupported');
        final ExtensionTerminalPrompter prompter = createPrompter(stdio);
        await expectLater(
          prompter.handlePromptForInput(const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'Passphrase',
            ToolExtensionService.promptEchoParam: false,
          }),
          throwsA(
            isA<ToolExtensionException>().having(
              (ToolExtensionException e) => e.message,
              'message',
              contains('Cannot disable terminal echo for hidden input.'),
            ),
          ),
        );
        // Verify stdin was not consumed by the rejected hidden prompt.
        expect(
          await prompter.handlePromptForInput(const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'Visible',
          }),
          const <String, Object?>{ToolExtensionService.promptValueKey: 'should-not-read'},
        );
      },
    );

    test(
      'serializes concurrent prompt RPCs without corrupting echoMode or sharing lines',
      () async {
        final echoModeHistory = <bool>[];
        final firstEchoDisabled = Completer<void>();
        final secondEchoDisabled = Completer<void>();
        final stdio = FakeStdio(stdinHasTerminal: true)
          ..stdin.echoModeCallback = (bool mode) {
            echoModeHistory.add(mode);
            if (!mode && !firstEchoDisabled.isCompleted) {
              firstEchoDisabled.complete();
            } else if (!mode && !secondEchoDisabled.isCompleted) {
              secondEchoDisabled.complete();
            }
          };
        final ExtensionTerminalPrompter prompter = createPrompter(stdio);

        final Future<Map<String, Object?>> firstPrompt = prompter.handlePromptForInput(
          const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'Secret 1',
            ToolExtensionService.promptEchoParam: false,
          },
        );
        final Future<Map<String, Object?>> secondPrompt = prompter.handlePromptForInput(
          const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'Secret 2',
            ToolExtensionService.promptEchoParam: false,
          },
        );

        await firstEchoDisabled.future;
        expect(echoModeHistory, const <bool>[false]);

        stdio.simulateStdin('first-secret');
        expect(await firstPrompt, const <String, Object?>{
          ToolExtensionService.promptValueKey: 'first-secret',
        });

        await secondEchoDisabled.future;
        expect(echoModeHistory, const <bool>[false, true, false]);

        stdio.simulateStdin('second-secret');
        expect(await secondPrompt, const <String, Object?>{
          ToolExtensionService.promptValueKey: 'second-secret',
        });
        expect(echoModeHistory, const <bool>[false, true, false, true]);
        expect(stdio.stdin.echoMode, isTrue);
      },
    );

    test(
      'fails fast with ToolExtensionException in --machine mode or non-interactive terminal',
      () async {
        final ExtensionTerminalPrompter nonTtyPrompter = createPrompter(FakeStdio());
        await expectLater(
          nonTtyPrompter.handlePromptForInput(const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'Enter value',
          }),
          throwsA(
            isA<ToolExtensionException>().having(
              (ToolExtensionException e) => e.message,
              'message',
              contains('non-interactive terminal'),
            ),
          ),
        );

        final ExtensionTerminalPrompter machinePrompter = createPrompter(
          FakeStdio(stdinHasTerminal: true),
        )..enableMachineMode();
        await expectLater(
          machinePrompter.handlePromptForOption(const <String, Object?>{
            ToolExtensionService.promptMessageParam: 'Pick',
            ToolExtensionService.promptOptionsParam: <String>['A'],
          }),
          throwsA(
            isA<ToolExtensionException>().having(
              (ToolExtensionException e) => e.message,
              'message',
              contains('--machine'),
            ),
          ),
        );
      },
    );
  });

  group('ConfigAction Host & RPC Validation', () {
    test('runConfigAction scopes currentSettings to ConfigOptions and settingsKeys and validates returned keys', () async {
      final fs = MemoryFileSystem.test();
      final config = Config.test(directory: fs.directory('/'));
      ExtensionConfiguration.setSettingValue(config, 'enable-flag', true, extensionName: 'act');
      ExtensionConfiguration.setSettingValue(
        config,
        'undeclared-key',
        'ignored',
        extensionName: 'act',
      );
      ExtensionConfiguration.setSettingValue(config, 'sdk-dir', '/sdk', extensionName: 'act');
      ExtensionConfiguration.setSettingValue(config, 'cert-id', 'c1', extensionName: 'act');

      final ext = _TinyActionExtension();
      const option = ConfigOption(name: 'sdk-dir', help: 'SDK dir');
      const validAction = ConfigAction(
        name: 'update',
        help: 'Update',
        settingsKeys: <String>['cert-id', 'enable-flag'],
      );
      const invalidAction = ConfigAction(
        name: 'bad',
        help: 'Bad',
        settingsKeys: <String>['cert-id'],
      );
      const flagOverwriteAction = ConfigAction(
        name: 'flag-overwrite',
        help: 'Attempts to overwrite feature flag',
        settingsKeys: <String>['enable-flag'],
      );

      final group = ExtensionSettingsGroup(
        configActions: const <ConfigAction>[validAction, invalidAction, flagOverwriteAction],
        configOptions: const <ConfigOption>[option],
        extension: ext,
        extensionName: 'act',
        featureFlags: const <FeatureFlag>[FeatureFlag(name: 'enable-flag', help: 'Enable flag')],
        title: 'Tiny',
      );
      expect(group.actionOnlySettingsKeys, const <String>['cert-id']);

      expect(
        await ExtensionConfiguration.runConfigAction(
          action: validAction,
          aliasesByOptionName: const <String, List<String>>{},
          config: config,
          group: group,
        ),
        const <String, String?>{'sdk-dir': '/new-sdk', 'cert-id': 'c2'},
      );
      expect(ext.lastCurrentSettings, const <String, String?>{'sdk-dir': '/sdk', 'cert-id': 'c1'});
      await expectLater(
        ExtensionConfiguration.runConfigAction(
          action: invalidAction,
          aliasesByOptionName: const <String, List<String>>{},
          config: config,
          group: group,
        ),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('undeclared setting key "rogue-key"'),
          ),
        ),
      );
      await expectLater(
        ExtensionConfiguration.runConfigAction(
          action: flagOverwriteAction,
          aliasesByOptionName: const <String, List<String>>{},
          config: config,
          group: group,
        ),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('undeclared setting key "enable-flag"'),
          ),
        ),
      );
    });

    test('ConfigurationExtensionClient.runConfigAction translates ExtensionCrashException, RpcException, and StateError into ToolExtensionException', () async {
      final logger = BufferLogger.test();
      for (final fail in <Future<Object?> Function()>[
        () => Future<Object?>.error(
          const ExtensionCrashException(extensionName: 'broken_ext', message: 'Isolate crashed'),
        ),
        () => Future<Object?>.error(
          json_rpc.RpcException(error_code.SERVER_ERROR, 'Server exploded'),
        ),
        () => Future<Object?>.error(StateError('Connection closed')),
      ]) {
        final client = ConfigurationExtensionClient(
          _FakeExtensionConnection(onSendRequest: fail, extensionName: 'broken_ext'),
          logger: logger,
        );
        await expectLater(
          client.runConfigAction('select-settings', currentSettings: const <String, String?>{}),
          throwsA(
            isA<ToolExtensionException>().having(
              (ToolExtensionException e) => e.message,
              'message',
              contains('Extension "broken_ext" config action "select-settings" failed:'),
            ),
          ),
        );
      }
    });

    test('ConfigurationExtension.runConfigAction RPC rejects invalid params', () async {
      final ext = _TinyActionExtension();
      final Map<String, ExtensionRpcHandler> handlers = await ext.initialize();
      final ExtensionRpcHandler handler = handlers['runConfigAction']!;

      await expectLater(() => handler(const <String, Object?>{}), throwsInvalidParams);
      await expectLater(
        () => handler(const <String, Object?>{
          ConfigurationExtension.actionNameParam: 'update',
          ConfigurationExtension.currentSettingsParam: 'not-a-map',
        }),
        throwsInvalidParams,
      );
      await expectLater(
        () => handler(const <String, Object?>{
          ConfigurationExtension.actionNameParam: 'update',
          ConfigurationExtension.currentSettingsParam: <String, Object?>{'cert-id': 42},
        }),
        throwsInvalidParams,
      );
    });
  });
}

final class _TinyActionExtension extends ConfigurationExtension {
  Map<String, String?>? lastCurrentSettings;

  @override
  String get title => 'Tiny';

  @override
  Future<Map<String, String?>> runConfigAction(
    String name, {
    required Map<String, String?> currentSettings,
  }) async {
    lastCurrentSettings = currentSettings;
    return switch (name) {
      'update' => const <String, String?>{'sdk-dir': '/new-sdk', 'cert-id': 'c2'},
      'bad' => const <String, String?>{'rogue-key': 'bad'},
      'flag-overwrite' => const <String, String?>{'enable-flag': 'false'},
      _ => throw ToolExtensionException('Unknown action: $name'),
    };
  }
}
