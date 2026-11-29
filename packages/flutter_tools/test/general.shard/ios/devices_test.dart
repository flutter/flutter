// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' as io;

import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/device_port_forwarder.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/application_package.dart';
import 'package:flutter_tools/src/ios/core_devices.dart';
import 'package:flutter_tools/src/ios/devices.dart';
import 'package:flutter_tools/src/ios/ios_deploy.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/ios/iproxy.dart';
import 'package:flutter_tools/src/ios/mac.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/xcode_debug.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/xcdevice.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/mdns_discovery.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

void main() {
  final macPlatform = FakePlatform(operatingSystem: 'macos');
  final linuxPlatform = FakePlatform();
  final windowsPlatform = FakePlatform(operatingSystem: 'windows');

  group('IOSDevice', () {
    final unsupportedPlatforms = <Platform>[linuxPlatform, windowsPlatform];
    late Cache cache;
    late Logger logger;
    late IOSDeploy iosDeploy;
    late IMobileDevice iMobileDevice;
    late FileSystem fileSystem;
    late IOSCoreDeviceControl coreDeviceControl;
    late IOSCoreDeviceLauncher coreDeviceLauncher;
    late XcodeDebug xcodeDebug;

    setUp(() {
      final artifacts = Artifacts.test();
      cache = Cache.test(processManager: FakeProcessManager.any());
      logger = BufferLogger.test();
      fileSystem = MemoryFileSystem.test();
      iosDeploy = IOSDeploy(
        context: _createIOSDeployContext(
          artifacts: artifacts,
          cache: cache,
          logger: logger,
          platform: macPlatform,
          processManager: FakeProcessManager.any(),
        ),
      );
      iMobileDevice = IMobileDevice(
        artifacts: artifacts,
        cache: cache,
        logger: logger,
        processManager: FakeProcessManager.any(),
      );
      coreDeviceControl = FakeIOSCoreDeviceControl();
      coreDeviceLauncher = FakeIOSCoreDeviceLauncher();
      xcodeDebug = FakeXcodeDebug();
    });

    test('successfully instantiates on Mac OS', () async {
      final device = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        sdkVersion: '13.3',
        cpuArch: .arm64,
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      );
      expect(await device.isSupported(), isTrue);
    });

    group('shouldAttachLLDBDebugger', () {
      test('returns expected values for different BuildInfo and options', () {
        final device = IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: coreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          sdkVersion: '13.3',
          cpuArch: .arm64,
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: false,
        );

        expect(device.shouldAttachLLDBDebugger(DebuggingOptions.enabled(BuildInfo.debug)), isTrue);
        expect(
          device.shouldAttachLLDBDebugger(
            DebuggingOptions.enabled(BuildInfo.profile, iosProfileDebugger: true),
          ),
          isTrue,
        );
        expect(
          device.shouldAttachLLDBDebugger(DebuggingOptions.enabled(BuildInfo.profile)),
          isFalse,
        );
        expect(
          device.shouldAttachLLDBDebugger(
            DebuggingOptions.enabled(BuildInfo.profile, iosProfileDebugger: false),
          ),
          isFalse,
        );
        expect(
          device.shouldAttachLLDBDebugger(DebuggingOptions.enabled(BuildInfo.release)),
          isFalse,
        );
      });
    });

    test('32-bit devices are unsupported', () async {
      final device = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        cpuArch: .armv7,
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      );
      expect(await device.isSupported(), isFalse);
    });

    test('parses major version', () {
      expect(
        IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: coreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          cpuArch: .arm64,
          sdkVersion: '1.0.0',
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: false,
        ).majorSdkVersion,
        1,
      );
      expect(
        IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: coreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          cpuArch: .arm64,
          sdkVersion: '13.1.1',
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: false,
        ).majorSdkVersion,
        13,
      );
      expect(
        IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: coreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          cpuArch: .arm64,
          sdkVersion: '10',
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: false,
        ).majorSdkVersion,
        10,
      );
      expect(
        IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: coreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          cpuArch: .arm64,
          sdkVersion: '0',
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: false,
        ).majorSdkVersion,
        0,
      );
      expect(
        IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: coreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          cpuArch: .arm64,
          sdkVersion: 'bogus',
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: false,
        ).majorSdkVersion,
        0,
      );
    });

    test('parses sdk version', () {
      Version? sdkVersion = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        cpuArch: .arm64,
        sdkVersion: '13.3.1',
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      ).sdkVersion;
      var expectedVersion = Version(13, 3, 1, text: '13.3.1');
      expect(sdkVersion, isNotNull);
      expect(sdkVersion!.toString(), expectedVersion.toString());
      expect(sdkVersion.compareTo(expectedVersion), 0);

      sdkVersion = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        cpuArch: .arm64,
        sdkVersion: '13.3.1 (20ADBC)',
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      ).sdkVersion;
      expectedVersion = Version(13, 3, 1, text: '13.3.1 (20ADBC)');
      expect(sdkVersion, isNotNull);
      expect(sdkVersion!.toString(), expectedVersion.toString());
      expect(sdkVersion.compareTo(expectedVersion), 0);

      sdkVersion = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        cpuArch: .arm64,
        sdkVersion: '16.4.1(a) (20ADBC)',
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      ).sdkVersion;
      expectedVersion = Version(16, 4, 1, text: '16.4.1(a) (20ADBC)');
      expect(sdkVersion, isNotNull);
      expect(sdkVersion!.toString(), expectedVersion.toString());
      expect(sdkVersion.compareTo(expectedVersion), 0);

      sdkVersion = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        cpuArch: .arm64,
        sdkVersion: '0',
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      ).sdkVersion;
      expectedVersion = Version(0, 0, 0, text: '0');
      expect(sdkVersion, isNotNull);
      expect(sdkVersion!.toString(), expectedVersion.toString());
      expect(sdkVersion.compareTo(expectedVersion), 0);

      sdkVersion = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        cpuArch: .arm64,
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      ).sdkVersion;
      expect(sdkVersion, isNull);

      sdkVersion = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        cpuArch: .arm64,
        sdkVersion: 'bogus',
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      ).sdkVersion;
      expect(sdkVersion, isNull);
    });

    test('has build number in sdkNameAndVersion', () async {
      final device = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        sdkVersion: '13.3 17C54',
        cpuArch: .arm64,
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      );

      expect(await device.sdkNameAndVersion, 'iOS 13.3 17C54');
    });

    test('Supports debug, profile, and release modes', () {
      final device = IOSDevice(
        'device-123',
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: fileSystem,
          logger: logger,
          platform: macPlatform,
        ),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        name: 'iPhone 1',
        sdkVersion: '13.3',
        cpuArch: .arm64,
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      );

      expect(device.supportsRuntimeMode(BuildMode.debug), true);
      expect(device.supportsRuntimeMode(BuildMode.profile), true);
      expect(device.supportsRuntimeMode(BuildMode.release), true);
      expect(device.supportsRuntimeMode(BuildMode.jitRelease), false);
    });

    for (final platform in unsupportedPlatforms) {
      test('throws UnsupportedError exception if instantiated on ${platform.operatingSystem}', () {
        expect(() {
          IOSDevice(
            'device-123',
            iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
            context: _createIOSDeviceContext(
              featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
              analytics: FakeAnalytics(),
              cocoaPods: FakeCocoaPods(),
              xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
              mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
                analytics: const NoOpAnalytics(),
                logger: logger,
                platform: macPlatform,
              ),
              templateRenderer: FakeTemplateRenderer(),
              xcode: FakeXcode(),
              fs: fileSystem,
              logger: logger,
              platform: platform,
            ),
            iosDeploy: iosDeploy,
            iMobileDevice: iMobileDevice,
            coreDeviceControl: coreDeviceControl,
            coreDeviceLauncher: coreDeviceLauncher,
            xcodeDebug: xcodeDebug,
            name: 'iPhone 1',
            sdkVersion: '13.3',
            cpuArch: .arm64,
            connectionInterface: DeviceConnectionInterface.attached,
            isConnected: true,
            isPaired: true,
            devModeEnabled: true,
            isCoreDevice: false,
          );
        }, throwsAssertionError);
      });
    }

    group('.dispose()', () {
      late IOSDevice device;
      late FakeIOSApp appPackage1;
      late FakeIOSApp appPackage2;
      late IOSDeviceLogReader logReader1;
      late IOSDeviceLogReader logReader2;
      late FakeProcess process1;
      late FakeProcess process2;
      late FakeProcess process3;
      late IOSDevicePortForwarder portForwarder;
      late ForwardedPort forwardedPort;
      late Cache cache;
      late Logger logger;
      late IOSDeploy iosDeploy;
      late FileSystem fileSystem;
      late IProxy iproxy;

      IOSDevicePortForwarder createPortForwarder(ForwardedPort forwardedPort, IOSDevice device) {
        iproxy = IProxy.test(logger: logger, processManager: FakeProcessManager.any());
        final portForwarder = IOSDevicePortForwarder(
          id: device.id,
          logger: logger,
          operatingSystemUtils: OperatingSystemUtils(
            fileSystem: fileSystem,
            logger: logger,
            platform: FakePlatform(operatingSystem: 'macos'),
            processManager: FakeProcessManager.any(),
          ),
          iproxy: iproxy,
        );
        portForwarder.addForwardedPorts(<ForwardedPort>[forwardedPort]);
        return portForwarder;
      }

      IOSDeviceLogReader createLogReader(IOSDevice device, IOSApp appPackage, Process process) {
        final logReader = IOSDeviceLogReader.create(
          device: device,
          app: appPackage,
          iMobileDevice: IMobileDevice.test(processManager: FakeProcessManager.any()),
          xcode: FakeXcode(),
        );
        logReader.idevicesyslogProcess = process;
        return logReader;
      }

      setUp(() {
        appPackage1 = FakeIOSApp('flutterApp1');
        appPackage2 = FakeIOSApp('flutterApp2');
        process1 = FakeProcess();
        process2 = FakeProcess();
        process3 = FakeProcess();
        forwardedPort = ForwardedPort.withContext(123, 456, process3);
        cache = Cache.test(processManager: FakeProcessManager.any());
        fileSystem = MemoryFileSystem.test();
        logger = BufferLogger.test();
        iosDeploy = IOSDeploy(
          context: _createIOSDeployContext(
            artifacts: Artifacts.test(),
            cache: cache,
            logger: logger,
            platform: macPlatform,
            processManager: FakeProcessManager.any(),
          ),
        );
      });

      test('kills all log readers & port forwarders', () async {
        device = IOSDevice(
          '123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: coreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          sdkVersion: '13.3',
          cpuArch: .arm64,
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: false,
        );
        logReader1 = createLogReader(device, appPackage1, process1);
        logReader2 = createLogReader(device, appPackage2, process2);
        portForwarder = createPortForwarder(forwardedPort, device);
        device.setLogReader(appPackage1, logReader1);
        device.setLogReader(appPackage2, logReader2);
        device.portForwarder = portForwarder;

        await device.dispose();

        expect(process1.killed, true);
        expect(process2.killed, true);
        expect(process3.killed, true);
      });
    });

    group('screenshot', () {
      late FakeIOSCoreDeviceControl fakeCoreDeviceControl;
      late IOSDevice device;
      late File outputFile;

      setUp(() {
        fakeCoreDeviceControl = coreDeviceControl as FakeIOSCoreDeviceControl;
        outputFile = fileSystem.file('screenshot.png');
      });

      test('supportsScreenshot is false on CoreDevice with Xcode < 27', () async {
        device = IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(currentVersion: Version(15, 0, 0)),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: fakeCoreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          sdkVersion: '17.0',
          cpuArch: CpuArch.arm64,
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: true,
        );

        expect(device.supportsScreenshot, isFalse);
      });

      test(
        'supportsScreenshot is true on CoreDevice with Xcode 27+ and devicectl installed',
        () async {
          final fakeXcode = FakeXcode(currentVersion: Version(27, 0, 0));
          device = IOSDevice(
            'device-123',
            iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
            context: _createIOSDeviceContext(
              featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
              analytics: FakeAnalytics(),
              cocoaPods: FakeCocoaPods(),
              xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
              mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
                analytics: const NoOpAnalytics(),
                logger: logger,
                platform: macPlatform,
              ),
              templateRenderer: FakeTemplateRenderer(),
              xcode: fakeXcode,
              fs: fileSystem,
              logger: logger,
              platform: macPlatform,
            ),
            iosDeploy: iosDeploy,
            iMobileDevice: iMobileDevice,
            coreDeviceControl: fakeCoreDeviceControl,
            coreDeviceLauncher: coreDeviceLauncher,
            xcodeDebug: xcodeDebug,
            name: 'iPhone 1',
            sdkVersion: '17.0',
            cpuArch: CpuArch.arm64,
            connectionInterface: DeviceConnectionInterface.attached,
            isConnected: true,
            isPaired: true,
            devModeEnabled: true,
            isCoreDevice: true,
          );

          fakeXcode.isDevicectlInstalled = true;
          expect(device.supportsScreenshot, isTrue);

          fakeXcode.isDevicectlInstalled = false;
          expect(device.supportsScreenshot, isFalse);
        },
      );

      test('takeScreenshot uses devicectl on CoreDevice with Xcode 27+', () async {
        device = IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(currentVersion: Version(27, 0, 0)),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: fakeCoreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          sdkVersion: '17.0',
          cpuArch: CpuArch.arm64,
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: true,
        );

        fakeCoreDeviceControl.takeScreenshotSuccess = true;
        await device.takeScreenshot(outputFile);

        fakeCoreDeviceControl.takeScreenshotSuccess = false;
        expect(() => device.takeScreenshot(outputFile), throwsToolExit());
      });

      test('takeScreenshot throws a ToolExit with actionable message when CoreDevice is locked/unreachable', () async {
        device = IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(currentVersion: Version(27, 0, 0)),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: fakeCoreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          sdkVersion: '17.0',
          cpuArch: CpuArch.arm64,
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: true,
        );

        fakeCoreDeviceControl.takeScreenshotException = Exception(
          'ERROR: A connection to this device could not be established. (com.apple.dt.CoreDeviceError error 4000 (0xFA0))',
        );
        expect(
          () => device.takeScreenshot(outputFile),
          throwsToolExit(
            message: 'Failed to establish a connection to the device. Please make sure the device is available and try again.',
          ),
        );
      });

      test('takeScreenshot throws ToolExit on CoreDevice with Xcode < 27', () async {
        device = IOSDevice(
          'device-123',
          iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
          context: _createIOSDeviceContext(
            featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
            analytics: FakeAnalytics(),
            cocoaPods: FakeCocoaPods(),
            xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
            mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
              analytics: const NoOpAnalytics(),
              logger: logger,
              platform: macPlatform,
            ),
            templateRenderer: FakeTemplateRenderer(),
            xcode: FakeXcode(currentVersion: Version(26, 0, 0)),
            fs: fileSystem,
            logger: logger,
            platform: macPlatform,
          ),
          iosDeploy: iosDeploy,
          iMobileDevice: iMobileDevice,
          coreDeviceControl: fakeCoreDeviceControl,
          coreDeviceLauncher: coreDeviceLauncher,
          xcodeDebug: xcodeDebug,
          name: 'iPhone 1',
          sdkVersion: '17.0',
          cpuArch: CpuArch.arm64,
          connectionInterface: DeviceConnectionInterface.attached,
          isConnected: true,
          isPaired: true,
          devModeEnabled: true,
          isCoreDevice: true,
        );

        expect(
          () => device.takeScreenshot(outputFile),
          throwsToolExit(message: 'flutter screenshot requires Xcode 27 or higher.'),
        );
      });
    });
  });

  group('polling', () {
    late FakeXcdevice xcdevice;
    late Cache cache;
    late FakeProcessManager fakeProcessManager;
    late BufferLogger logger;
    late IOSDeploy iosDeploy;
    late IMobileDevice iMobileDevice;
    late IOSWorkflow iosWorkflow;
    late IOSCoreDeviceControl coreDeviceControl;
    late IOSCoreDeviceLauncher coreDeviceLauncher;
    late XcodeDebug xcodeDebug;
    late IOSDevice device1;
    late IOSDevice device2;

    setUp(() {
      xcdevice = FakeXcdevice();
      final artifacts = Artifacts.test();
      cache = Cache.test(processManager: FakeProcessManager.any());
      logger = BufferLogger.test();
      iosWorkflow = FakeIOSWorkflow();
      fakeProcessManager = FakeProcessManager.any();
      iosDeploy = IOSDeploy(
        context: _createIOSDeployContext(
          artifacts: artifacts,
          cache: cache,
          logger: logger,
          platform: macPlatform,
          processManager: fakeProcessManager,
        ),
      );
      iMobileDevice = IMobileDevice(
        artifacts: artifacts,
        cache: cache,
        processManager: fakeProcessManager,
        logger: logger,
      );
      coreDeviceControl = FakeIOSCoreDeviceControl();
      coreDeviceLauncher = FakeIOSCoreDeviceLauncher();
      xcodeDebug = FakeXcodeDebug();

      final testFileSystem = MemoryFileSystem.test();

      device1 = IOSDevice(
        'd83d5bc53967baa0ee18626ba87b6254b2ab5418',
        name: 'Paired iPhone',
        sdkVersion: '13.3',
        cpuArch: .arm64,
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: testFileSystem,
          logger: logger,
          platform: macPlatform,
          processManager: fakeProcessManager,
        ),
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      );

      device2 = IOSDevice(
        '00008027-00192736010F802E',
        name: 'iPad Pro',
        sdkVersion: '13.3',
        cpuArch: .arm64,
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: testFileSystem,
          logger: logger,
          platform: macPlatform,
          processManager: fakeProcessManager,
        ),
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: true,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      );
    });

    test('start polling without Xcode', () async {
      final iosDevices = IOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = false;

      await iosDevices.startPolling();
      expect(xcdevice.getAvailableIOSDevicesCount, 0);
    });

    test('start polling', () async {
      final iosDevices = TestIOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = true;
      xcdevice.devices
        ..add(<IOSDevice>[])
        ..add(<IOSDevice>[device1, device2]);

      var addedCount = 0;
      final added = Completer<void>();
      iosDevices.onAdded.listen((Device device) {
        addedCount++;
        // 2 devices will be added.
        // Will throw over-completion if called more than twice.
        if (addedCount >= 2) {
          added.complete();
        }
      });

      final removed = Completer<void>();
      iosDevices.onRemoved.listen((Device device) {
        // Will throw over-completion if called more than once.
        removed.complete();
      });

      await iosDevices.startPolling();
      expect(xcdevice.getAvailableIOSDevicesCount, 1);

      expect(iosDevices.deviceNotifier.items, isEmpty);
      expect(xcdevice.deviceEventController.hasListener, isTrue);

      xcdevice.deviceEventController.add(
        XCDeviceEventNotification(
          XCDeviceEvent.attach,
          XCDeviceEventInterface.usb,
          'd83d5bc53967baa0ee18626ba87b6254b2ab5418',
        ),
      );
      await added.future;
      expect(iosDevices.deviceNotifier.items.length, 2);
      expect(iosDevices.deviceNotifier.items, contains(device1));
      expect(iosDevices.deviceNotifier.items, contains(device2));
      expect(iosDevices.eventsReceived, 1);

      iosDevices.resetEventCompleter();
      xcdevice.deviceEventController.add(
        XCDeviceEventNotification(
          XCDeviceEvent.attach,
          XCDeviceEventInterface.wifi,
          'd83d5bc53967baa0ee18626ba87b6254b2ab5418',
        ),
      );
      await iosDevices.receivedEvent.future;
      expect(iosDevices.deviceNotifier.items.length, 2);
      expect(iosDevices.deviceNotifier.items, contains(device1));
      expect(iosDevices.deviceNotifier.items, contains(device2));
      expect(iosDevices.eventsReceived, 2);

      iosDevices.resetEventCompleter();
      xcdevice.deviceEventController.add(
        XCDeviceEventNotification(
          XCDeviceEvent.detach,
          XCDeviceEventInterface.usb,
          'd83d5bc53967baa0ee18626ba87b6254b2ab5418',
        ),
      );
      await iosDevices.receivedEvent.future;
      expect(iosDevices.deviceNotifier.items.length, 2);
      expect(iosDevices.deviceNotifier.items, contains(device1));
      expect(iosDevices.deviceNotifier.items, contains(device2));
      expect(iosDevices.eventsReceived, 3);

      xcdevice.deviceEventController.add(
        XCDeviceEventNotification(
          XCDeviceEvent.detach,
          XCDeviceEventInterface.wifi,
          'd83d5bc53967baa0ee18626ba87b6254b2ab5418',
        ),
      );
      await removed.future;
      expect(iosDevices.deviceNotifier.items, <Device>[device2]);
      expect(iosDevices.eventsReceived, 4);

      iosDevices.resetEventCompleter();
      xcdevice.deviceEventController.add(
        XCDeviceEventNotification(XCDeviceEvent.detach, XCDeviceEventInterface.usb, 'bogus'),
      );
      await iosDevices.receivedEvent.future;
      expect(iosDevices.eventsReceived, 5);

      expect(addedCount, 2);

      await iosDevices.stopPolling();

      expect(xcdevice.deviceEventController.hasListener, isFalse);
    });

    test('polling can be restarted if stream is closed', () async {
      final iosDevices = IOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = true;
      xcdevice.devices.add(<IOSDevice>[]);
      xcdevice.devices.add(<IOSDevice>[]);

      final rescheduledStream = StreamController<XCDeviceEventNotification>();

      unawaited(
        xcdevice.deviceEventController.done.whenComplete(() {
          xcdevice.deviceEventController = rescheduledStream;
        }),
      );

      await iosDevices.startPolling();
      expect(xcdevice.deviceEventController.hasListener, isTrue);
      expect(xcdevice.getAvailableIOSDevicesCount, 1);

      // Pretend xcdevice crashed.
      await xcdevice.deviceEventController.close();
      expect(logger.traceText, contains('xcdevice observe stopped'));

      // Confirm a restart still gets streamed events.
      await iosDevices.startPolling();

      expect(rescheduledStream.hasListener, isTrue);

      await iosDevices.stopPolling();
      expect(rescheduledStream.hasListener, isFalse);
    });

    test('dispose cancels polling subscription', () async {
      final iosDevices = IOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = true;
      xcdevice.devices.add(<IOSDevice>[]);

      await iosDevices.startPolling();
      expect(iosDevices.deviceNotifier.items, isEmpty);
      expect(xcdevice.deviceEventController.hasListener, isTrue);

      iosDevices.dispose();
      expect(xcdevice.deviceEventController.hasListener, isFalse);
    });

    final unsupportedPlatforms = <Platform>[linuxPlatform, windowsPlatform];
    for (final unsupportedPlatform in unsupportedPlatforms) {
      test(
        'pollingGetDevices throws Unsupported Operation exception on ${unsupportedPlatform.operatingSystem}',
        () async {
          final iosDevices = IOSDevices(
            platform: unsupportedPlatform,
            xcdevice: xcdevice,
            iosWorkflow: iosWorkflow,
            logger: logger,
          );
          xcdevice.isInstalled = false;
          expect(() async {
            await iosDevices.pollingGetDevices();
          }, throwsUnsupportedError);
        },
      );
    }

    test('pollingGetDevices returns attached devices', () async {
      final iosDevices = IOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = true;
      xcdevice.devices.add(<IOSDevice>[device1]);

      final List<Device> devices = await iosDevices.pollingGetDevices();

      expect(devices, hasLength(1));
      expect(devices.first, same(device1));
      expect(xcdevice.getAvailableIOSDevicesCount, 1);
      expect(xcdevice.getAvailableIOSDevicesForWirelessDiscoveryCount, 0);
    });

    test('pollingGetDevices returns wireless devices', () async {
      final iosDevices = IOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = true;
      xcdevice.devices.add(<IOSDevice>[device1]);

      final List<Device> devices = await iosDevices.pollingGetDevices(forWirelessDiscovery: true);

      expect(devices, hasLength(1));
      expect(devices.first, same(device1));
      expect(xcdevice.getAvailableIOSDevicesCount, 0);
      expect(xcdevice.getAvailableIOSDevicesForWirelessDiscoveryCount, 1);
    });
  });

  group('getDiagnostics', () {
    late FakeXcdevice xcdevice;
    late IOSWorkflow iosWorkflow;
    late Logger logger;

    setUp(() {
      xcdevice = FakeXcdevice();
      iosWorkflow = FakeIOSWorkflow();
      logger = BufferLogger.test();
    });

    final unsupportedPlatforms = <Platform>[linuxPlatform, windowsPlatform];
    for (final unsupportedPlatform in unsupportedPlatforms) {
      test(
        'throws returns platform diagnostic exception on ${unsupportedPlatform.operatingSystem}',
        () async {
          final iosDevices = IOSDevices(
            platform: unsupportedPlatform,
            xcdevice: xcdevice,
            iosWorkflow: iosWorkflow,
            logger: logger,
          );
          xcdevice.isInstalled = false;
          expect(
            (await iosDevices.getDiagnostics()).first,
            'Control of iOS devices or simulators only supported on macOS.',
          );
        },
      );
    }

    test('returns diagnostics', () async {
      final iosDevices = IOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = true;
      xcdevice.diagnostics.add('Generic pairing error');

      final List<String> diagnostics = await iosDevices.getDiagnostics();
      expect(diagnostics, hasLength(1));
      expect(diagnostics.first, 'Generic pairing error');
    });
  });

  group('waitForDeviceToConnect', () {
    late FakeXcdevice xcdevice;
    late Cache cache;
    late FakeProcessManager fakeProcessManager;
    late BufferLogger logger;
    late IOSDeploy iosDeploy;
    late IMobileDevice iMobileDevice;
    late IOSWorkflow iosWorkflow;
    late IOSCoreDeviceControl coreDeviceControl;
    late IOSCoreDeviceLauncher coreDeviceLauncher;
    late XcodeDebug xcodeDebug;
    late IOSDevice notConnected1;

    setUp(() {
      xcdevice = FakeXcdevice();
      final artifacts = Artifacts.test();
      cache = Cache.test(processManager: FakeProcessManager.any());
      logger = BufferLogger.test();
      iosWorkflow = FakeIOSWorkflow();
      fakeProcessManager = FakeProcessManager.any();
      iosDeploy = IOSDeploy(
        context: _createIOSDeployContext(
          artifacts: artifacts,
          cache: cache,
          logger: logger,
          platform: macPlatform,
          processManager: fakeProcessManager,
        ),
      );
      iMobileDevice = IMobileDevice(
        artifacts: artifacts,
        cache: cache,
        processManager: fakeProcessManager,
        logger: logger,
      );
      coreDeviceControl = FakeIOSCoreDeviceControl();
      coreDeviceLauncher = FakeIOSCoreDeviceLauncher();
      xcodeDebug = FakeXcodeDebug();
      final testFileSystem = MemoryFileSystem.test();
      notConnected1 = IOSDevice(
        '00000001-0000000000000000',
        name: 'iPad',
        sdkVersion: '13.3',
        cpuArch: .arm64,
        iProxy: IProxy.test(logger: logger, processManager: FakeProcessManager.any()),
        iosDeploy: iosDeploy,
        iMobileDevice: iMobileDevice,
        coreDeviceControl: coreDeviceControl,
        coreDeviceLauncher: coreDeviceLauncher,
        xcodeDebug: xcodeDebug,
        context: _createIOSDeviceContext(
          featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
          analytics: FakeAnalytics(),
          cocoaPods: FakeCocoaPods(),
          xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
          mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
            analytics: const NoOpAnalytics(),
            logger: logger,
            platform: macPlatform,
          ),
          templateRenderer: FakeTemplateRenderer(),
          xcode: FakeXcode(),
          fs: testFileSystem,
          logger: logger,
          platform: macPlatform,
          processManager: fakeProcessManager,
        ),
        connectionInterface: DeviceConnectionInterface.attached,
        isConnected: false,
        isPaired: true,
        devModeEnabled: true,
        isCoreDevice: false,
      );
    });

    test('wait for device to connect via wifi', () async {
      final iosDevices = IOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = true;

      xcdevice.waitForDeviceEvent = XCDeviceEventNotification(
        XCDeviceEvent.attach,
        XCDeviceEventInterface.wifi,
        '00000001-0000000000000000',
      );

      final Device? device = await iosDevices.waitForDeviceToConnect(notConnected1, logger);

      expect(device?.isConnected, isTrue);
      expect(device?.connectionInterface, DeviceConnectionInterface.wireless);
    });

    test('wait for device to connect via usb', () async {
      final iosDevices = IOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = true;

      xcdevice.waitForDeviceEvent = XCDeviceEventNotification(
        XCDeviceEvent.attach,
        XCDeviceEventInterface.usb,
        '00000001-0000000000000000',
      );

      final Device? device = await iosDevices.waitForDeviceToConnect(notConnected1, logger);

      expect(device?.isConnected, isTrue);
      expect(device?.connectionInterface, DeviceConnectionInterface.attached);
    });

    test('wait for device returns null', () async {
      final iosDevices = IOSDevices(
        platform: macPlatform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: logger,
      );
      xcdevice.isInstalled = true;

      xcdevice.waitForDeviceEvent = null;

      final Device? device = await iosDevices.waitForDeviceToConnect(notConnected1, logger);

      expect(device, isNull);
    });
  });
}

class FakeIOSApp extends Fake implements IOSApp {
  FakeIOSApp(this.name);

  @override
  final String name;
}

class TestIOSDevices extends IOSDevices {
  TestIOSDevices({
    required super.platform,
    required super.xcdevice,
    required super.iosWorkflow,
    required super.logger,
  });

  Completer<void> receivedEvent = Completer<void>();
  int eventsReceived = 0;

  void resetEventCompleter() {
    receivedEvent = Completer<void>();
  }

  @override
  Future<void> onDeviceEvent(XCDeviceEventNotification event) async {
    await super.onDeviceEvent(event);
    if (!receivedEvent.isCompleted) {
      receivedEvent.complete();
    }
    eventsReceived++;
    return;
  }
}

class FakeIOSWorkflow extends Fake implements IOSWorkflow {}

class FakeXcdevice extends Fake implements XCDevice {
  int getAvailableIOSDevicesCount = 0;
  int getAvailableIOSDevicesForWirelessDiscoveryCount = 0;
  final devices = <List<IOSDevice>>[];
  final diagnostics = <String>[];
  StreamController<XCDeviceEventNotification> deviceEventController =
      StreamController<XCDeviceEventNotification>();

  XCDeviceEventNotification? waitForDeviceEvent;

  @override
  bool isInstalled = true;

  @override
  void dispose() {}

  @override
  void cancelWirelessDiscovery() {}

  @override
  Future<List<String>> getDiagnostics() async {
    return diagnostics;
  }

  @override
  Stream<XCDeviceEventNotification> observedDeviceEvents() {
    return deviceEventController.stream;
  }

  @override
  Future<List<IOSDevice>> getAvailableIOSDevices({Duration? timeout}) async {
    return devices[getAvailableIOSDevicesCount++];
  }

  @override
  Future<List<IOSDevice>> getAvailableIOSDevicesForWirelessDiscovery({Duration? timeout}) async {
    return devices[getAvailableIOSDevicesForWirelessDiscoveryCount++];
  }

  @override
  Future<XCDeviceEventNotification?> waitForDeviceToConnect(String deviceId) async {
    final XCDeviceEventNotification? waitEvent = waitForDeviceEvent;
    if (waitEvent != null) {
      return XCDeviceEventNotification(
        waitEvent.eventType,
        waitEvent.eventInterface,
        waitEvent.deviceIdentifier,
      );
    } else {
      return null;
    }
  }
}

class FakeProcess extends Fake implements Process {
  bool killed = false;

  @override
  bool kill([io.ProcessSignal signal = io.ProcessSignal.sigterm]) {
    killed = true;
    return true;
  }
}

class FakeXcodeDebug extends Fake implements XcodeDebug {
  @override
  bool get debugStarted => false;
}

class FakeIOSCoreDeviceControl extends Fake implements IOSCoreDeviceControl {
  bool takeScreenshotSuccess = true;
  Exception? takeScreenshotException;

  @override
  Future<bool> takeScreenshot({required String deviceId, required String destination}) async {
    if (takeScreenshotException != null) {
      throw takeScreenshotException!;
    }
    return takeScreenshotSuccess;
  }
}

class FakeIOSCoreDeviceLauncher extends Fake implements IOSCoreDeviceLauncher {}

class FakeAnalytics extends Fake implements Analytics {}

class FakeXcode extends Fake implements Xcode {
  FakeXcode({this.currentVersion, this.isDevicectlInstalled = true});

  @override
  final Version? currentVersion;

  @override
  bool isDevicectlInstalled;
}

IOSDeployContext _createIOSDeployContext({
  required Artifacts artifacts,
  required Cache cache,
  required Logger logger,
  required Platform platform,
  required ProcessManager processManager,
}) {
  return _TestIOSDeployContext(
    artifacts: artifacts,
    cache: cache,
    logger: logger,
    platform: platform,
    processUtils: ProcessUtils(logger: logger, processManager: processManager),
  );
}

IOSDeviceContext _createIOSDeviceContext({
  Analytics? analytics,
  CocoaPods? cocoaPods,
  FeatureFlags? featureFlags,
  required FileSystem fs,
  required Logger logger,
  MDnsVmServiceDiscovery? mdnsVmServiceDiscovery,
  required Platform platform,
  ProcessManager? processManager,
  TemplateRenderer? templateRenderer,
  Xcode? xcode,
  XcodeProjectInterpreter? xcodeProjectInterpreter,
}) {
  final ProcessManager effectiveProcessManager = processManager ?? FakeProcessManager.any();
  final config = Config.test();
  return _TestIOSDeviceContext(
    analytics: analytics ?? const NoOpAnalytics(),
    artifacts: Artifacts.test(),
    botDetector: const FakeBotDetector(false),
    cache: Cache.test(processManager: FakeProcessManager.any()),
    cocoaPods: cocoaPods ?? FakeCocoaPods(),
    config: config,
    featureFlags: featureFlags ?? TestFeatureFlags(),
    fileSystemUtils: FileSystemUtils(fileSystem: fs, platform: platform),
    flutterVersion: FakeFlutterVersion(),
    fs: fs,
    logger: logger,
    mdnsVmServiceDiscovery:
        mdnsVmServiceDiscovery ??
        MDnsVmServiceDiscovery(
          analytics: analytics ?? const NoOpAnalytics(),
          logger: logger,
          platform: platform,
        ),
    os: FakeOperatingSystemUtils(),
    platform: platform,
    plistParser: FakePlistParser(),
    processUtils: ProcessUtils(logger: logger, processManager: effectiveProcessManager),
    projectFactory: FlutterProjectFactory(config: config, fileSystem: fs, logger: logger),
    shutdownHooks: ShutdownHooks(),
    systemClock: const SystemClock(),
    templateRenderer: templateRenderer ?? FakeTemplateRenderer(),
    terminal: AnsiTerminal(stdio: FakeStdio(), platform: platform),
    userMessages: UserMessages(),
    xcode: xcode ?? FakeXcode(),
    xcodeProjectInterpreter: xcodeProjectInterpreter ?? FakeXcodeProjectInterpreter(),
  );
}

/// Concrete test implementation of [IOSDeployContext].
class _TestIOSDeployContext({
  @override required final Artifacts artifacts,
  @override required final Cache cache,
  @override required final Logger logger,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
}) implements IOSDeployContext;

/// Concrete test implementation of [IOSDeviceContext].
class _TestIOSDeviceContext({
  @override required final Analytics analytics,
  @override required final Artifacts artifacts,
  @override required final BotDetector botDetector,
  @override required final Cache cache,
  @override required final CocoaPods cocoaPods,
  @override required final Config config,
  @override required final FeatureFlags featureFlags,
  @override required final FileSystemUtils fileSystemUtils,
  @override required final FlutterVersion flutterVersion,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final MDnsVmServiceDiscovery mdnsVmServiceDiscovery,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final PlistParser plistParser,
  @override required final ProcessUtils processUtils,
  @override required final FlutterProjectFactory projectFactory,
  @override required final ShutdownHooks shutdownHooks,
  @override required final SystemClock systemClock,
  @override required final TemplateRenderer templateRenderer,
  @override required final AnsiTerminal terminal,
  @override required final UserMessages userMessages,
  @override required final Xcode xcode,
  @override required final XcodeProjectInterpreter xcodeProjectInterpreter,
}) implements IOSDeviceContext;
