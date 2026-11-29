// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/config.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_device_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_features.dart';
import 'package:flutter_tools/src/flutter_features_config.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/ios/simulators.dart';
import 'package:flutter_tools/src/macos/cocoapods_validator.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:flutter_tools/src/windows/windows_workflow.dart';
import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/contexts.dart' show TestFlutterCommandContext;
import '../../src/contexts/sdk_command_contexts.dart' show TestConfigCommandContext;
import '../../src/fake_process_manager.dart';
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
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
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
      final manager = ExtensionManager(
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final commandContext = TestConfigCommandContext(
        androidSdk: null,
        androidStudio: null,
        extensionManager: manager,
        featureFlags: featureFlags,
        java: null,
        logger: logger,
      );
      final configCommand = ConfigCommand(context: commandContext);
      final runner = TestFlutterCommandRunner(
        commandContext: commandContext,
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
          hostPlatform: HostPlatform.linux_x64,
          logger: logger,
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
            return DoctorValidatorsProvider.create(
              context: _doctorValidatorsContext(
                cache: cache,
                featureFlags: featureFlags,
                logger: logger,
              ),
              extensionManager: extensionManager,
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
          hostPlatform: HostPlatform.linux_x64,
          logger: logger,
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
      final manager = ExtensionManager(
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final commandContext = TestConfigCommandContext(
        androidSdk: null,
        androidStudio: null,
        extensionManager: manager,
        featureFlags: featureFlags,
        java: null,
        logger: logger,
      );
      final configCommand = ConfigCommand(context: commandContext);
      final runner = TestFlutterCommandRunner(
        commandContext: commandContext,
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
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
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
          return DoctorValidatorsProvider.create(
            context: _doctorValidatorsContext(
              cache: cache,
              featureFlags: featureFlags,
              logger: logger,
            ),
            extensionManager: extensionManager,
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
      final manager = ExtensionManager(
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final commandContext = TestConfigCommandContext(
        androidSdk: null,
        androidStudio: null,
        extensionManager: manager,
        featureFlags: featureFlags,
        java: null,
        logger: logger,
      );
      final configCommand = ConfigCommand(context: commandContext);
      final runner = TestFlutterCommandRunner(
        commandContext: commandContext,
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
      final manager = ExtensionManager(
        hostPlatform: HostPlatform.linux_x64,
        logger: logger,
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final commandContext = TestFlutterCommandContext(logger: logger);
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );
      final discovery = ExtensionDevices(
        extensionBuildManager: buildManager,
        extensionManager: manager,
        fileSystem: commandContext.fs,
        logger: logger,
      );
      final probeCommand = _ExtensionDevicesProbeCommand(
        context: commandContext,
        discovery: discovery,
      );
      final runner = TestFlutterCommandRunner(
        commandContext: commandContext,
        featureFlags: featureFlags,
        extensionManager: manager,
      )..addCommand(probeCommand);

      await runner.run(const <String>['--no-extensions', 'probe-devices']);
      expect(probeCommand.discoveredDevices, isEmpty);
      expect(manager.connections, isEmpty);

      await manager.dispose();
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

/// Fake [VisualStudio] for doctor validator tests.
class _FakeVisualStudio extends Fake implements VisualStudio {}

/// Concrete test implementation of [DoctorValidatorsContext].
class _TestDoctorValidatorsContext({
  @override required final AndroidSdk? androidSdk,
  @override required final AndroidWorkflow androidWorkflow,
  @override required final Artifacts artifacts,
  @override required final Cache cache,
  @override required final CocoaPodsValidator cocoapodsValidator,
  @override required final DeviceManager deviceManager,
  @override required final FeatureFlags featureFlags,
  @override required final FileSystem fs,
  @override required final FlutterVersion flutterVersion,
  @override required final IOSSimulatorUtils iosSimulatorUtils,
  @override required final IOSWorkflow iosWorkflow,
  @override required final Java? java,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
  @override required final Stdio stdio,
  @override required final SystemClock systemClock,
  @override required final UserMessages userMessages,
  @override required final VisualStudio visualStudio,
  @override required final WindowsWorkflow windowsWorkflow,
  @override required final Xcode xcode,
}) implements DoctorValidatorsContext;

DoctorValidatorsContext _doctorValidatorsContext({
  required Cache cache,
  required FeatureFlags featureFlags,
  required Logger logger,
}) {
  final platform = FakePlatform();
  return _TestDoctorValidatorsContext(
    androidSdk: null,
    androidWorkflow: AndroidWorkflow(androidSdkBuilder: () => null, featureFlags: featureFlags),
    artifacts: Artifacts.test(),
    cache: cache,
    cocoapodsValidator: FakeCocoaPodsValidator(),
    deviceManager: FakeDeviceManager(),
    featureFlags: featureFlags,
    flutterVersion: FakeFlutterVersion(),
    fs: MemoryFileSystem.test(),
    iosSimulatorUtils: FakeIOSSimulatorUtils(),
    iosWorkflow: FakeIOSWorkflow(),
    java: null,
    logger: logger,
    os: FakeOperatingSystemUtils(),
    platform: platform,
    processManager: FakeProcessManager.any(),
    stdio: FakeStdio(),
    systemClock: const SystemClock(),
    userMessages: UserMessages(),
    visualStudio: _FakeVisualStudio(),
    windowsWorkflow: WindowsWorkflow(featureFlags: featureFlags, platform: platform),
    xcode: FakeXcode(),
  );
}
