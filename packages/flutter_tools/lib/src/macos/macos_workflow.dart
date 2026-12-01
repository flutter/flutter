// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/platform.dart';
import '../context/context_core.dart';
import '../doctor_validator.dart';
import '../features.dart';

/// The macOS-specific implementation of a [Workflow].
class MacOSWorkflow implements Workflow {
  const MacOSWorkflow({required this._platform, required this._featureFlags});

  final Platform _platform;
  final FeatureFlags _featureFlags;

  @override
  bool get appliesToHostPlatform => _platform.isMacOS && _featureFlags.isMacOSEnabled;

  @override
  bool get canLaunchDevices => _platform.isMacOS && _featureFlags.isMacOSEnabled;

  @override
  bool get canListDevices => _platform.isMacOS && _featureFlags.isMacOSEnabled;

  @override
  bool get canListEmulators => false;
}

/// Provides access to [MacOSWorkflow].
abstract interface class MacOSWorkflowProvider {
  MacOSWorkflow get macOSWorkflow;
}

/// Convenience getter for [MacOSWorkflow] on [HasContext] classes.
extension MacOSWorkflowContextGetter on HasContext<MacOSWorkflowProvider> {
  MacOSWorkflow get macOSWorkflow => context.macOSWorkflow;
}
