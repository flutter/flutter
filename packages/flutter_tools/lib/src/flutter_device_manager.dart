// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';

import 'android/android_builder.dart';
import 'android/android_device_discovery.dart';
import 'android/android_sdk.dart';
import 'android/android_workflow.dart';
import 'application_package.dart';
import 'artifacts.dart';
import 'base/config.dart';
import 'base/file_system.dart';
import 'base/logger.dart';
import 'base/platform.dart';
import 'base/user_messages.dart';
import 'cache.dart';
import 'context/web_context.dart';
import 'custom_devices/custom_device.dart';
import 'device.dart';
import 'experimental/extension_artifact_manager.dart';
import 'experimental/extension_build_manager.dart';
import 'experimental/extension_device_manager.dart';
import 'experimental/extension_manager.dart';
import 'ios/devices.dart';
import 'ios/simulators.dart';
import 'linux/linux_device.dart';
import 'macos/macos_device.dart';
import 'macos/macos_ipad_device.dart';
import 'macos/xcdevice.dart';
import 'tester/flutter_tester.dart';
import 'web/web_device.dart';
import 'windows/windows_device.dart';

/// Dependencies required by [FlutterDeviceManager].
abstract interface class FlutterDeviceManagerContext
    implements
        AndroidBuilderProvider,
        AndroidSdkLocatorProvider,
        AndroidWorkflowProvider,
        ApplicationPackageFactoryProvider,
        CacheProvider,
        CustomDevicesContext,
        ExtensionArtifactManagerProvider,
        ExtensionBuildManagerProvider,
        ExtensionManagerProvider,
        FlutterTesterDeviceContext,
        IOSSimulatorUtilsProvider,
        LinuxDevicesContext,
        MacOSDesignedForIPadDevicesContext,
        MacOSDevicesContext,
        UserMessagesProvider,
        WebContextProvider,
        WindowsDevicesContext,
        XCDeviceProvider {}

/// A provider for all of the device discovery instances.
class FlutterDeviceManager extends DeviceManager {
  FlutterDeviceManager({required FlutterDeviceManagerContext context})
    : _context = context,
      super(fileSystem: context.fs, logger: context.logger);

  final FlutterDeviceManagerContext _context;

  @override
  late final List<DeviceDiscovery> deviceDiscoverers = _createDeviceDiscoverers();

  List<DeviceDiscovery> _createDeviceDiscoverers() {
    final FlutterDeviceManagerContext(
      :Artifacts artifacts,
      :Cache cache,
      :Config config,
      :FileSystem fs,
      :Logger logger,
      :Platform platform,
      :ProcessManager processManager,
      :UserMessages userMessages,
    ) = _context;
    return <DeviceDiscovery>[
      AndroidDevices(
        androidBuilder: _context.androidBuilder,
        androidSdkBuilder: () => _context.androidSdkLocator.androidSdk,
        androidWorkflow: _context.androidWorkflow,
        applicationPackageFactory: _context.applicationPackageFactory,
        fileSystem: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        userMessages: userMessages,
      ),
      IOSDevices(
        platform: platform,
        xcdevice: _context.xcdevice,
        iosWorkflow: _context.iosWorkflow,
        logger: logger,
      ),
      IOSSimulators(
        iosSimulatorUtils: _context.iosSimulatorUtils,
        iosWorkflow: _context.iosWorkflow,
        platform: platform,
      ),
      FlutterTesterDevices(context: _context),
      MacOSDevices(context: _context),
      MacOSDesignedForIPadDevices(context: _context),
      LinuxDevices(context: _context),
      WindowsDevices(context: _context),
      WebDevices(
        featureFlags: _context.featureFlags,
        fileSystem: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        webContext: _context.webContext,
      ),
      CustomDevices(context: _context),
      if (_context.extensionArtifactManager
          case final ExtensionArtifactManager extensionArtifactManager)
        ExtensionDevices(
          extensionArtifactManager: extensionArtifactManager,
          extensionBuildManager: _context.extensionBuildManager,
          extensionManager: _context.extensionManager,
          fileSystem: fs,
          logger: logger,
          artifacts: artifacts,
          cache: cache,
          config: config,
        ),
    ];
  }
}
