// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:unified_analytics/unified_analytics.dart';

import '../artifacts.dart';
import '../base/file_system.dart';
import '../context/context_core.dart';
import '../web/compiler_config.dart';
import 'build_system.dart';

/// Commonly used build [Target]s.
abstract class BuildTargets {
  const BuildTargets();

  Target get copyFlutterBundle;
  Target get releaseCopyFlutterBundle;
  Target get generateLocalizationsTarget;
  Target get dartPluginRegistrantTarget;
  Target webServiceWorker(
    FileSystem fileSystem,
    List<WebCompilerConfig> compileConfigs,
    Analytics analytics,
    Artifacts artifacts, {
    required String engineRevision,
  });
}

/// BuildTargets that return NoOpTarget for every action.
///
/// This class is required by internal google3 tooling (`mobile/flutter/cli/context`).
class NoOpBuildTargets extends BuildTargets {
  const NoOpBuildTargets();

  @override
  Target get copyFlutterBundle => const _NoOpTarget();

  @override
  Target get releaseCopyFlutterBundle => const _NoOpTarget();

  @override
  Target get generateLocalizationsTarget => const _NoOpTarget();

  @override
  Target get dartPluginRegistrantTarget => const _NoOpTarget();

  @override
  Target webServiceWorker(
    FileSystem fileSystem,
    List<WebCompilerConfig> compileConfigs,
    Analytics analytics,
    Artifacts artifacts, {
    required String engineRevision,
  }) => const _NoOpTarget();
}

/// A [Target] that does nothing.
class _NoOpTarget extends Target {
  const _NoOpTarget();

  @override
  String get name => 'no_op';

  @override
  List<Source> get inputs => const <Source>[];

  @override
  List<Source> get outputs => const <Source>[];

  @override
  List<Target> get dependencies => const <Target>[];

  @override
  Future<void> build(Environment environment) async {}
}

/// Provides access to [BuildTargets].
abstract interface class BuildTargetsProvider {
  BuildTargets get buildTargets;
}

/// Convenience getter for [BuildTargets] on [HasContext] classes.
extension BuildTargetsContextGetter on HasContext<BuildTargetsProvider> {
  BuildTargets get buildTargets => context.buildTargets;
}
