// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../artifacts.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/terminal.dart';
import '../base/user_messages.dart';
import '../build_info.dart';
import '../cache.dart';
import '../context/tool_context.dart';
import '../desktop_device.dart';
import '../device.dart';
import '../features.dart';
import '../project.dart';
import 'application_package.dart';
import 'build_linux.dart';
import 'linux_workflow.dart';

/// A device that represents a desktop Linux target.
class LinuxDevice extends DesktopDevice<ToolContext> {
  LinuxDevice({
    required this._analytics,
    required this._featureFlags,
    required ToolContext toolContext,
  }) : super('linux', platformType: PlatformType.linux, ephemeral: false, context: toolContext);

  @override
  ToolContext get toolContext => context;

  final Analytics _analytics;
  final FeatureFlags _featureFlags;

  @override
  Future<bool> isSupported() async => true;

  @override
  bool get supportsFlavors => true;

  @override
  String get name => 'Linux';

  @override
  late final Future<TargetPlatform> targetPlatform = () async {
    final HostPlatform hostPlatform = toolContext.os.hostPlatform;
    if (hostPlatform == HostPlatform.linux_x64) {
      return TargetPlatform.linux_x64;
    } else if (hostPlatform == HostPlatform.linux_riscv64) {
      return TargetPlatform.linux_riscv64;
    }
    return TargetPlatform.linux_arm64;
  }();

  @override
  Future<CpuArch> get cpuArch async => toolContext.os.hostPlatform.cpuArch;

  @override
  bool isSupportedForProject(FlutterProject flutterProject) {
    return flutterProject.linux.existsSync();
  }

  @override
  Future<void> buildForDevice({
    String? mainPath,
    required BuildInfo buildInfo,
    bool usingCISystem = false,
  }) async {
    final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
    await buildLinux(
      projectFactory.fromDirectory(fs.currentDirectory).linux,
      buildInfo,
      context: _LegacyBuildLinuxContext(
        analytics: _analytics,
        featureFlags: _featureFlags,
        toolContext: toolContext,
      ),
      target: mainPath,
      targetPlatform: await targetPlatform,
    );
  }

  @override
  String executablePathForDevice(covariant LinuxApp package, BuildInfo buildInfo) {
    return package.executable(buildInfo.mode, buildInfo.flavor);
  }
}

class LinuxDevices extends PollingDeviceDiscovery {
  LinuxDevices({
    required this._analytics,
    required this._featureFlags,
    required ToolContext super.toolContext,
  }) : _linuxWorkflow = LinuxWorkflow(platform: toolContext.platform, featureFlags: _featureFlags),
       super('linux devices');

  final Analytics _analytics;
  final FeatureFlags _featureFlags;
  final LinuxWorkflow _linuxWorkflow;

  @override
  bool get supportsPlatform => toolContext.platform.isLinux;

  @override
  bool get canListAnything => _linuxWorkflow.canListDevices;

  @override
  Future<List<Device>> pollingGetDevices({
    Duration? timeout,
    bool forWirelessDiscovery = false,
  }) async {
    if (!canListAnything) {
      return const <Device>[];
    }
    return <Device>[
      LinuxDevice(analytics: _analytics, featureFlags: _featureFlags, toolContext: toolContext),
    ];
  }

  @override
  Future<List<String>> getDiagnostics() async => const <String>[];

  @override
  List<String> get wellKnownIds => const <String>['linux'];
}

/// Transitional bridge adapting [ToolContext] to [BuildLinuxContext].
class _LegacyBuildLinuxContext implements BuildLinuxContext {
  _LegacyBuildLinuxContext({
    required this.analytics,
    required this.featureFlags,
    required this._toolContext,
  });

  @override
  final Analytics analytics;
  @override
  final FeatureFlags featureFlags;
  final ToolContext _toolContext;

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
  ProcessManager get processManager => _toolContext.processManager;
  @override
  ProcessUtils get processUtils => _toolContext.processUtils;
  @override
  AnsiTerminal get terminal => _toolContext.terminal;
  @override
  UserMessages get userMessages => _toolContext.userMessages;
}
