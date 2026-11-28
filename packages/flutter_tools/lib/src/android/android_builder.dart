// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../build_info.dart';
import '../context/context_core.dart';
import '../project.dart';

abstract class AndroidBuilder {
  const AndroidBuilder();

  /// Builds an AAR artifact.
  Future<void> buildAar({
    required FlutterProject project,
    required Set<AndroidBuildInfo> androidBuildInfo,
    required String target,
    required Future<void> Function(FlutterProject, {required bool releaseMode}) generateTooling,
    String? outputDirectoryPath,
    required String buildNumber,
  });

  /// Builds an APK artifact.
  Future<void> buildApk({
    required FlutterProject project,
    required AndroidBuildInfo androidBuildInfo,
    required String target,
    bool configOnly = false,
  });

  /// Builds an App Bundle artifact.
  Future<void> buildAab({
    required FlutterProject project,
    required AndroidBuildInfo androidBuildInfo,
    required String target,
    bool validateDeferredComponents = true,
    bool deferredComponentsEnabled = false,
    bool configOnly = false,
  });

  /// Returns a list of available build variant from the Android project.
  Future<List<String>> getBuildVariants({required FlutterProject project});

  /// Outputs app link related project settings into a json file.
  ///
  /// The return future resolves to the path of the json file.
  Future<String> outputsAppLinkSettings(String buildVariant, {required FlutterProject project});
}

/// Provides access to [AndroidBuilder].
abstract interface class AndroidBuilderProvider {
  AndroidBuilder get androidBuilder;
}

/// Convenience getter for [AndroidBuilder] on [HasContext] classes.
extension AndroidBuilderContextGetter on HasContext<AndroidBuilderProvider> {
  AndroidBuilder get androidBuilder => context.androidBuilder;
}
