// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'android/android_builder.dart';
import 'android/android_device_discovery.dart';
import 'android/android_sdk.dart';
import 'android/android_workflow.dart';
import 'application_package.dart';
import 'base/template.dart';
import 'context/context_core.dart';
import 'custom_devices/custom_device.dart';
import 'device.dart';
import 'experimental/extension_build_manager.dart';
import 'experimental/extension_device_manager.dart';
import 'experimental/extension_manager.dart';
import 'ios/devices.dart';
import 'ios/ios_workflow.dart';
import 'ios/simulators.dart';
import 'linux/linux_device.dart';
import 'macos/macos_device.dart';
import 'macos/macos_ipad_device.dart';
import 'macos/macos_workflow.dart';
import 'macos/xcdevice.dart';
import 'tester/flutter_tester.dart';
import 'web/web_device.dart';
import 'windows/windows_device.dart';
import 'windows/windows_workflow.dart';

/// Dependencies required by [FlutterDeviceManager].
abstract interface class FlutterDeviceManagerContext
    implements
        AndroidBuilderProvider,
        AndroidSdkProvider,
        AndroidWorkflowProvider,
        ApplicationPackageFactoryProvider,
        CustomDevicesContext,
        ExtensionBuildManagerProvider,
        ExtensionManagerProvider,
        FlutterTesterDeviceContext,
        IOSSimulatorUtilsProvider,
        IOSWorkflowProvider,
        LinuxDeviceContext,
        MacOSDesignedForIPadDevicesContext,
        MacOSDeviceContext,
        MacOSWorkflowProvider,
        TemplateRendererProvider,
        WindowsDeviceContext,
        WindowsWorkflowProvider,
        XCDeviceProvider {}

/// A provider for all of the device discovery instances.
class FlutterDeviceManager extends DeviceManager with HasContext<FlutterDeviceManagerContext> {
  FlutterDeviceManager({required this.context})
    : super(fileSystem: context.fs, logger: context.logger);

  @override
  final FlutterDeviceManagerContext context;

  @override
  late final List<DeviceDiscovery> deviceDiscoverers = _createDeviceDiscoverers();

  List<DeviceDiscovery> _createDeviceDiscoverers() {
    return <DeviceDiscovery>[
      AndroidDevices(
        androidBuilder: androidBuilder,
        androidSdkBuilder: () => androidSdk,
        androidWorkflow: androidWorkflow,
        applicationPackageFactory: applicationPackageFactory,
        fileSystem: context.fs,
        logger: context.logger,
        platform: context.platform,
        processManager: context.processManager,
        userMessages: context.userMessages,
      ),
      IOSDevices(
        platform: context.platform,
        xcdevice: xcdevice,
        iosWorkflow: iosWorkflow,
        logger: context.logger,
      ),
      IOSSimulators(
        iosSimulatorUtils: iosSimulatorUtils,
        iosWorkflow: iosWorkflow,
        platform: context.platform,
      ),
      FlutterTesterDevices(context: context),
      MacOSDevices(
        analytics: context.analytics,
        context: context,
        featureFlags: context.featureFlags,
        macOSWorkflow: macOSWorkflow,
        templateRenderer: templateRenderer,
      ),
      MacOSDesignedForIPadDevices(context: context, iosWorkflow: iosWorkflow),
      LinuxDevices(context: context),
      WindowsDevices(context: context, windowsWorkflow: windowsWorkflow),
      WebDevices(
        featureFlags: context.featureFlags,
        fileSystem: context.fs,
        platform: context.platform,
        processManager: context.processManager,
        logger: context.logger,
      ),
      CustomDevices(context: context),
      ExtensionDevices(
        extensionBuildManager: extensionBuildManager,
        extensionManager: extensionManager,
        fileSystem: context.fs,
        logger: context.logger,
        artifacts: context.artifacts,
        cache: context.cache,
        config: context.config,
      ),
    ];
  }
}
