// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import '../base/file_system.dart';
import '../base/os.dart';
import '../build_info.dart';
import '../context/context_core.dart';
import '../desktop_device.dart';
import '../device.dart';
import '../project.dart';
import 'application_package.dart';
import 'build_windows.dart';
import 'windows_workflow.dart';

/// Dependencies required by [WindowsDevice].
abstract interface class WindowsDeviceContext
    implements BuildWindowsContext, DesktopDeviceContext, FlutterProjectFactoryProvider {}

/// Dependencies required by [WindowsDevices].
abstract interface class WindowsDevicesContext
    implements WindowsDeviceContext, WindowsWorkflowProvider {}

/// A device that represents a desktop Windows target.
class WindowsDevice extends DesktopDevice<WindowsDeviceContext> {
  WindowsDevice({required super.context})
    : super('windows', platformType: PlatformType.windows, ephemeral: false);

  @override
  Future<bool> isSupported() async => true;

  @override
  bool get supportsFlavors => true;

  @override
  String get name => 'Windows';

  @override
  Future<TargetPlatform> get targetPlatform async => _targetPlatform;

  TargetPlatform get _targetPlatform => switch (os.hostPlatform) {
    HostPlatform.windows_arm64 => TargetPlatform.windows_arm64,
    _ => TargetPlatform.windows_x64,
  };

  @override
  Future<CpuArch> get cpuArch async => os.hostPlatform.cpuArch;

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
    await buildWindows(
      projectFactory.fromDirectory(fs.currentDirectory).windows,
      buildInfo,
      _targetPlatform,
      context: context,
      target: mainPath,
    );
  }

  @override
  String executablePathForDevice(covariant WindowsApp package, BuildInfo buildInfo) {
    return package.executable(buildInfo.mode, _targetPlatform, buildInfo.flavor);
  }
}

class WindowsDevices extends PollingDeviceDiscovery with HasContext<WindowsDevicesContext> {
  WindowsDevices({required this.context}) : super('windows devices');

  @override
  final WindowsDevicesContext context;

  @override
  bool get supportsPlatform => windowsWorkflow.appliesToHostPlatform;

  @override
  bool get canListAnything => windowsWorkflow.canListDevices;

  @override
  Future<List<Device>> pollingGetDevices({
    Duration? timeout,
    bool forWirelessDiscovery = false,
  }) async {
    if (!canListAnything) {
      return const <Device>[];
    }
    return <Device>[WindowsDevice(context: context)];
  }

  @override
  Future<List<String>> getDiagnostics() async => const <String>[];

  @override
  List<String> get wellKnownIds => const <String>['windows'];
}
