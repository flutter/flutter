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
      await expectLater(
        launchAppHandler(<String, Object?>{
          DeviceService.appIdParam: 'test_app',
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'debug',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: 'unknown_device',
          DeviceService.executableUriParam: 'file:///nonexistent/app',
          DeviceService.prebuiltApplicationParam: true,
        }),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Unknown device "unknown_device".'),
          ),
        ),
      );
      await expectLater(
        launchAppHandler(<String, Object?>{
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'debug',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
          DeviceService.executableUriParam: 'file:///nonexistent/app',
        }),
        _throwsInvalidParams('Missing required "${DeviceService.appIdParam}" (expected String).'),
      );
      await expectLater(
        launchAppHandler(<String, Object?>{
          DeviceService.appIdParam: '',
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'debug',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
          DeviceService.executableUriParam: 'file:///nonexistent/app',
        }),
        _throwsInvalidParams('Parameter "${DeviceService.appIdParam}" must not be empty.'),
      );
      await expectLater(
        launchAppHandler(<String, Object?>{
          DeviceService.appIdParam: 'test_app',
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'debug',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
          DeviceService.executableUriParam: 'file:///nonexistent/app',
          DeviceService.prebuiltApplicationParam: 'not_a_bool',
        }),
        _throwsInvalidParams(
          'Invalid "${DeviceService.prebuiltApplicationParam}": expected bool, got String.',
        ),
      );

      await expectLater(
        launchAppHandler(<String, Object?>{}),
        _throwsInvalidParams(
          'Missing required "${DeviceService.deviceIdParam}" (expected String).',
        ),
      );
      await expectLater(
        launchAppHandler(<String, Object?>{
          DeviceService.appIdParam: 'test_app',
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'debug',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
          DeviceService.executableUriParam: 'relative/path/app',
        }),
        _throwsInvalidParams('Invalid "${DeviceService.executableUriParam}"'),
      );
      await expectLater(
        launchAppHandler(<String, Object?>{
          DeviceService.appIdParam: 'test_app',
          DeviceService.debuggingOptionsParam: <String, Object?>{
            'buildMode': 'debug',
            'debuggingEnabled': true,
          },
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
          DeviceService.executableUriParam: 'file:///',
        }),
        _throwsInvalidParams('Invalid "${DeviceService.executableUriParam}"'),
      );
      await expectLater(
        launchAppHandler(<String, Object?>{
          DeviceService.appIdParam: 'test_app',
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
        isNull,
      );
      await expectLater(
        stopAppHandler(<String, Object?>{
          DeviceService.appIdParam: '',
          DeviceService.deviceIdParam: LinuxDeviceService.customLinuxDeviceId,
        }),
        _throwsInvalidParams('Parameter "${DeviceService.appIdParam}" must not be empty.'),
      );
      await expectLater(
        stopAppHandler(<String, Object?>{DeviceService.deviceIdParam: 'unknown_device'}),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Unknown device "unknown_device".'),
          ),
        ),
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
      final envCaptureFile = File('${tempDir.path}/captured_env.txt');
      scriptFile.writeAsStringSync('''
#!/bin/sh
echo "ARGS=\$*" > "${envCaptureFile.path}"
echo "SWITCHES=\$FLUTTER_ENGINE_SWITCHES" >> "${envCaptureFile.path}"
echo "SWITCH_1=\$FLUTTER_ENGINE_SWITCH_1" >> "${envCaptureFile.path}"
echo "SWITCH_2=\$FLUTTER_ENGINE_SWITCH_2" >> "${envCaptureFile.path}"
echo "The Dart VM service is listening on http://127.0.0.1:41187/wXxrm1n2GUI=/"
exec sleep 30
''');
      await Process.run('chmod', <String>['+x', scriptFile.path]);

      final service = LinuxDeviceService();
      addTearDown(service.shutdown);

      await service.launchApp(
        appId: 'fake_app.sh',
        debuggingOptions: const ExtensionDebuggingOptions(
          buildMode: .debug,
          dartEntrypointArgs: <String>['--entry-arg', 'value'],
          debuggingEnabled: true,
          engineSwitches: <String>['enable-dart-profiling=true', 'start-paused=true'],
        ),
        deviceId: LinuxDeviceService.customLinuxDeviceId,
        executableUri: scriptFile.absolute.uri,
        prebuiltApplication: true,
      );

      final Uri? vmServiceUri = await service.getVmServiceUri(
        deviceId: LinuxDeviceService.customLinuxDeviceId,
      );
      expect(vmServiceUri, Uri.parse('http://127.0.0.1:41187/wXxrm1n2GUI=/'));
      final String capturedEnv = envCaptureFile.readAsStringSync();
      expect(capturedEnv, contains('ARGS=--entry-arg value'));
      expect(capturedEnv, contains('SWITCHES=2'));
      expect(capturedEnv, contains('SWITCH_1=enable-dart-profiling=true'));
      expect(capturedEnv, contains('SWITCH_2=start-paused=true'));

      // Stopping a different appId leaves the active process running.
      await service.stopApp(appId: 'other_app', deviceId: LinuxDeviceService.customLinuxDeviceId);
      expect(
        await service.getVmServiceUri(deviceId: LinuxDeviceService.customLinuxDeviceId),
        Uri.parse('http://127.0.0.1:41187/wXxrm1n2GUI=/'),
      );

      await service.stopApp(appId: 'fake_app.sh', deviceId: LinuxDeviceService.customLinuxDeviceId);
      expect(
        await service.getVmServiceUri(deviceId: LinuxDeviceService.customLinuxDeviceId),
        isNull,
      );

      // Also supports launching from a directory bundle URI (`bundle/<appId>`).
      final bundleDir = Directory('${tempDir.path}/bundle')..createSync();
      final bundledExecutable = File('${bundleDir.path}/my_bundled_app')
        ..writeAsStringSync('''
#!/bin/sh
echo "The Dart VM service is listening on http://[::1]:51234/"
exec sleep 30
''');
      await Process.run('chmod', <String>['+x', bundledExecutable.path]);

      // Directory bundle launch rejects appId containing path traversal or separators.
      await expectLater(
        service.launchApp(
          appId: '../fake_app.sh',
          debuggingOptions: const ExtensionDebuggingOptions(
            buildMode: .debug,
            debuggingEnabled: true,
          ),
          deviceId: LinuxDeviceService.customLinuxDeviceId,
          executableUri: bundleDir.absolute.uri,
        ),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Invalid application identifier "../fake_app.sh"'),
          ),
        ),
      );

      await service.launchApp(
        appId: 'my_bundled_app',
        debuggingOptions: const ExtensionDebuggingOptions(
          buildMode: .debug,
          debuggingEnabled: true,
        ),
        deviceId: LinuxDeviceService.customLinuxDeviceId,
        executableUri: bundleDir.absolute.uri,
      );
      expect(
        await service.getVmServiceUri(deviceId: LinuxDeviceService.customLinuxDeviceId),
        Uri.parse('http://[::1]:51234/'),
      );

      // Missing executable inside directory bundle does not produce a double slash.
      await expectLater(
        service.launchApp(
          appId: 'missing_app',
          debuggingOptions: const ExtensionDebuggingOptions(
            buildMode: .debug,
            debuggingEnabled: true,
          ),
          deviceId: LinuxDeviceService.customLinuxDeviceId,
          executableUri: bundleDir.absolute.uri,
        ),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            'Application executable does not exist: ${bundleDir.path}/missing_app',
          ),
        ),
      );

      // Host-bearing UNC file URIs fail cleanly with ToolExtensionException on POSIX.
      await expectLater(
        service.launchApp(
          appId: 'test_app',
          debuggingOptions: const ExtensionDebuggingOptions(
            buildMode: .debug,
            debuggingEnabled: true,
          ),
          deviceId: LinuxDeviceService.customLinuxDeviceId,
          executableUri: Uri.parse('file://server/share/app'),
        ),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('Invalid executable URI'),
          ),
        ),
      );

      // Stopping an already-exited process cleans up state without throwing and allows relaunch.
      final shortLivedScript = File('${tempDir.path}/quick_exit.sh')
        ..writeAsStringSync('#!/bin/sh\nexit 0\n');
      await Process.run('chmod', <String>['+x', shortLivedScript.path]);
      await service.launchApp(
        appId: 'quick_exit.sh',
        debuggingOptions: const ExtensionDebuggingOptions(
          buildMode: .release,
          debuggingEnabled: false,
        ),
        deviceId: LinuxDeviceService.customLinuxDeviceId,
        executableUri: shortLivedScript.absolute.uri,
      );
      await service.stopApp(
        appId: 'quick_exit.sh',
        deviceId: LinuxDeviceService.customLinuxDeviceId,
      );
      await service.launchApp(
        appId: 'quick_exit.sh',
        debuggingOptions: const ExtensionDebuggingOptions(
          buildMode: .release,
          debuggingEnabled: false,
        ),
        deviceId: LinuxDeviceService.customLinuxDeviceId,
        executableUri: shortLivedScript.absolute.uri,
      );
      await service.stopApp(deviceId: LinuxDeviceService.customLinuxDeviceId);
    }, skip: !Platform.isLinux && !Platform.isMacOS); // [intended] Uses POSIX shell script.
  });
}
