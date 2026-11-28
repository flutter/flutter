// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'asset.dart';
import 'base/config.dart';
import 'base/file_system.dart';
import 'base/logger.dart';
import 'base/platform.dart';
import 'base/process.dart';
import 'build_info.dart';
import 'cache.dart';
import 'context/context_core.dart';
import 'features.dart';
import 'project.dart';
import 'windows/visual_studio.dart';

/// Dependencies required by [TestCompilerNativeAssetsBuilder.windowsBuildDirectory].
abstract interface class WindowsBuildDirectoryContext
    implements ConfigProvider, FileSystemProvider {}

/// Dependencies required by [TestCompilerNativeAssetsBuilder].
abstract interface class TestCompilerNativeAssetsContext
    implements
        CacheProvider,
        FlutterProjectFactoryProvider,
        LoggerProvider,
        PlatformProvider,
        ProcessManagerProvider,
        VisualStudioProvider,
        WindowsBuildDirectoryContext {}

typedef TestCompilerNativeAssetsBuildResult = ({
  Uri? nativeAssetsManifest,
  FlutterHookResult? flutterHookResult,
});

/// An interface to enable overriding native assets build logic in other
/// build systems.
abstract class TestCompilerNativeAssetsBuilder {
  Future<Uri?> build(
    BuildInfo buildInfo, {
    required FeatureFlags featureFlags,
    required TestCompilerNativeAssetsContext context,
  });

  Future<TestCompilerNativeAssetsBuildResult> buildWithHookResult(
    BuildInfo buildInfo, {
    required FeatureFlags featureFlags,
    required TestCompilerNativeAssetsContext context,
  }) async => (
    nativeAssetsManifest: await build(buildInfo, featureFlags: featureFlags, context: context),
    flutterHookResult: null,
  );

  /// Returns the Windows native assets build directory.
  ///
  /// By prepending the PATH environment variable for the flutter tester with the
  /// return value of this function, DLLs in the native assets build directory can
  /// be found by the dynamic linker. This is necessary to support native asset
  /// libraries that dynamically link to other libraries.
  String windowsBuildDirectory(
    FlutterProject project, {
    required WindowsBuildDirectoryContext context,
  });
}

/// Provides access to [TestCompilerNativeAssetsBuilder].
abstract interface class NativeAssetsBuilderProvider {
  TestCompilerNativeAssetsBuilder? get nativeAssetsBuilder;
}

/// Convenience getter for [TestCompilerNativeAssetsBuilder] on [HasContext] classes.
extension NativeAssetsBuilderContextGetter on HasContext<NativeAssetsBuilderProvider> {
  TestCompilerNativeAssetsBuilder? get nativeAssetsBuilder => context.nativeAssetsBuilder;
}
