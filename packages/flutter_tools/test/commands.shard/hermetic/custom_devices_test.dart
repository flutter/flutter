// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/custom_devices.dart';
import 'package:flutter_tools/src/custom_devices/custom_device.dart';
import 'package:flutter_tools/src/custom_devices/custom_device_config.dart';
import 'package:flutter_tools/src/custom_devices/custom_devices_config.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/contexts.dart' show TestFlutterCommandContext;
import '../../src/contexts/sdk_command_contexts.dart' show TestCustomDevicesCommandContext;
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

const linuxFlutterRoot = '/flutter';
const windowsFlutterRoot = r'C:\flutter';

const defaultConfigLinux1 = r'''
{
  "$schema": "file:///flutter/packages/flutter_tools/static/custom-devices.schema.json",
  "custom-devices": [
    {
      "id": "pi",
      "label": "Raspberry Pi",
      "sdkNameAndVersion": "Raspberry Pi 4 Model B+",
      "platform": "linux-arm64",
      "enabled": false,
      "ping": [
        "ping",
        "-w",
        "1",
        "-c",
        "1",
        "raspberrypi"
      ],
      "pingSuccessRegex": null,
      "postBuild": null,
      "install": [
        "scp",
        "-r",
        "-o",
        "BatchMode=yes",
        "${localPath}",
        "pi@raspberrypi:/tmp/${appName}"
      ],
      "uninstall": [
        "ssh",
        "-o",
        "BatchMode=yes",
        "pi@raspberrypi",
        "rm -rf \"/tmp/${appName}\""
      ],
      "runDebug": [
        "ssh",
        "-o",
        "BatchMode=yes",
        "pi@raspberrypi",
        "flutter-pi \"/tmp/${appName}\""
      ],
      "forwardPort": [
        "ssh",
        "-o",
        "BatchMode=yes",
        "-o",
        "ExitOnForwardFailure=yes",
        "-L",
        "127.0.0.1:${hostPort}:127.0.0.1:${devicePort}",
        "pi@raspberrypi",
        "echo 'Port forwarding success'; read"
      ],
      "forwardPortSuccessRegex": "Port forwarding success",
      "screenshot": [
        "ssh",
        "-o",
        "BatchMode=yes",
        "pi@raspberrypi",
        "fbgrab /tmp/screenshot.png && cat /tmp/screenshot.png | base64 | tr -d ' \\n\\t'"
      ],
      "readLogs": null
    }
  ]
}
''';
const defaultConfigLinux2 = r'''
{
  "custom-devices": [
    {
      "id": "pi",
      "label": "Raspberry Pi",
      "sdkNameAndVersion": "Raspberry Pi 4 Model B+",
      "platform": "linux-arm64",
      "enabled": false,
      "ping": [
        "ping",
        "-w",
        "1",
        "-c",
        "1",
        "raspberrypi"
      ],
      "pingSuccessRegex": null,
      "postBuild": null,
      "install": [
        "scp",
        "-r",
        "-o",
        "BatchMode=yes",
        "${localPath}",
        "pi@raspberrypi:/tmp/${appName}"
      ],
      "uninstall": [
        "ssh",
        "-o",
        "BatchMode=yes",
        "pi@raspberrypi",
        "rm -rf \"/tmp/${appName}\""
      ],
      "runDebug": [
        "ssh",
        "-o",
        "BatchMode=yes",
        "pi@raspberrypi",
        "flutter-pi \"/tmp/${appName}\""
      ],
      "forwardPort": [
        "ssh",
        "-o",
        "BatchMode=yes",
        "-o",
        "ExitOnForwardFailure=yes",
        "-L",
        "127.0.0.1:${hostPort}:127.0.0.1:${devicePort}",
        "pi@raspberrypi",
        "echo 'Port forwarding success'; read"
      ],
      "forwardPortSuccessRegex": "Port forwarding success",
      "screenshot": [
        "ssh",
        "-o",
        "BatchMode=yes",
        "pi@raspberrypi",
        "fbgrab /tmp/screenshot.png && cat /tmp/screenshot.png | base64 | tr -d ' \\n\\t'"
      ],
      "readLogs": null
    }
  ],
  "$schema": "file:///flutter/packages/flutter_tools/static/custom-devices.schema.json"
}
''';

final Platform windowsPlatform = FakePlatform(
  operatingSystem: 'windows',
  environment: <String, String>{'FLUTTER_ROOT': windowsFlutterRoot},
);

class FakeTerminal extends AnsiTerminal {
  factory FakeTerminal({required Platform platform}) {
    return FakeTerminal._private(stdio: FakeStdio(), platform: platform);
  }

  FakeTerminal._private({required this.stdio, required super.platform}) : super(stdio: stdio);

  final FakeStdio stdio;

  void simulateStdin(String line) {
    stdio.simulateStdin(line);
  }
}

/// May take platform, logger, processManager and fileSystem from context if
/// not explicitly specified.
CustomDevicesCommand createCustomDevicesCommand({
  CustomDevicesConfig Function(FileSystem, Logger)? config,
  AnsiTerminal Function(Platform)? terminal,
  Platform? platform,
  FileSystem? fileSystem,
  ProcessManager? processManager,
  Logger? logger,
  CustomDevicesCommandContext? context,
  bool featureEnabled = false,
}) {
  platform ??= FakePlatform();
  processManager ??= FakeProcessManager.any();
  fileSystem ??= MemoryFileSystem.test();
  logger ??= BufferLogger.test();

  final CustomDevicesConfig customDevicesConfig = config != null
      ? config(fileSystem, logger)
      : CustomDevicesConfig.test(
          platform: platform,
          fileSystem: fileSystem,
          directory: fileSystem.directory('/'),
          logger: logger,
          cache: Cache.test(
            processManager: processManager,
            flutterRoot: platform.isWindows ? windowsFlutterRoot : linuxFlutterRoot,
          ),
        );

  final operatingSystemUtils = FakeOperatingSystemUtils(
    hostPlatform: switch (platform) {
      _ when platform.isLinux => HostPlatform.linux_x64,
      _ when platform.isWindows => HostPlatform.windows_x64,
      _ when platform.isMacOS => HostPlatform.darwin_x64,
      _ => throw UnsupportedError('Unsupported operating system'),
    },
  );

  final CustomDevicesCommandContext effectiveContext =
      context ??
      TestCustomDevicesCommandContext(
        analytics: const NoOpAnalytics(),
        base: TestFlutterCommandContext(
          os: operatingSystemUtils,
          terminal: terminal != null ? terminal(platform) : FakeTerminal(platform: platform),
        ),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        buildTargets: const NoOpBuildTargets(),
        customDevicesConfig: customDevicesConfig,
        featureFlags: TestFeatureFlags(areCustomDevicesEnabled: featureEnabled),
        fs: fileSystem,
        logger: logger,
        platform: platform,
        processManager: processManager,
        visualStudio: _FakeVisualStudio(),
      );

  return CustomDevicesCommand(context: effectiveContext);
}

/// May take platform, logger, processManager and fileSystem from context if
/// not explicitly specified.
CommandRunner<void> createCustomDevicesCommandRunner({
  CustomDevicesConfig Function(FileSystem, Logger)? config,
  AnsiTerminal Function(Platform)? terminal,
  Platform? platform,
  FileSystem? fileSystem,
  ProcessManager? processManager,
  Logger? logger,
  CustomDevicesCommandContext? context,
  bool featureEnabled = false,
}) {
  final CustomDevicesCommand command = createCustomDevicesCommand(
    config: config,
    terminal: terminal,
    platform: platform,
    fileSystem: fileSystem,
    processManager: processManager,
    logger: logger,
    context: context,
    featureEnabled: featureEnabled,
  );
  return createTestCommandRunner(command);
}

FakeTerminal createFakeTerminalForAddingSshDevice({
  required Platform platform,
  required String id,
  required String label,
  required String sdkNameAndVersion,
  required String enabled,
  required String hostname,
  required String username,
  required String runDebug,
  required String usePortForwarding,
  required String screenshot,
  required String apply,
}) {
  return FakeTerminal(platform: platform)
    ..simulateStdin(id)
    ..simulateStdin(label)
    ..simulateStdin(sdkNameAndVersion)
    ..simulateStdin(enabled)
    ..simulateStdin(hostname)
    ..simulateStdin(username)
    ..simulateStdin(runDebug)
    ..simulateStdin(usePortForwarding)
    ..simulateStdin(screenshot)
    ..simulateStdin(apply);
}

void main() {
  const featureNotEnabledMessage =
      'Custom devices feature must be enabled. Enable using `flutter config --enable-custom-devices`.';

  setUpAll(() {
    Cache.disableLocking();
  });

  group('linux', () {
    test('custom-devices command shows config file in help when feature is enabled', () async {
      final logger = BufferLogger.test();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        logger: logger,
        featureEnabled: true,
      );
      await expectLater(runner.run(const <String>['custom-devices', '--help']), completes);
      expect(
        logger.statusText,
        contains('Makes changes to the config file at "/.flutter_custom_devices.json".'),
      );
    });

    test('running custom-devices command without arguments prints usage', () async {
      final logger = BufferLogger.test();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        logger: logger,
        featureEnabled: true,
      );

      await expectLater(runner.run(const <String>['custom-devices']), completes);
      expect(
        logger.statusText,
        contains('Makes changes to the config file at "/.flutter_custom_devices.json".'),
      );
    });

    // test behaviour with disabled feature
    test('custom-devices add command fails when feature is not enabled', () async {
      final CommandRunner<void> runner = createCustomDevicesCommandRunner();
      expect(
        runner.run(const <String>['custom-devices', 'add']),
        throwsToolExit(message: featureNotEnabledMessage),
      );
    });

    test('custom-devices delete command fails when feature is not enabled', () async {
      final CommandRunner<void> runner = createCustomDevicesCommandRunner();
      expect(
        runner.run(const <String>['custom-devices', 'delete', '-d', 'testid']),
        throwsToolExit(message: featureNotEnabledMessage),
      );
    });

    test('custom-devices list command fails when feature is not enabled', () async {
      final CommandRunner<void> runner = createCustomDevicesCommandRunner();
      expect(
        runner.run(const <String>['custom-devices', 'list']),
        throwsToolExit(message: featureNotEnabledMessage),
      );
    });

    test('custom-devices reset command fails when feature is not enabled', () async {
      final CommandRunner<void> runner = createCustomDevicesCommandRunner();
      expect(
        runner.run(const <String>['custom-devices', 'reset']),
        throwsToolExit(message: featureNotEnabledMessage),
      );
    });

    // test add command
    test('custom-devices add command correctly adds ssh device config on linux', () async {
      final fs = MemoryFileSystem.test();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        terminal: (Platform platform) => createFakeTerminalForAddingSshDevice(
          platform: platform,
          id: 'testid',
          label: 'testlabel',
          sdkNameAndVersion: 'testsdknameandversion',
          enabled: 'y',
          hostname: 'testhostname',
          username: 'testuser',
          runDebug: 'testrundebug',
          usePortForwarding: 'y',
          screenshot: 'testscreenshot',
          apply: 'y',
        ),
        fileSystem: fs,
        processManager: FakeProcessManager.any(),
        featureEnabled: true,
      );

      await expectLater(
        runner.run(const <String>['custom-devices', 'add', '--no-check']),
        completes,
      );

      final config = CustomDevicesConfig.test(
        fileSystem: fs,
        directory: fs.directory('/'),
        logger: BufferLogger.test(),
        cache: Cache.test(processManager: FakeProcessManager.any(), flutterRoot: linuxFlutterRoot),
      );

      expect(
        config.devices,
        contains(
          CustomDeviceConfig(
            id: 'testid',
            label: 'testlabel',
            sdkNameAndVersion: 'testsdknameandversion',
            enabled: true,
            pingCommand: const <String>['ping', '-c', '1', '-w', '1', 'testhostname'],
            postBuildCommand: null,
            installCommand: const <String>[
              'scp',
              '-r',
              '-o',
              'BatchMode=yes',
              r'${localPath}',
              r'testuser@testhostname:/tmp/${appName}',
            ],
            uninstallCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@testhostname',
              r'rm -rf "/tmp/${appName}"',
            ],
            runDebugCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@testhostname',
              'testrundebug',
            ],
            forwardPortCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              '-o',
              'ExitOnForwardFailure=yes',
              '-L',
              r'127.0.0.1:${hostPort}:127.0.0.1:${devicePort}',
              'testuser@testhostname',
              "echo 'Port forwarding success'; read",
            ],
            forwardPortSuccessRegex: RegExp('Port forwarding success'),
            screenshotCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@testhostname',
              'testscreenshot',
            ],
          ),
        ),
      );
    });

    test('custom-devices add command correctly adds ipv4 ssh device config', () async {
      final fs = MemoryFileSystem.test();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        terminal: (Platform platform) => createFakeTerminalForAddingSshDevice(
          platform: platform,
          id: 'testid',
          label: 'testlabel',
          sdkNameAndVersion: 'testsdknameandversion',
          enabled: 'y',
          hostname: '192.168.178.1',
          username: 'testuser',
          runDebug: 'testrundebug',
          usePortForwarding: 'y',
          screenshot: 'testscreenshot',
          apply: 'y',
        ),
        processManager: FakeProcessManager.any(),
        fileSystem: fs,
        featureEnabled: true,
      );

      await expectLater(
        runner.run(const <String>['custom-devices', 'add', '--no-check']),
        completes,
      );

      final config = CustomDevicesConfig.test(
        fileSystem: fs,
        directory: fs.directory('/'),
        logger: BufferLogger.test(),
        cache: Cache.test(processManager: FakeProcessManager.any(), flutterRoot: linuxFlutterRoot),
      );

      expect(
        config.devices,
        contains(
          CustomDeviceConfig(
            id: 'testid',
            label: 'testlabel',
            sdkNameAndVersion: 'testsdknameandversion',
            enabled: true,
            pingCommand: const <String>['ping', '-c', '1', '-w', '1', '192.168.178.1'],
            postBuildCommand: null,
            installCommand: const <String>[
              'scp',
              '-r',
              '-o',
              'BatchMode=yes',
              r'${localPath}',
              r'testuser@192.168.178.1:/tmp/${appName}',
            ],
            uninstallCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@192.168.178.1',
              r'rm -rf "/tmp/${appName}"',
            ],
            runDebugCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@192.168.178.1',
              'testrundebug',
            ],
            forwardPortCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              '-o',
              'ExitOnForwardFailure=yes',
              '-L',
              r'127.0.0.1:${hostPort}:127.0.0.1:${devicePort}',
              'testuser@192.168.178.1',
              "echo 'Port forwarding success'; read",
            ],
            forwardPortSuccessRegex: RegExp('Port forwarding success'),
            screenshotCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@192.168.178.1',
              'testscreenshot',
            ],
          ),
        ),
      );
    });

    test('custom-devices add command correctly adds ipv6 ssh device config', () async {
      final fs = MemoryFileSystem.test();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        terminal: (Platform platform) => createFakeTerminalForAddingSshDevice(
          platform: platform,
          id: 'testid',
          label: 'testlabel',
          sdkNameAndVersion: 'testsdknameandversion',
          enabled: 'y',
          hostname: '::1',
          username: 'testuser',
          runDebug: 'testrundebug',
          usePortForwarding: 'y',
          screenshot: 'testscreenshot',
          apply: 'y',
        ),
        fileSystem: fs,
        featureEnabled: true,
      );

      await expectLater(
        runner.run(const <String>['custom-devices', 'add', '--no-check']),
        completes,
      );

      final config = CustomDevicesConfig.test(
        fileSystem: fs,
        directory: fs.directory('/'),
        logger: BufferLogger.test(),
        cache: Cache.test(processManager: FakeProcessManager.any(), flutterRoot: linuxFlutterRoot),
      );

      expect(
        config.devices,
        contains(
          CustomDeviceConfig(
            id: 'testid',
            label: 'testlabel',
            sdkNameAndVersion: 'testsdknameandversion',
            enabled: true,
            pingCommand: const <String>['ping', '-6', '-c', '1', '-w', '1', '::1'],
            postBuildCommand: null,
            installCommand: const <String>[
              'scp',
              '-r',
              '-o',
              'BatchMode=yes',
              '-6',
              r'${localPath}',
              r'testuser@[::1]:/tmp/${appName}',
            ],
            uninstallCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              '-6',
              'testuser@[::1]',
              r'rm -rf "/tmp/${appName}"',
            ],
            runDebugCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              '-6',
              'testuser@[::1]',
              'testrundebug',
            ],
            forwardPortCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              '-o',
              'ExitOnForwardFailure=yes',
              '-6',
              '-L',
              r'[::1]:${hostPort}:[::1]:${devicePort}',
              'testuser@[::1]',
              "echo 'Port forwarding success'; read",
            ],
            forwardPortSuccessRegex: RegExp('Port forwarding success'),
            screenshotCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              '-6',
              'testuser@[::1]',
              'testscreenshot',
            ],
          ),
        ),
      );
    });

    test('custom-devices add command correctly adds non-forwarding ssh device config', () async {
      final fs = MemoryFileSystem.test();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        terminal: (Platform platform) => createFakeTerminalForAddingSshDevice(
          platform: platform,
          id: 'testid',
          label: 'testlabel',
          sdkNameAndVersion: 'testsdknameandversion',
          enabled: 'y',
          hostname: 'testhostname',
          username: 'testuser',
          runDebug: 'testrundebug',
          usePortForwarding: 'n',
          screenshot: 'testscreenshot',
          apply: 'y',
        ),
        fileSystem: fs,
        featureEnabled: true,
      );

      await expectLater(
        runner.run(const <String>['custom-devices', 'add', '--no-check']),
        completes,
      );

      final config = CustomDevicesConfig.test(
        fileSystem: fs,
        directory: fs.directory('/'),
        logger: BufferLogger.test(),
        cache: Cache.test(processManager: FakeProcessManager.any(), flutterRoot: linuxFlutterRoot),
      );

      expect(
        config.devices,
        contains(
          const CustomDeviceConfig(
            id: 'testid',
            label: 'testlabel',
            sdkNameAndVersion: 'testsdknameandversion',
            enabled: true,
            pingCommand: <String>['ping', '-c', '1', '-w', '1', 'testhostname'],
            postBuildCommand: null,
            installCommand: <String>[
              'scp',
              '-r',
              '-o',
              'BatchMode=yes',
              r'${localPath}',
              r'testuser@testhostname:/tmp/${appName}',
            ],
            uninstallCommand: <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@testhostname',
              r'rm -rf "/tmp/${appName}"',
            ],
            runDebugCommand: <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@testhostname',
              'testrundebug',
            ],
            screenshotCommand: <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@testhostname',
              'testscreenshot',
            ],
          ),
        ),
      );
    });

    test(
      'custom-devices add command correctly adds non-screenshotting ssh device config',
      () async {
        final fs = MemoryFileSystem.test();

        final CommandRunner<void> runner = createCustomDevicesCommandRunner(
          terminal: (Platform platform) => createFakeTerminalForAddingSshDevice(
            platform: platform,
            id: 'testid',
            label: 'testlabel',
            sdkNameAndVersion: 'testsdknameandversion',
            enabled: 'y',
            hostname: 'testhostname',
            username: 'testuser',
            runDebug: 'testrundebug',
            usePortForwarding: 'y',
            screenshot: '',
            apply: 'y',
          ),
          fileSystem: fs,
          featureEnabled: true,
        );

        await expectLater(
          runner.run(const <String>['custom-devices', 'add', '--no-check']),
          completes,
        );

        final config = CustomDevicesConfig.test(
          fileSystem: fs,
          directory: fs.directory('/'),
          logger: BufferLogger.test(),
          cache: Cache.test(
            processManager: FakeProcessManager.any(),
            flutterRoot: linuxFlutterRoot,
          ),
        );

        expect(
          config.devices,
          contains(
            CustomDeviceConfig(
              id: 'testid',
              label: 'testlabel',
              sdkNameAndVersion: 'testsdknameandversion',
              enabled: true,
              pingCommand: const <String>['ping', '-c', '1', '-w', '1', 'testhostname'],
              postBuildCommand: null,
              installCommand: const <String>[
                'scp',
                '-r',
                '-o',
                'BatchMode=yes',
                r'${localPath}',
                r'testuser@testhostname:/tmp/${appName}',
              ],
              uninstallCommand: const <String>[
                'ssh',
                '-o',
                'BatchMode=yes',
                'testuser@testhostname',
                r'rm -rf "/tmp/${appName}"',
              ],
              runDebugCommand: const <String>[
                'ssh',
                '-o',
                'BatchMode=yes',
                'testuser@testhostname',
                'testrundebug',
              ],
              forwardPortCommand: const <String>[
                'ssh',
                '-o',
                'BatchMode=yes',
                '-o',
                'ExitOnForwardFailure=yes',
                '-L',
                r'127.0.0.1:${hostPort}:127.0.0.1:${devicePort}',
                'testuser@testhostname',
                "echo 'Port forwarding success'; read",
              ],
              forwardPortSuccessRegex: RegExp('Port forwarding success'),
            ),
          ),
        );
      },
    );

    test('custom-devices delete command deletes device and creates backup', () async {
      final fs = MemoryFileSystem.test();

      final config = CustomDevicesConfig.test(
        fileSystem: fs,
        directory: fs.directory('/'),
        logger: BufferLogger.test(),
        cache: Cache.test(processManager: FakeProcessManager.any(), flutterRoot: linuxFlutterRoot),
      );

      config.add(CustomDeviceConfig.exampleUnix.copyWith(id: 'testid'));

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        config: (_, _) => config,
        fileSystem: fs,
        featureEnabled: true,
      );

      final Uint8List contentsBefore = fs.file('.flutter_custom_devices.json').readAsBytesSync();

      await expectLater(
        runner.run(const <String>['custom-devices', 'delete', '-d', 'testid']),
        completes,
      );
      expect(fs.file('/.flutter_custom_devices.json.bak'), exists);
      expect(config.devices, hasLength(0));

      final Uint8List backupContents = fs
          .file('.flutter_custom_devices.json.bak')
          .readAsBytesSync();
      expect(contentsBefore, equals(backupContents));
    });

    test('custom-devices delete command without device argument throws tool exit', () async {
      final fs = MemoryFileSystem.test();

      final config = CustomDevicesConfig.test(
        fileSystem: fs,
        directory: fs.directory('/'),
        logger: BufferLogger.test(),
        cache: Cache.test(processManager: FakeProcessManager.any(), flutterRoot: linuxFlutterRoot),
      );
      config.add(CustomDeviceConfig.exampleUnix.copyWith(id: 'testid2'));
      final Uint8List contentsBefore = fs.file('.flutter_custom_devices.json').readAsBytesSync();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(featureEnabled: true);
      await expectLater(runner.run(const <String>['custom-devices', 'delete']), throwsToolExit());

      final Uint8List contentsAfter = fs.file('.flutter_custom_devices.json').readAsBytesSync();
      expect(contentsBefore, equals(contentsAfter));
      expect(fs.file('.flutter_custom_devices.json.bak').existsSync(), isFalse);
    });

    test('custom-devices delete command throws tool exit with invalid device id', () async {
      final CommandRunner<void> runner = createCustomDevicesCommandRunner(featureEnabled: true);
      await expectLater(
        runner.run(const <String>['custom-devices', 'delete', '-d', 'testid']),
        throwsToolExit(
          message:
              'Couldn\'t find device with id "testid" in config at "/.flutter_custom_devices.json"',
        ),
      );
    });

    test('custom-devices list command throws tool exit when config contains errors', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();

      fs.file('.flutter_custom_devices.json').writeAsStringSync('{"custom-devices": {}}');

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        fileSystem: fs,
        logger: logger,
        featureEnabled: true,
      );

      await expectLater(
        runner.run(const <String>['custom-devices', 'list']),
        throwsToolExit(message: 'Could not list custom devices.'),
      );
      expect(
        logger.errorText,
        contains(
          "Could not load custom devices config. config['custom-devices'] is not a JSON array.",
        ),
      );
    });

    test('custom-devices list command prints message when no devices found', () async {
      final logger = BufferLogger.test();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        logger: logger,
        featureEnabled: true,
      );

      await expectLater(runner.run(const <String>['custom-devices', 'list']), completes);
      expect(
        logger.statusText,
        contains('No custom devices found in "/.flutter_custom_devices.json"'),
      );
    });

    test('custom-devices list command lists all devices', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();

      CustomDevicesConfig.test(
          fileSystem: fs,
          directory: fs.directory('/'),
          logger: logger,
          cache: Cache.test(
            processManager: FakeProcessManager.any(),
            flutterRoot: linuxFlutterRoot,
          ),
        )
        ..add(
          CustomDeviceConfig.exampleUnix.copyWith(id: 'testid', label: 'testlabel', enabled: true),
        )
        ..add(
          CustomDeviceConfig.exampleUnix.copyWith(
            id: 'testid2',
            label: 'testlabel2',
            enabled: false,
          ),
        );

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        logger: logger,
        fileSystem: fs,
        featureEnabled: true,
      );

      await expectLater(runner.run(const <String>['custom-devices', 'list']), completes);
      expect(
        logger.statusText,
        contains('List of custom devices in "/.flutter_custom_devices.json":'),
      );
      expect(logger.statusText, contains('id: testid, label: testlabel, enabled: true'));
      expect(logger.statusText, contains('id: testid2, label: testlabel2, enabled: false'));
    });

    test('custom-devices reset correctly backs up the config file', () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();

      CustomDevicesConfig.test(
          fileSystem: fs,
          directory: fs.directory('/'),
          logger: logger,
          cache: Cache.test(
            processManager: FakeProcessManager.any(),
            flutterRoot: linuxFlutterRoot,
          ),
        )
        ..add(
          CustomDeviceConfig.exampleUnix.copyWith(id: 'testid', label: 'testlabel', enabled: true),
        )
        ..add(
          CustomDeviceConfig.exampleUnix.copyWith(
            id: 'testid2',
            label: 'testlabel2',
            enabled: false,
          ),
        );

      final Uint8List contentsBefore = fs.file('.flutter_custom_devices.json').readAsBytesSync();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        logger: logger,
        fileSystem: fs,
        featureEnabled: true,
      );
      await expectLater(runner.run(const <String>['custom-devices', 'reset']), completes);
      expect(
        logger.statusText,
        contains(
          'Successfully reset the custom devices config file and created a '
          'backup at "/.flutter_custom_devices.json.bak".',
        ),
      );

      final Uint8List backupContents = fs
          .file('.flutter_custom_devices.json.bak')
          .readAsBytesSync();
      expect(contentsBefore, equals(backupContents));
      expect(
        fs.file('.flutter_custom_devices.json').readAsStringSync(),
        anyOf(equals(defaultConfigLinux1), equals(defaultConfigLinux2)),
      );
    });

    test("custom-devices reset outputs correct msg when config file didn't exist", () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        logger: logger,
        fileSystem: fs,
        featureEnabled: true,
      );
      await expectLater(runner.run(const <String>['custom-devices', 'reset']), completes);
      expect(logger.statusText, contains('Successfully reset the custom devices config file.'));

      expect(fs.file('.flutter_custom_devices.json.bak'), isNot(exists));
      expect(
        fs.file('.flutter_custom_devices.json').readAsStringSync(),
        anyOf(equals(defaultConfigLinux1), equals(defaultConfigLinux2)),
      );
    });

    test('custom-device log reader command', () async {
      const logLine = 'Hello, from custom device!';
      const logLineCommand = <String>['echo', logLine];
      const expectedLogLines = <String>[logLine];

      final ProcessManager processManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(command: logLineCommand, stdout: logLine),
      ]);
      final CustomDeviceConfig customDeviceConfig = CustomDeviceConfig.exampleUnix.copyWith(
        readLogsCommand: logLineCommand,
      );
      final customDevice = CustomDevice(
        config: customDeviceConfig,
        context: _createCustomDeviceContext(processManager: processManager),
      );
      final DeviceLogReader logReader = await customDevice.getLogReader();
      expect(logReader.logLines, emitsInOrder(expectedLogLines));
    });
  });

  group('windows', () {
    test('custom-devices add command correctly adds ssh device config on windows', () async {
      final fs = MemoryFileSystem.test(style: FileSystemStyle.windows);

      final CommandRunner<void> runner = createCustomDevicesCommandRunner(
        terminal: (Platform platform) => createFakeTerminalForAddingSshDevice(
          platform: platform,
          id: 'testid',
          label: 'testlabel',
          sdkNameAndVersion: 'testsdknameandversion',
          enabled: 'y',
          hostname: 'testhostname',
          username: 'testuser',
          runDebug: 'testrundebug',
          usePortForwarding: 'y',
          screenshot: 'testscreenshot',
          apply: 'y',
        ),
        fileSystem: fs,
        platform: windowsPlatform,
        featureEnabled: true,
      );

      await expectLater(
        runner.run(const <String>['custom-devices', 'add', '--no-check']),
        completes,
      );

      final config = CustomDevicesConfig.test(
        fileSystem: fs,
        directory: fs.directory('/'),
        logger: BufferLogger.test(),
        cache: Cache.test(
          processManager: FakeProcessManager.any(),
          flutterRoot: windowsFlutterRoot,
        ),
      );

      expect(
        config.devices,
        contains(
          CustomDeviceConfig(
            id: 'testid',
            label: 'testlabel',
            sdkNameAndVersion: 'testsdknameandversion',
            enabled: true,
            pingCommand: const <String>['ping', '-n', '1', '-w', '500', 'testhostname'],
            pingSuccessRegex: RegExp(r'[<=]\d+ms'),
            postBuildCommand: null,
            installCommand: const <String>[
              'scp',
              '-r',
              '-o',
              'BatchMode=yes',
              r'${localPath}',
              r'testuser@testhostname:/tmp/${appName}',
            ],
            uninstallCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@testhostname',
              r'rm -rf "/tmp/${appName}"',
            ],
            runDebugCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@testhostname',
              'testrundebug',
            ],
            forwardPortCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              '-o',
              'ExitOnForwardFailure=yes',
              '-L',
              r'127.0.0.1:${hostPort}:127.0.0.1:${devicePort}',
              'testuser@testhostname',
              "echo 'Port forwarding success'; read",
            ],
            forwardPortSuccessRegex: RegExp('Port forwarding success'),
            screenshotCommand: const <String>[
              'ssh',
              '-o',
              'BatchMode=yes',
              'testuser@testhostname',
              'testscreenshot',
            ],
          ),
        ),
      );
    });
  });
}

/// Fake [VisualStudio] for tests that do not exercise Visual Studio detection.
class _FakeVisualStudio extends Fake implements VisualStudio {}

/// Concrete test implementation of [CustomDeviceContext].
class _TestCustomDeviceContext({
  @override required final Analytics analytics,
  @override required final Artifacts artifacts,
  @override required final BuildSystem buildSystem,
  @override required final BuildTargets buildTargets,
  @override required final Cache cache,
  @override required final Config config,
  @override required final FeatureFlags featureFlags,
  @override required final FileSystem fs,
  @override required final FlutterProjectFactory projectFactory,
  @override required final FlutterVersion flutterVersion,
  @override required final Logger logger,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
  @override required final ProcessUtils processUtils,
  @override required final VisualStudio visualStudio,
}) implements CustomDeviceContext;

CustomDeviceContext _createCustomDeviceContext({required ProcessManager processManager}) {
  final FileSystem fs = MemoryFileSystem.test();
  final Logger logger = BufferLogger.test();
  final config = Config.test();
  return _TestCustomDeviceContext(
    analytics: const NoOpAnalytics(),
    artifacts: Artifacts.test(fileSystem: fs),
    buildSystem: TestBuildSystem.all(BuildResult(success: true)),
    buildTargets: const NoOpBuildTargets(),
    cache: Cache.test(processManager: FakeProcessManager.any(), fileSystem: fs),
    config: config,
    featureFlags: TestFeatureFlags(areCustomDevicesEnabled: true),
    fs: fs,
    projectFactory: FlutterProjectFactory(fileSystem: fs, logger: logger, config: config),
    flutterVersion: FakeFlutterVersion(),
    logger: logger,
    platform: FakePlatform(),
    processManager: processManager,
    processUtils: ProcessUtils(processManager: processManager, logger: logger),
    visualStudio: _FakeVisualStudio(),
  );
}
