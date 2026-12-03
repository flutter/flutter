// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/file_system.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../build_info.dart';
import '../context/tool_context.dart';
import '../desktop_device.dart';
import '../device.dart';
import '../features.dart';
import '../project.dart';
import '../reporting/analytics_provider.dart';
import 'application_package.dart';
import 'build_linux.dart';
import 'linux_workflow.dart';

/// Dependencies required by [LinuxDevice].
abstract interface class LinuxDeviceContext
    implements
        AnalyticsProvider,
        DesktopDeviceContext,
        FeatureFlagsProvider,
        FlutterProjectFactoryProvider,
        ToolContextProvider {}

/// Dependencies required by [LinuxDevices].
abstract interface class LinuxDevicesContext implements LinuxDeviceContext, PlatformProvider {}

/// A device that represents a desktop Linux target.
class LinuxDevice extends DesktopDevice<LinuxDeviceContext> {
  LinuxDevice({required super.context})
    : super('linux', platformType: PlatformType.linux, ephemeral: false);

  @override
  Future<bool> isSupported() async => true;

  @override
  bool get supportsFlavors => true;

  @override
  String get name => 'Linux';

  @override
  late final Future<TargetPlatform> targetPlatform = () async {
    final HostPlatform hostPlatform = context.os.hostPlatform;
    if (hostPlatform == HostPlatform.linux_x64) {
      return TargetPlatform.linux_x64;
    } else if (hostPlatform == HostPlatform.linux_riscv64) {
      return TargetPlatform.linux_riscv64;
    }
    return TargetPlatform.linux_arm64;
  }();

  @override
  Future<CpuArch> get cpuArch async => context.os.hostPlatform.cpuArch;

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
    final LinuxDeviceContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = context;
    await buildLinux(
      projectFactory.fromDirectory(fs.currentDirectory).linux,
      buildInfo,
      analytics: context.analytics,
      featureFlags: context.featureFlags,
      target: mainPath,
      targetPlatform: await targetPlatform,
      toolContext: context.toolContext,
    );
  }

  @override
  String executablePathForDevice(covariant LinuxApp package, BuildInfo buildInfo) {
    return package.executable(buildInfo.mode, buildInfo.flavor);
  }
}

class LinuxDevices extends PollingDeviceDiscovery {
  LinuxDevices({required LinuxDevicesContext context})
    : _context = context,
      _linuxWorkflow = LinuxWorkflow(
        platform: context.platform,
        featureFlags: context.featureFlags,
      ),
      super('linux devices');

  final LinuxDevicesContext _context;
  final LinuxWorkflow _linuxWorkflow;

  @override
  bool get supportsPlatform => _context.platform.isLinux;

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
    return <Device>[LinuxDevice(context: _context)];
  }

  @override
  Future<List<String>> getDiagnostics() async => const <String>[];

  @override
  List<String> get wellKnownIds => const <String>['linux'];
}
