// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/platform.dart';
import '../context/context_core.dart';
import '../doctor_validator.dart';
import '../features.dart';

/// The Windows-specific implementation of a [Workflow].
///
/// This workflow requires the host machine to be Windows, and the Windows
/// desktop configuration setting to be enabled.
class WindowsWorkflow implements Workflow {
  const WindowsWorkflow({required this._platform, required this._featureFlags});

  final Platform _platform;
  final FeatureFlags _featureFlags;

  @override
  bool get appliesToHostPlatform => _platform.isWindows && _featureFlags.isWindowsEnabled;

  @override
  bool get canLaunchDevices => _platform.isWindows && _featureFlags.isWindowsEnabled;

  @override
  bool get canListDevices => _platform.isWindows && _featureFlags.isWindowsEnabled;

  @override
  bool get canListEmulators => false;
}

/// Provides access to [WindowsWorkflow].
abstract interface class WindowsWorkflowProvider {
  WindowsWorkflow get windowsWorkflow;
}

/// Convenience getter for [WindowsWorkflow] on [HasContext] classes.
extension WindowsWorkflowContextGetter on HasContext<WindowsWorkflowProvider> {
  WindowsWorkflow get windowsWorkflow => context.windowsWorkflow;
}
