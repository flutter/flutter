// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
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
import '../../src/contexts.dart';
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
      final configContext = _TestConfigCommandContext(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );
      final configCommand = ConfigCommand(context: configContext);
      final runner = TestFlutterCommandRunner(
        context: TestFlutterCommandRunnerContext.from(configContext),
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
              context: _TestDoctorValidatorsContext(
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
      final configContext = _TestConfigCommandContext(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );
      final configCommand = ConfigCommand(context: configContext);
      final runner = TestFlutterCommandRunner(
        context: TestFlutterCommandRunnerContext.from(configContext),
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
            context: _TestDoctorValidatorsContext(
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
      final configContext = _TestConfigCommandContext(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );
      final configCommand = ConfigCommand(context: configContext);
      final runner = TestFlutterCommandRunner(
        context: TestFlutterCommandRunnerContext.from(configContext),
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
      final probeContext = TestFlutterCommandContext(featureFlags: featureFlags, logger: logger);
      final buildManager = ExtensionBuildManager(
        extensionManager: manager,
        featureFlags: featureFlags,
        logger: logger,
      );
      final discovery = ExtensionDevices(
        extensionBuildManager: buildManager,
        extensionManager: manager,
        fileSystem: probeContext.fs,
        logger: logger,
      );
      final probeCommand = _ExtensionDevicesProbeCommand(
        context: probeContext,
        discovery: discovery,
      );
      final runner = TestFlutterCommandRunner(
        context: TestFlutterCommandRunnerContext.from(probeContext),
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

class _TestConfigCommandContext extends TestFlutterCommandContext implements ConfigCommandContext {
  _TestConfigCommandContext({required this.extensionManager, super.featureFlags, super.logger});

  @override
  AndroidSdkLocator get androidSdkLocator => const AndroidSdkLocator.fixed(null);

  @override
  AndroidStudioLocator get androidStudioLocator => const AndroidStudioLocator.fixed(null);

  @override
  final ExtensionManager extensionManager;

  @override
  JavaLocator get javaLocator => const JavaLocator.fixed(null);

  @override
  late final ProcessManager processManager = FakeProcessManager.any();

  @override
  late final ProcessUtils processUtils = ProcessUtils(
    processManager: processManager,
    logger: logger,
  );

  @override
  late final AnsiTerminal terminal = AnsiTerminal(stdio: stdio, platform: platform);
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

class _TestDoctorValidatorsContext implements DoctorValidatorsContext {
  _TestDoctorValidatorsContext({
    required this.cache,
    required this.featureFlags,
    required this.logger,
  });

  @override
  AndroidSdkLocator get androidSdkLocator => const AndroidSdkLocator.fixed(null);

  @override
  late final AndroidWorkflow androidWorkflow = AndroidWorkflow(
    androidSdkBuilder: () => androidSdkLocator.androidSdk,
    featureFlags: featureFlags,
  );

  @override
  late final Artifacts artifacts = Artifacts.test(fileSystem: fs);

  @override
  final Cache cache;

  @override
  final CocoaPodsValidator cocoapodsValidator = FakeCocoaPodsValidator();

  @override
  final DeviceManager deviceManager = FakeDeviceManager();

  @override
  final FeatureFlags featureFlags;

  @override
  final FileSystem fs = MemoryFileSystem.test();

  @override
  final FlutterVersion flutterVersion = FakeFlutterVersion();

  @override
  final IOSSimulatorUtils iosSimulatorUtils = FakeIOSSimulatorUtils();

  @override
  final IOSWorkflow iosWorkflow = FakeIOSWorkflow();

  @override
  JavaLocator get javaLocator => const JavaLocator.fixed(null);

  @override
  final Logger logger;

  @override
  final OperatingSystemUtils os = FakeOperatingSystemUtils();

  @override
  final Platform platform = FakePlatform();

  @override
  final ProcessManager processManager = FakeProcessManager.empty();

  @override
  final Stdio stdio = FakeStdio();

  @override
  final SystemClock systemClock = const SystemClock();

  @override
  final UserMessages userMessages = UserMessages();

  @override
  VisualStudio get visualStudio => _FakeVisualStudio();

  @override
  late final WindowsWorkflow windowsWorkflow = WindowsWorkflow(
    featureFlags: featureFlags,
    platform: platform,
  );

  @override
  final Xcode xcode = FakeXcode();
}

class _FakeVisualStudio extends Fake implements VisualStudio {}
