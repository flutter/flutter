// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/config.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_device_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/flutter_features.dart';
import 'package:flutter_tools/src/flutter_features_config.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/windows/windows_workflow.dart';
import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  setUpAll(() {
    Cache.disableLocking();
  });

  group('Tool Extensions Integration - Disabled', () {
    test('ExtensionManager.ensureInitialized() is a no-op when feature flag disabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags();
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );

      await manager.ensureInitialized();
      expect(manager.connections, isEmpty);
      await manager.dispose();
    });

    test('ConfigCommand does not output Extension Settings when feature flag disabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags();
      final toolContext = FakeToolContext(logger: logger);
      final manager = ExtensionManager(
        toolContext: toolContext,
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final configCommand = ConfigCommand(
        context: TestConfigCommandContext(
          androidContext: FakeAndroidContext(),
          extensionManager: manager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        ),
      );
      final runner = TestFlutterCommandRunner(
        toolContext: toolContext,
        featureFlags: featureFlags,
        extensionManager: manager,
      )..addCommand(configCommand);

      await runner.run(<String>['config', '--list']);
      expect(logger.statusText, isNot(contains('Extension Settings:')));

      await manager.dispose();
    });

    test(
      'Doctor.diagnose does not execute extension validators when feature flag disabled',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags();
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
          featureFlags: featureFlags,
        );
        final cache = FakeCache();
        final doctor = Doctor(
          analytics: const NoOpAnalytics(),
          cache: cache,
          clock: const SystemClock(),
          logger: logger,
          validatorsProviderBuilder: ({ExtensionManager? extensionManager}) {
            final toolContext = FakeToolContext(cache: cache, logger: logger);
            return DoctorValidatorsProvider.create(
              androidContext: FakeAndroidContext(),
              androidWorkflow: AndroidWorkflow(
                androidSdkBuilder: () => null,
                featureFlags: featureFlags,
              ),
              appleContext: FakeAppleContext(),
              extensionManager: extensionManager,
              featureFlags: featureFlags,
              toolContext: toolContext,
              webContext: FakeWebContext(),
              windowsWorkflow: WindowsWorkflow(
                featureFlags: featureFlags,
                platform: toolContext.platform,
              ),
            );
          },
        );

        await doctor.diagnose(extensionManager: manager);
        expect(logger.statusText, isNot(contains('Linux Custom Extension Prototype')));

        await manager.dispose();
      },
    );
  });

  group('Tool Extensions Integration - Enabled', () {
    test(
      'ExtensionManager.ensureInitialized() initializes connections when feature flag enabled',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
          featureFlags: featureFlags,
        );

        await manager.ensureInitialized();
        expect(manager.connections, isNotEmpty);
        await manager.dispose();
      },
    );

    test('ConfigCommand outputs Extension Settings when feature flag enabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final toolContext = FakeToolContext(logger: logger);
      final manager = ExtensionManager(
        toolContext: toolContext,
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final configCommand = ConfigCommand(
        context: TestConfigCommandContext(
          androidContext: FakeAndroidContext(),
          extensionManager: manager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        ),
      );
      final runner = TestFlutterCommandRunner(
        toolContext: toolContext,
        featureFlags: featureFlags,
        extensionManager: manager,
      )..addCommand(configCommand);

      await runner.run(<String>['config', '--list']);
      expect(logger.statusText, contains('Extension Settings:'));

      await manager.dispose();
    });

    test('Doctor.diagnose executes extension validators when feature flag enabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final cache = FakeCache();
      final doctor = Doctor(
        analytics: const NoOpAnalytics(),
        cache: cache,
        clock: const SystemClock(),
        logger: logger,
        validatorsProviderBuilder: ({ExtensionManager? extensionManager}) {
          final toolContext = FakeToolContext(cache: cache, logger: logger);
          return DoctorValidatorsProvider.create(
            androidContext: FakeAndroidContext(),
            androidWorkflow: AndroidWorkflow(
              androidSdkBuilder: () => null,
              featureFlags: featureFlags,
            ),
            appleContext: FakeAppleContext(),
            extensionManager: extensionManager,
            featureFlags: featureFlags,
            toolContext: toolContext,
            webContext: FakeWebContext(),
            windowsWorkflow: WindowsWorkflow(
              featureFlags: featureFlags,
              platform: toolContext.platform,
            ),
          );
        },
      );

      await doctor.diagnose(extensionManager: manager);
      expect(logger.statusText, contains('[✓] Linux Custom Extension Prototype'));

      await manager.dispose();
    });
  });

  group('Tool Extensions Safe Mode', () {
    test('FLUTTER_NO_EXTENSIONS=1 overrides FLUTTER_TOOL_EXTENSIONS=true', () {
      final logger = BufferLogger.test();
      final platform = FakePlatform(
        environment: const <String, String>{
          'FLUTTER_TOOL_EXTENSIONS': 'true',
          'FLUTTER_NO_EXTENSIONS': '1',
        },
      );
      final config = Config.test(logger: logger);
      config.setValue('enable-tool-extensions', true);

      final flags = FlutterFeatureFlags(
        flutterVersion: FakeFlutterVersion(),
        featuresConfig: FlutterFeaturesConfig(
          globalConfig: config,
          platform: platform,
          projectManifest: null,
        ),
        platform: platform,
      );

      expect(flags.isToolExtensionsEnabled, isFalse);
    });

    test('ConfigCommand skips extension settings when --no-extensions is passed', () async {
      const args = <String>['--no-extensions', 'config', '--list'];
      final logger = BufferLogger.test();
      final platform = FakePlatform(
        environment: const <String, String>{'FLUTTER_TOOL_EXTENSIONS': 'true'},
      );
      final featureFlags = FlutterFeatureFlags(
        flutterVersion: FakeFlutterVersion(),
        featuresConfig: FlutterFeaturesConfig(
          globalConfig: Config.test(logger: logger),
          platform: platform,
          projectManifest: null,
        ),
        platform: platform,
      );
      final toolContext = FakeToolContext(logger: logger);
      final manager = ExtensionManager(
        toolContext: toolContext,
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final configCommand = ConfigCommand(
        context: TestConfigCommandContext(
          androidContext: FakeAndroidContext(),
          extensionManager: manager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        ),
      );
      final runner = TestFlutterCommandRunner(
        toolContext: toolContext,
        featureFlags: featureFlags,
        extensionManager: manager,
      )..addCommand(configCommand);

      await runner.run(args);
      expect(logger.statusText, isNot(contains('Extension Settings:')));
      expect(manager.connections, isEmpty);

      await manager.dispose();
    });

    test('disables ExtensionDevices discovery when --no-extensions is passed', () async {
      final logger = BufferLogger.test();
      final platform = FakePlatform(
        environment: const <String, String>{'FLUTTER_TOOL_EXTENSIONS': 'true'},
      );
      final featureFlags = FlutterFeatureFlags(
        flutterVersion: FakeFlutterVersion(),
        featuresConfig: FlutterFeaturesConfig(
          globalConfig: Config.test(logger: logger),
          platform: platform,
          projectManifest: null,
        ),
        platform: platform,
      );
      final toolContext = FakeToolContext(logger: logger);
      final manager = ExtensionManager(
        toolContext: toolContext,
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );
      final discovery = ExtensionDevices(
        extensionArtifactManager: ExtensionArtifactManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        ),
        extensionBuildManager: buildManager,
        extensionManager: manager,
        fileSystem: toolContext.fs,
        logger: logger,
      );
      final probeCommand = _ExtensionDevicesProbeCommand(
        context: TestFlutterCommandContext(featureFlags: featureFlags, toolContext: toolContext),
        discovery: discovery,
      );
      final runner = TestFlutterCommandRunner(
        toolContext: toolContext,
        featureFlags: featureFlags,
        extensionManager: manager,
      )..addCommand(probeCommand);

      await runner.run(const <String>['--no-extensions', 'probe-devices']);
      expect(probeCommand.discoveredDevices, isEmpty);
      expect(manager.connections, isEmpty);

      await manager.dispose();
    });

    test('aggregate doctor, config, and emulators log warning naming (package:<name>) and continue on handshake timeout', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final toolContext = FakeToolContext(logger: logger);
      final manager = ExtensionManager(
        entryPoints: const <ExtensionEntryPoint>[hungExtensionEntryPoint, linuxExtensionEntryPoint],
        featureFlags: featureFlags,
        handshakeTimeout: const Duration(seconds: 1),
        toolContext: toolContext,
      );
      addTearDown(manager.dispose);

      // `flutter doctor` warns and still runs healthy extension validators.
      final cache = FakeCache();
      final doctor = Doctor(
        analytics: const NoOpAnalytics(),
        cache: cache,
        clock: const SystemClock(),
        logger: logger,
        validatorsProviderBuilder: ({ExtensionManager? extensionManager}) {
          final doctorToolContext = FakeToolContext(cache: cache, logger: logger);
          return DoctorValidatorsProvider.create(
            androidContext: FakeAndroidContext(),
            androidWorkflow: AndroidWorkflow(
              androidSdkBuilder: () => null,
              featureFlags: featureFlags,
            ),
            appleContext: FakeAppleContext(),
            extensionManager: extensionManager,
            featureFlags: featureFlags,
            toolContext: doctorToolContext,
            webContext: FakeWebContext(),
            windowsWorkflow: WindowsWorkflow(
              featureFlags: featureFlags,
              platform: doctorToolContext.platform,
            ),
          );
        },
      );
      await doctor.diagnose(extensionManager: manager);
      expect(
        logger.warningText,
        contains(
          'Tool extension (package:unknown_extension) failed to start: '
          'Handshake with tool extension isolate timed out.',
        ),
      );
      expect(logger.statusText, contains('Linux Custom Extension Prototype'));

      // `flutter config --list` continues and still lists healthy extension settings.
      final configCommand = ConfigCommand(
        context: TestConfigCommandContext(
          androidContext: FakeAndroidContext(),
          extensionManager: manager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        ),
      );
      final configRunner = TestFlutterCommandRunner(
        toolContext: toolContext,
        featureFlags: featureFlags,
        extensionManager: manager,
      )..addCommand(configCommand);
      await configRunner.run(const <String>['config', '--list']);
      expect(logger.statusText, contains('Extension Settings:'));

      // `flutter emulators` discovery continues without throwing.
      final extensionEmulators = ExtensionEmulators(extensionManager: manager, logger: logger);
      expect(await extensionEmulators.emulators, isEmpty);
    });
  });
}

final class _ExtensionDevicesProbeCommand extends FlutterCommand<FlutterCommandContext> {
  _ExtensionDevicesProbeCommand({required super.context, required this.discovery});

  final ExtensionDevices discovery;
  List<Device> discoveredDevices = const <Device>[];

  @override
  String get name => 'probe-devices';

  @override
  String get description => 'Probes ExtensionDevices during command execution.';

  @override
  Future<FlutterCommandResult> runCommand() async {
    discoveredDevices = await discovery.devices();
    return FlutterCommandResult.success();
  }
}
