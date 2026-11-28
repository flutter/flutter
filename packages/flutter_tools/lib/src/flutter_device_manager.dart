// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'android/android_builder.dart';
import 'android/android_device_discovery.dart';
import 'android/android_sdk.dart';
import 'android/android_workflow.dart';
import 'application_package.dart';
import 'artifacts.dart';
import 'base/bot_detector.dart';
import 'base/config.dart';
import 'base/file_system.dart';
import 'base/logger.dart';
import 'base/os.dart';
import 'base/platform.dart';
import 'base/process.dart';
import 'base/template.dart';
import 'base/terminal.dart';
import 'base/time.dart';
import 'base/user_messages.dart';
import 'build_system/build_system.dart';
import 'build_system/build_targets.dart';
import 'cache.dart';
import 'context/apple_context.dart';
import 'context/tool_context.dart';
import 'custom_devices/custom_device.dart';
import 'custom_devices/custom_devices_config.dart';
import 'device.dart';
import 'experimental/extension_build_manager.dart';
import 'experimental/extension_device_manager.dart';
import 'experimental/extension_manager.dart';
import 'features.dart';
import 'ios/devices.dart';
import 'ios/plist_parser.dart';
import 'ios/simulators.dart';
import 'ios/xcodeproj.dart';
import 'linux/linux_device.dart';
import 'macos/cocoapods.dart';
import 'macos/macos_device.dart';
import 'macos/macos_ipad_device.dart';
import 'macos/macos_workflow.dart';
import 'macos/xcode.dart';
import 'mdns_discovery.dart';
import 'native_assets.dart';
import 'project.dart';
import 'tester/flutter_tester.dart';
import 'version.dart';
import 'web/web_device.dart';
import 'windows/visual_studio.dart';
import 'windows/windows_device.dart';
import 'windows/windows_workflow.dart';

/// A provider for all of the device discovery instances.
class FlutterDeviceManager extends DeviceManager {
  FlutterDeviceManager({
    required this._analytics,
    required this._androidBuilder,
    required this._androidSdkBuilder,
    required this._androidWorkflow,
    required this._appleContext,
    required this._applicationPackageFactory,
    required this._buildSystem,
    required this._buildTargets,
    required this._extensionBuildManager,
    required this._extensionManager,
    required this._featureFlags,
    required this._macOSWorkflow,
    required this._mdnsVmServiceDiscovery,
    required this._templateRenderer,
    required this._toolContext,
    required this._windowsWorkflow,
  }) : super(fileSystem: _toolContext.fs, logger: _toolContext.logger);

  final Analytics _analytics;
  final AndroidBuilder _androidBuilder;
  final AndroidSdk? Function() _androidSdkBuilder;
  final AndroidWorkflow _androidWorkflow;
  final AppleContext _appleContext;
  final ApplicationPackageFactory _applicationPackageFactory;
  final BuildSystem _buildSystem;
  final BuildTargets _buildTargets;
  final ExtensionBuildManager _extensionBuildManager;
  final ExtensionManager _extensionManager;
  final FeatureFlags _featureFlags;
  final MacOSWorkflow _macOSWorkflow;
  final MDnsVmServiceDiscovery _mdnsVmServiceDiscovery;
  final TemplateRenderer _templateRenderer;
  final ToolContext _toolContext;
  final WindowsWorkflow _windowsWorkflow;

  @override
  late final List<DeviceDiscovery> deviceDiscoverers = _createDeviceDiscoverers();

  List<DeviceDiscovery> _createDeviceDiscoverers() {
    final ToolContext(
      :Artifacts artifacts,
      :Cache cache,
      :Config config,
      :FileSystem fs,
      :Logger logger,
      :Platform platform,
      :ProcessManager processManager,
      :UserMessages userMessages,
    ) = _toolContext;
    final deviceContext = _LegacyDeviceManagerContext(
      analytics: _analytics,
      appleContext: _appleContext,
      buildSystem: _buildSystem,
      buildTargets: _buildTargets,
      featureFlags: _featureFlags,
      mdnsVmServiceDiscovery: _mdnsVmServiceDiscovery,
      toolContext: _toolContext,
    );
    return <DeviceDiscovery>[
      AndroidDevices(
        androidBuilder: _androidBuilder,
        androidSdkBuilder: _androidSdkBuilder,
        androidWorkflow: _androidWorkflow,
        applicationPackageFactory: _applicationPackageFactory,
        fileSystem: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        userMessages: userMessages,
      ),
      IOSDevices(
        platform: platform,
        xcdevice: _appleContext.xcdevice,
        iosWorkflow: _appleContext.iosWorkflow,
        logger: logger,
      ),
      IOSSimulators(
        iosSimulatorUtils: _appleContext.iosSimulatorUtils,
        iosWorkflow: _appleContext.iosWorkflow,
        platform: platform,
      ),
      FlutterTesterDevices(context: deviceContext),
      MacOSDevices(
        analytics: _analytics,
        context: deviceContext,
        featureFlags: _featureFlags,
        macOSWorkflow: _macOSWorkflow,
        templateRenderer: _templateRenderer,
      ),
      MacOSDesignedForIPadDevices(context: deviceContext, iosWorkflow: _appleContext.iosWorkflow),
      LinuxDevices(context: deviceContext),
      WindowsDevices(context: deviceContext, windowsWorkflow: _windowsWorkflow),
      WebDevices(
        featureFlags: _featureFlags,
        fileSystem: fs,
        platform: platform,
        processManager: processManager,
        logger: logger,
      ),
      CustomDevices(context: deviceContext),
      ExtensionDevices(
        extensionBuildManager: _extensionBuildManager,
        extensionManager: _extensionManager,
        fileSystem: fs,
        logger: logger,
        artifacts: artifacts,
        cache: cache,
        config: config,
      ),
    ];
  }
}

/// Transitional bridge adapting [ToolContext] to desktop, custom, and tester device contexts.
class _LegacyDeviceManagerContext
    implements
        CustomDevicesContext,
        FlutterTesterDeviceContext,
        LinuxDeviceContext,
        MacOSDesignedForIPadDevicesContext,
        MacOSDeviceContext,
        WindowsDeviceContext {
  _LegacyDeviceManagerContext({
    required this.analytics,
    required this._appleContext,
    required this.buildSystem,
    required this.buildTargets,
    required this.featureFlags,
    required this.mdnsVmServiceDiscovery,
    required this._toolContext,
  });

  @override
  final Analytics analytics;
  final AppleContext _appleContext;
  @override
  final BuildSystem buildSystem;
  @override
  final BuildTargets buildTargets;
  @override
  final FeatureFlags featureFlags;
  @override
  final MDnsVmServiceDiscovery mdnsVmServiceDiscovery;
  final ToolContext _toolContext;

  @override
  Artifacts get artifacts => _toolContext.artifacts;

  @override
  BotDetector get botDetector => _toolContext.botDetector;

  @override
  Cache get cache => _toolContext.cache;

  @override
  CocoaPods get cocoaPods => _appleContext.cocoaPods;

  @override
  Config get config => _toolContext.config;

  @override
  CustomDevicesConfig get customDevicesConfig => _toolContext.customDevicesConfig;

  @override
  FileSystemUtils get fileSystemUtils => _toolContext.fileSystemUtils;

  @override
  FlutterVersion get flutterVersion => _toolContext.flutterVersion;

  @override
  FileSystem get fs => _toolContext.fs;

  @override
  Logger get logger => _toolContext.logger;

  @override
  TestCompilerNativeAssetsBuilder? get nativeAssetsBuilder => _toolContext.nativeAssetsBuilder;

  @override
  OperatingSystemUtils get os => _toolContext.os;

  @override
  Platform get platform => _toolContext.platform;

  @override
  PlistParser get plistParser => _appleContext.plistParser;

  @override
  ProcessManager get processManager => _toolContext.processManager;

  @override
  ProcessUtils get processUtils => _toolContext.processUtils;

  @override
  FlutterProjectFactory get projectFactory => _toolContext.projectFactory;

  @override
  SystemClock get systemClock => _toolContext.systemClock;

  @override
  AnsiTerminal get terminal => _toolContext.terminal;

  @override
  UserMessages get userMessages => _toolContext.userMessages;

  @override
  late final VisualStudio visualStudio = VisualStudio(context: _toolContext);

  @override
  Xcode get xcode => _appleContext.xcode;

  @override
  XcodeProjectInterpreter get xcodeProjectInterpreter => _appleContext.xcodeProjectInterpreter;
}
