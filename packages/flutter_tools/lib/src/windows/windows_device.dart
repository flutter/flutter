// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:unified_analytics/unified_analytics.dart';

import '../artifacts.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../build_info.dart';
import '../cache.dart';
import '../context/tool_context.dart';
import '../desktop_device.dart';
import '../device.dart';
import '../features.dart';
import '../project.dart';
import 'application_package.dart';
import 'build_windows.dart';
import 'visual_studio.dart';
import 'windows_workflow.dart';

/// A device that represents a desktop Windows target.
class WindowsDevice extends DesktopDevice<ToolContext> {
  WindowsDevice({
    required this._analytics,
    required this._featureFlags,
    required ToolContext toolContext,
  }) : super('windows', platformType: PlatformType.windows, ephemeral: false, context: toolContext);

  @override
  ToolContext get toolContext => context;

  final Analytics _analytics;
  final FeatureFlags _featureFlags;

  @override
  Future<bool> isSupported() async => true;

  @override
  bool get supportsFlavors => true;

  @override
  String get name => 'Windows';

  @override
  Future<TargetPlatform> get targetPlatform async => _targetPlatform;

  TargetPlatform get _targetPlatform => switch (toolContext.os.hostPlatform) {
    HostPlatform.windows_arm64 => TargetPlatform.windows_arm64,
    _ => TargetPlatform.windows_x64,
  };

  @override
  Future<CpuArch> get cpuArch async => toolContext.os.hostPlatform.cpuArch;

  @override
  bool isSupportedForProject(FlutterProject flutterProject) {
    return flutterProject.windows.existsSync();
  }

  @override
  Future<void> buildForDevice({
    String? mainPath,
    required BuildInfo buildInfo,
    bool usingCISystem = false,
  }) async {
    final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
    await buildWindows(
      projectFactory.fromDirectory(fs.currentDirectory).windows,
      buildInfo,
      _targetPlatform,
      context: _LegacyBuildWindowsContext(
        analytics: _analytics,
        featureFlags: _featureFlags,
        toolContext: toolContext,
        visualStudio: VisualStudio(context: toolContext),
      ),
      target: mainPath,
    );
  }

  @override
  String executablePathForDevice(covariant WindowsApp package, BuildInfo buildInfo) {
    return package.executable(buildInfo.mode, _targetPlatform, buildInfo.flavor);
  }
}

class WindowsDevices extends PollingDeviceDiscovery {
  WindowsDevices({
    required this._analytics,
    required this._featureFlags,
    required ToolContext super.toolContext,
    required this._windowsWorkflow,
  }) : super('windows devices');

  final Analytics _analytics;
  final FeatureFlags _featureFlags;
  final WindowsWorkflow _windowsWorkflow;

  @override
  bool get supportsPlatform => _windowsWorkflow.appliesToHostPlatform;

  @override
  bool get canListAnything => _windowsWorkflow.canListDevices;

  @override
  Future<List<Device>> pollingGetDevices({
    Duration? timeout,
    bool forWirelessDiscovery = false,
  }) async {
    if (!canListAnything) {
      return const <Device>[];
    }
    return <Device>[
      WindowsDevice(analytics: _analytics, featureFlags: _featureFlags, toolContext: toolContext),
    ];
  }

  @override
  Future<List<String>> getDiagnostics() async => const <String>[];

  @override
  List<String> get wellKnownIds => const <String>['windows'];
}

/// Transitional bridge adapting [ToolContext] to [BuildWindowsContext].
class _LegacyBuildWindowsContext implements BuildWindowsContext {
  _LegacyBuildWindowsContext({
    required this.analytics,
    required this.featureFlags,
    required this._toolContext,
    required this.visualStudio,
  });

  @override
  final Analytics analytics;
  @override
  final FeatureFlags featureFlags;
  final ToolContext _toolContext;
  @override
  final VisualStudio visualStudio;

  @override
  Artifacts get artifacts => _toolContext.artifacts;
  @override
  Cache get cache => _toolContext.cache;
  @override
  Config get config => _toolContext.config;
  @override
  FileSystemUtils get fileSystemUtils => _toolContext.fileSystemUtils;
  @override
  FileSystem get fs => _toolContext.fs;
  @override
  Logger get logger => _toolContext.logger;
  @override
  OperatingSystemUtils get os => _toolContext.os;
  @override
  Platform get platform => _toolContext.platform;
  @override
  ProcessUtils get processUtils => _toolContext.processUtils;
}
