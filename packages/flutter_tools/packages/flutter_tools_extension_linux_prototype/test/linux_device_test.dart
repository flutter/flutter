// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension_linux_prototype/src/build.dart';
import 'package:flutter_tools_extension_linux_prototype/src/device.dart';
import 'package:test/test.dart';

const int _invalidParamsErrorCode = -32602;

Matcher _throwsInvalidParams(String message) => throwsA(
  isA<Exception>()
      .having((Exception e) => e.toString(), 'code', contains('$_invalidParamsErrorCode'))
      .having((Exception e) => e.toString(), 'message', contains(message)),
);

void main() {
  group('LinuxDeviceService', () {
    test('getDevices returns prototype custom linux device', () async {
      final service = LinuxDeviceService();
      final List<TargetDevice> devices = await service.getDevices();

      expect(devices, hasLength(1));
      final TargetDevice device = devices.first;
      expect(device.id, LinuxDeviceService.customLinuxDeviceId);
      expect(device.name, 'Linux Custom Extension Prototype Device');
      expect(device.category, Category.desktop);
      expect(device.buildTarget, LinuxBuildService.customLinuxBuildTargetName);
      expect(device.targetPlatform, 'linux-x64');
      expect(device.sdkNameAndVersion, 'Custom Linux 1.0.0');
      expect(device.ephemeral, isFalse);
      expect(device.isSupported, isTrue);
      expect(device.supportsInstall, isTrue);
    });

    test(
      'resolveApplication resolves CMake BINARY_NAME, custom buildDirectory, and prebuilt binary',
      () async {
        final Directory tempDir = Directory.systemTemp.createTempSync('linux_device_resolve_test.');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final Uri customBuildDirUri = tempDir.uri.resolve('custom_out/');
        final project = ExtensionFlutterProject(
          appName: 'pubspec_app',
          buildDirectory: customBuildDirUri,
          directory: tempDir.uri,
        );
        final service = LinuxDeviceService();

        // Unknown device returns null.
        expect(
          await service.resolveApplication(
            ExtensionApplicationResolutionContext(
              buildMode: .release,
              deviceId: 'unknown_device',
              project: project,
            ),
          ),
          isNull,
        );

        // Without linux/CMakeLists.txt, returns null.
        expect(
          await service.resolveApplication(
            ExtensionApplicationResolutionContext(
              buildMode: .release,
              deviceId: LinuxDeviceService.customLinuxDeviceId,
              project: project,
            ),
          ),
          isNull,
        );

        // With linux/CMakeLists.txt defining BINARY_NAME, resolves binaryName and expected bundleUri (or prebuilt URI).
        final Uri prebuiltUri = tempDir.uri.resolve('prebuilt.bin');
        final linuxDir = Directory.fromUri(tempDir.uri.resolve('linux'))..createSync();
        File('${linuxDir.path}/CMakeLists.txt')
            .writeAsStringSync('set(BINARY_NAME "custom_runner_bin")\n');

        expect(
          await service.resolveApplication(
            ExtensionApplicationResolutionContext(
              applicationBinaryUri: prebuiltUri,
              buildMode: .release,
              deviceId: LinuxDeviceService.customLinuxDeviceId,
              project: project,
            ),
          ),
          ExtensionApplicationPackage(appId: 'custom_runner_bin', bundleUri: prebuiltUri),
        );

        expect(
          await service.resolveApplication(
            ExtensionApplicationResolutionContext(
              buildMode: .release,
              deviceId: LinuxDeviceService.customLinuxDeviceId,
              project: project,
            ),
          ),
          ExtensionApplicationPackage(
            appId: 'custom_runner_bin',
            bundleUri: customBuildDirUri.resolve(
              'linux_extension/x64/release/bundle/custom_runner_bin',
            ),
          ),
        );
      },
    );

    test('installApp, isAppInstalled, and uninstallApp mirror DesktopDevice behavior', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync('linux_device_install_test.');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final bundleFile = File('${tempDir.path}/app_bundle')..writeAsStringSync('binary');
      final bundleDir = Directory('${tempDir.path}/dir_bundle.app')..createSync();
      final service = LinuxDeviceService();

      final Uri missingBundleUri = tempDir.uri.resolve('missing_bundle');
      await expectLater(
        service.installApp(
          bundleUri: missingBundleUri,
          deviceId: LinuxDeviceService.customLinuxDeviceId,
        ),
        throwsA(
          isA<ToolExtensionException>()
              .having(
                (ToolExtensionException e) => e.code,
                'code',
                ToolExtensionException.domainErrorCode,
              )
              .having(
                (ToolExtensionException e) => e.message,
                'message',
                'Application bundle does not exist: ${missingBundleUri.toFilePath()}',
              ),
        ),
      );
      await expectLater(
        service.installApp(bundleUri: bundleFile.uri, deviceId: 'unknown_device'),
        throwsUnsupportedError,
      );
      await service.installApp(
        bundleUri: bundleFile.uri,
        deviceId: LinuxDeviceService.customLinuxDeviceId,
        prebuiltApplication: true,
      );
      await service.installApp(
        bundleUri: bundleDir.uri,
        deviceId: LinuxDeviceService.customLinuxDeviceId,
        prebuiltApplication: true,
      );

      expect(
        await service.isAppInstalled(
          appId: 'test_app',
          deviceId: LinuxDeviceService.customLinuxDeviceId,
        ),
        isTrue,
      );
      await expectLater(
        service.isAppInstalled(appId: 'test_app', deviceId: 'unknown_device'),
        throwsUnsupportedError,
      );

      await service.uninstallApp(
        appId: 'test_app',
        deviceId: LinuxDeviceService.customLinuxDeviceId,
      );
      await expectLater(
        service.uninstallApp(appId: 'test_app', deviceId: 'unknown_device'),
        throwsUnsupportedError,
      );
    });

    test('isSupportedForProject checks for linux/ directory and matching deviceId', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync('linux_device_test.');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final project = ExtensionFlutterProject(
        appName: 'test_app',
        buildDirectory: tempDir.uri.resolve('build/'),
        directory: Uri.directory(tempDir.path),
      );
      final service = LinuxDeviceService();

      expect(
        await service.isSupportedForProject(
          deviceId: LinuxDeviceService.customLinuxDeviceId,
          project: project,
        ),
        isFalse,
      );

      Directory.fromUri(tempDir.uri.resolve('linux')).createSync();
      expect(
        await service.isSupportedForProject(
          deviceId: LinuxDeviceService.customLinuxDeviceId,
          project: project,
        ),
        isTrue,
      );

      expect(
        await service.isSupportedForProject(deviceId: 'unknown_device', project: project),
        isFalse,
      );
    });

    test('initialize registers RPC handlers and validates parameters', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync('linux_device_rpc_test.');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      Directory.fromUri(tempDir.uri.resolve('linux')).createSync();

      final service = LinuxDeviceService();
      final Map<String, ExtensionRpcHandler> handlers = await service.initialize();
      final ExtensionRpcHandler isSupportedHandler = handlers['isSupportedForProject']!;

      final project = ExtensionFlutterProject(
        appName: 'test_app',
        buildDirectory: tempDir.uri.resolve('build/'),
        directory: tempDir.uri,
      );
      expect(
        await isSupportedHandler(<String, Object?>{
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
          DeviceService.projectParam: project.toMap(),
        }),
        isTrue,
      );

      for (final (Map<String, Object?> invalidParams, String expectedMessage)
          in <(Map<String, Object?>, String)>[
            (
              const <String, Object?>{},
              'Missing required "${DeviceService.deviceIdParam}" (expected String).',
            ),
            (
              <String, Object?>{
                DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
                DeviceService.projectParam: const <String, Object?>{},
              },
              'Missing required "${ExtensionFlutterProject.appNameKey}" (expected String).',
            ),
            (
              <String, Object?>{
                DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
                DeviceService.projectParam: <String, Object?>{
                  ExtensionFlutterProject.appNameKey: 'test_app',
                  ExtensionFlutterProject.buildDirectoryKey: 'relative/build/',
                  ExtensionFlutterProject.directoryKey: tempDir.uri.toString(),
                },
              },
              'Invalid "${ExtensionFlutterProject.buildDirectoryKey}": expected trailing-slash-terminated absolute file: URI.',
            ),
            (
              <String, Object?>{
                DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
                DeviceService.projectParam: <String, Object?>{
                  ExtensionFlutterProject.appNameKey: 'test_app',
                  ExtensionFlutterProject.buildDirectoryKey: 'https://example.com/build/',
                  ExtensionFlutterProject.directoryKey: tempDir.uri.toString(),
                },
              },
              'Invalid "${ExtensionFlutterProject.buildDirectoryKey}": expected trailing-slash-terminated absolute file: URI.',
            ),
            (
              <String, Object?>{
                DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
                DeviceService.projectParam: <String, Object?>{
                  ExtensionFlutterProject.appNameKey: 'test_app',
                  ExtensionFlutterProject.buildDirectoryKey: tempDir.uri
                      .resolve('build/')
                      .toString(),
                  ExtensionFlutterProject.directoryKey: tempDir.uri.toString(),
                  ExtensionFlutterProject.isModuleKey: 'not_a_bool',
                },
              },
              'Invalid "${ExtensionFlutterProject.isModuleKey}": expected bool, got String.',
            ),
          ]) {
        await expectLater(
          isSupportedHandler(invalidParams),
          throwsA(
            isA<Exception>()
                .having((Exception e) => e.toString(), 'code', contains('-32602'))
                .having((Exception e) => e.toString(), 'message', contains(expectedMessage)),
          ),
        );
      }

      final ExtensionRpcHandler resolveApplicationHandler = handlers['resolveApplication']!;
      await expectLater(
        resolveApplicationHandler(const <String, Object?>{}),
        _throwsInvalidParams('Missing required "${DeviceService.deviceIdParam}"'),
      );

      final ExtensionRpcHandler launchAppHandler = handlers['launchApp']!;
      expect(
        await launchAppHandler(<String, Object?>{
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'debug',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: 'unknown_device',
          DeviceService.executableUriParam: 'file:///nonexistent/app',
        }),
        isFalse,
      );
      expect(
        await launchAppHandler(<String, Object?>{
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'debug',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: 'unknown_device',
          DeviceService.executableUriParam: 'file:///nonexistent/MyApp.app/',
        }),
        isFalse,
      );
      await expectLater(
        launchAppHandler(<String, Object?>{}),
        _throwsInvalidParams(
          'Missing required "${DeviceService.deviceIdParam}" (expected String).',
        ),
      );
      await expectLater(
        launchAppHandler(<String, Object?>{
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'debug',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
          DeviceService.executableUriParam: 'relative/path/app',
        }),
        _throwsInvalidParams(
          'Invalid "${DeviceService.executableUriParam}": must be a non-root absolute "file:" URI.',
        ),
      );
      await expectLater(
        launchAppHandler(<String, Object?>{
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'invalid_mode',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
          DeviceService.executableUriParam: 'file:///nonexistent/app',
        }),
        _throwsInvalidParams(
          'Invalid "${DeviceService.debuggingOptionsParam}" parameter for ${DeviceService.launchAppMethod}',
        ),
      );

      final ExtensionRpcHandler getVmServiceUriHandler = handlers['getVmServiceUri']!;
      expect(
        await getVmServiceUriHandler(<String, Object?>{
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
        }),
        equals(<String, Object?>{DeviceService.vmServiceUriKey: null}),
      );
      await expectLater(
        getVmServiceUriHandler(<String, Object?>{}),
        _throwsInvalidParams(
          'Missing required "${DeviceService.deviceIdParam}" (expected String).',
        ),
      );

      final ExtensionRpcHandler stopAppHandler = handlers['stopApp']!;
      expect(
        await stopAppHandler(<String, Object?>{
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
        }),
        isFalse,
      );
      await expectLater(
        stopAppHandler(<String, Object?>{}),
        _throwsInvalidParams(
          'Missing required "${DeviceService.deviceIdParam}" (expected String).',
        ),
      );

      final ExtensionRpcHandler uninstallAppHandler = handlers['uninstallApp']!;
      final ExtensionRpcHandler isAppInstalledHandler = handlers['isAppInstalled']!;
      for (final handler in <ExtensionRpcHandler>[uninstallAppHandler, isAppInstalledHandler]) {
        await expectLater(
          handler(<String, Object?>{
            DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
          }),
          _throwsInvalidParams('Missing required "${DeviceService.appIdParam}" (expected String).'),
        );
      }
    });

    test('launchApp, getVmServiceUri, and stopApp manage process lifecycle and parse VM Service URI with base64url padding', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync('linux_device_launch_test.');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final scriptFile = File('${tempDir.path}/fake_app.sh');
      scriptFile.writeAsStringSync('''
#!/bin/sh
echo "The Dart VM service is listening on http://127.0.0.1:41187/wXxrm1n2GUI=/"
exec sleep 30
''');
      await Process.run('chmod', <String>['+x', scriptFile.path]);

      final service = LinuxDeviceService();
      addTearDown(service.shutdown);

      final bool launched = await service.launchApp(
        debuggingOptions: const ExtensionDebuggingOptions(
          buildMode: .debug,
          debuggingEnabled: true,
        ),
        deviceId: LinuxDeviceService.customLinuxDeviceId,
        executableUri: scriptFile.absolute.uri,
      );
      expect(launched, isTrue);

      final Uri? vmServiceUri = await service.getVmServiceUri(
        deviceId: LinuxDeviceService.customLinuxDeviceId,
      );
      expect(vmServiceUri, Uri.parse('http://127.0.0.1:41187/wXxrm1n2GUI=/'));

      final bool stopped = await service.stopApp(deviceId: LinuxDeviceService.customLinuxDeviceId);
      expect(stopped, isTrue);
      expect(
        await service.getVmServiceUri(deviceId: LinuxDeviceService.customLinuxDeviceId),
        isNull,
      );

      scriptFile.writeAsStringSync('''
#!/bin/sh
echo "The Dart VM service is listening on http://[::1]:51234/"
exec sleep 30
''');
      expect(
        await service.launchApp(
          debuggingOptions: const ExtensionDebuggingOptions(
            buildMode: .debug,
            debuggingEnabled: true,
          ),
          deviceId: LinuxDeviceService.customLinuxDeviceId,
          executableUri: scriptFile.absolute.uri,
        ),
        isTrue,
      );
      expect(
        await service.getVmServiceUri(deviceId: LinuxDeviceService.customLinuxDeviceId),
        Uri.parse('http://[::1]:51234/'),
      );
    }, skip: !Platform.isLinux && !Platform.isMacOS); // [intended] Uses POSIX shell script.
  });
}
